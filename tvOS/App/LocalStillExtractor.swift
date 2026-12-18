import AVFoundation
import CoreGraphics
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Libswscale
import OSLog
import UIKit

/// 按需从雷克沙时光机 SMB 视频流抽取 16:9 剧照并落盘至 `Caches/LocalStills/`：
/// - MP4/M4V/MOV 优先走硬件 `AVAssetImageGenerator`
/// - MKV/TS/WebM 等格式直接复用 `MPVKit` 内置 FFmpeg（Libavformat + Libavcodec + Libswscale）抽取清晰关键帧
/// - 严格限制最大并发数为 2，避免拖慢单盘位时光机 I/O。
actor LocalStillExtractor {
    static let shared = LocalStillExtractor()

    private let logger = Logger(subsystem: "app.atp.player.tv", category: "StillExtractor")
    private var inFlight: [String: Task<String?, Never>] = [:]
    private var activeCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let maxConcurrentExtractions = 2

    /// 计算某个视频文件对应的稳定本地抽帧文件名。
    static func stillFileName(for fileKey: String) -> String {
        "\(StableFileHash.shortKey(for: fileKey)).jpg"
    }

    /// 同步检查是否已存在本地抽帧缓存。
    static func existingStillFileName(for fileKey: String) -> String? {
        let name = stillFileName(for: fileKey)
        let url = LocalLibraryStore.localStillsDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? name : nil
    }

    /// 为缺失在线剧照的视频文件按需抽取一张 16:9 剧照，返回保存于 `Caches/LocalStills/` 下的文件名。
    func ensureStill(
        for entry: LocalFileEntry,
        config: NASShareConfig,
        password: String
    ) async -> String? {
        let fileName = Self.stillFileName(for: entry.fileKey)
        let targetURL = LocalLibraryStore.localStillsDirectory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            return fileName
        }

        if let running = inFlight[entry.fileKey] {
            return await running.value
        }

        let task = Task<String?, Never> {
            await acquireSlot()
            defer { Task { await self.releaseSlot() } }
            guard !Task.isCancelled else { return nil }

            do {
                let (token, streamURL) = try await SMBStreamingProxy.shared.registerStream(
                    config: config,
                    password: password,
                    entry: entry
                )
                defer { SMBStreamingProxy.shared.unregisterStream(token: token) }

                let ext = (entry.fileName as NSString).pathExtension.lowercased()
                var image: UIImage?
                if ["mp4", "m4v", "mov"].contains(ext) {
                    image = await Self.extractWithAVFoundation(streamURL: streamURL)
                }
                if image == nil {
                    image = await Task.detached(priority: .utility) {
                        Self.extractWithFFmpeg(streamURL: streamURL)
                    }.value
                }

                guard let image, let jpeg = image.jpegData(compressionQuality: 0.82) else {
                    return nil
                }
                try jpeg.write(to: targetURL, options: .atomic)
                return fileName
            } catch {
                logger.debug("Local still extract skipped for \(entry.fileName, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }

        inFlight[entry.fileKey] = task
        let result = await task.value
        inFlight.removeValue(forKey: entry.fileKey)
        return result
    }

    private func acquireSlot() async {
        if activeCount < maxConcurrentExtractions {
            activeCount += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseSlot() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            activeCount = max(0, activeCount - 1)
        }
    }

    private static func extractWithAVFoundation(streamURL: URL) async -> UIImage? {
        let asset = AVURLAsset(url: streamURL)
        do {
            let duration = try await asset.load(.duration)
            let secs = CMTimeGetSeconds(duration)
            let seekSeconds: Double
            if secs.isFinite && secs > 30 {
                seekSeconds = min(max(secs * 0.14, 30), 240)
            } else if secs.isFinite && secs > 4 {
                seekSeconds = secs * 0.25
            } else {
                seekSeconds = 2
            }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 780, height: 440)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 15, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 15, preferredTimescale: 600)

            let target = CMTime(seconds: seekSeconds, preferredTimescale: 600)
            let (cgImage, _) = try await generator.image(at: target)
            return UIImage(cgImage: cgImage)
        } catch {
            return nil
        }
    }

    private nonisolated static func extractWithFFmpeg(streamURL: URL) -> UIImage? {
        var fmtCtx: UnsafeMutablePointer<AVFormatContext>?
        var opts: OpaquePointer?
        av_dict_set(&opts, "rw_timeout", "10000000", 0)
        av_dict_set(&opts, "reconnect", "0", 0)
        defer { av_dict_free(&opts) }

        guard avformat_open_input(&fmtCtx, streamURL.absoluteString, nil, &opts) == 0,
              let formatContext = fmtCtx else {
            return nil
        }
        defer { avformat_close_input(&fmtCtx) }

        guard avformat_find_stream_info(formatContext, nil) >= 0 else { return nil }

        let streamIndex = av_find_best_stream(formatContext, AVMEDIA_TYPE_VIDEO, -1, -1, nil, 0)
        guard streamIndex >= 0,
              let streams = formatContext.pointee.streams,
              let stream = streams[Int(streamIndex)],
              let codecpar = stream.pointee.codecpar else {
            return nil
        }

        guard let decoder = avcodec_find_decoder(codecpar.pointee.codec_id) else {
            return nil
        }
        var codecCtxOpt: UnsafeMutablePointer<AVCodecContext>? = avcodec_alloc_context3(decoder)
        guard let codecCtx = codecCtxOpt else { return nil }
        defer { avcodec_free_context(&codecCtxOpt) }

        guard avcodec_parameters_to_context(codecCtx, codecpar) >= 0,
              avcodec_open2(codecCtx, decoder, nil) >= 0 else {
            return nil
        }

        // 跳过片头黑屏，定位到约 14% 位置（30s ~ 240s）
        let durationMicros = formatContext.pointee.duration
        if durationMicros > 0 {
            let secs = Double(durationMicros) / Double(AV_TIME_BASE)
            let seekSecs = secs > 30 ? min(max(secs * 0.14, 30), 240) : max(1.0, secs * 0.25)
            let targetTs = Int64(seekSecs * Double(AV_TIME_BASE))
            if av_seek_frame(formatContext, -1, targetTs, AVSEEK_FLAG_BACKWARD) >= 0 {
                avcodec_flush_buffers(codecCtx)
            }
        }

        var packet = av_packet_alloc()
        var frame = av_frame_alloc()
        defer {
            av_packet_free(&packet)
            av_frame_free(&frame)
        }
        guard let pkt = packet, let frm = frame else { return nil }

        var decoded = false
        var scannedPackets = 0
        while scannedPackets < 180 && av_read_frame(formatContext, pkt) >= 0 {
            defer { av_packet_unref(pkt) }
            guard pkt.pointee.stream_index == streamIndex else { continue }
            scannedPackets += 1
            if avcodec_send_packet(codecCtx, pkt) >= 0 {
                let recv = avcodec_receive_frame(codecCtx, frm)
                if recv == 0 && frm.pointee.width > 0 && frm.pointee.height > 0 {
                    decoded = true
                    break
                }
            }
        }

        guard decoded else { return nil }

        let srcW = Int(frm.pointee.width)
        let srcH = Int(frm.pointee.height)
        let srcFmt = AVPixelFormat(rawValue: frm.pointee.format)
        let maxW = 780
        let dstW = min(srcW, maxW)
        let dstH = max(2, Int((Double(srcH) * Double(dstW) / Double(max(srcW, 1))).rounded()))

        guard let sws = sws_getContext(
            Int32(srcW), Int32(srcH), srcFmt,
            Int32(dstW), Int32(dstH), AV_PIX_FMT_RGBA,
            Int32(SWS_BILINEAR.rawValue), nil, nil, nil
        ) else {
            return nil
        }
        defer { sws_freeContext(sws) }

        let bytesPerRow = dstW * 4
        var rgbaBuffer = [UInt8](repeating: 0, count: bytesPerRow * dstH)
        let scaledOK = rgbaBuffer.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let basePtr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            var dstData: [UnsafeMutablePointer<UInt8>?] = [basePtr, nil, nil, nil]
            var dstLinesize: [Int32] = [Int32(bytesPerRow), 0, 0, 0]
            let srcData: [UnsafePointer<UInt8>?] = [
                UnsafePointer(frm.pointee.data.0),
                UnsafePointer(frm.pointee.data.1),
                UnsafePointer(frm.pointee.data.2),
                UnsafePointer(frm.pointee.data.3)
            ]
            let srcLinesize: [Int32] = [
                frm.pointee.linesize.0,
                frm.pointee.linesize.1,
                frm.pointee.linesize.2,
                frm.pointee.linesize.3
            ]
            let outH = sws_scale(sws, srcData, srcLinesize, 0, Int32(srcH), &dstData, &dstLinesize)
            return outH > 0
        }
        guard scaledOK else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let provider = CGDataProvider(data: Data(rgbaBuffer) as CFData),
              let cgImage = CGImage(
                width: dstW,
                height: dstH,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
