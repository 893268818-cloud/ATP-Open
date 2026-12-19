import CoreImage
import CryptoKit
import ImageIO
import SwiftUI
import UIKit

/// 带内存 + 磁盘双层缓存、自动重试、按需降采样、后台预解码与预模糊氛围图生成的电视图片引擎。
/// 专为 Apple TV 4K 60fps 流畅滑屏设计：
/// - 内存命中同步零延迟直出，不派发冗余异步 Task 或淡入动画
/// - 磁盘哈希/存在性检查与 ImageIO 降采样 + `preparingForDisplay()` 全在后台线程完成，主线程 0 阻塞
/// - 氛围底光离线一次性生成 48px 极小预模糊纹理，渲染开销 < 0.01ms（彻底替代 4K 实时 `.blur(radius: 95)`）
final class TVArtworkCache: @unchecked Sendable {
    static let shared = TVArtworkCache()

    private let memory = NSCache<NSString, UIImage>()
    private let stateLock = NSLock()
    private var networkConfig = ScraperNetworkConfig()
    private var session: URLSession
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let diskDirectory: URL
    private let userAgent = "ATP-TV/1.5 (https://github.com/893268818-cloud/ATP-Open)"
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    init() {
        memory.countLimit = 420
        // 客厅 Apple TV 4K（3 GB 内存机型）为 4K HDR 播放留足余量，收到系统内存紧张通知时自动释放位图缓存
        memory.totalCostLimit = 120 * 1024 * 1024

        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("ArtworkCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.diskDirectory = dir
        self.session = URLSession(configuration: ScraperNetworkConfig().makeSessionConfiguration(
            requestTimeout: 10,
            resourceTimeout: 20,
            allowProxyFailover: true
        ))

        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.memory.removeAllObjects()
        }
    }

    func updateNetworkConfig(_ config: ScraperNetworkConfig) {
        stateLock.lock()
        let changed = (networkConfig != config)
        networkConfig = config
        if changed {
            session = URLSession(configuration: config.makeSessionConfiguration(
                requestTimeout: 10,
                resourceTimeout: 20,
                allowProxyFailover: true
            ))
        }
        stateLock.unlock()
    }

    private func currentNetworkAndSession() -> (ScraperNetworkConfig, URLSession) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (networkConfig, session)
    }

    /// 同步读取内存缓存，供 SwiftUI 视图首帧直接渲染，滑动海报墙零闪烁。
    func cachedImage(for url: URL?, maxPixelSize: CGFloat = 960) -> UIImage? {
        guard let url else { return nil }
        let key = cacheKey(for: url, maxPixelSize: maxPixelSize)
        return memory.object(forKey: key as NSString)
    }

    /// 同步读取预模糊氛围底光纹理（极小位图，渲染几乎零 GPU 开销）。
    func cachedAmbientGlow(for url: URL?) -> UIImage? {
        guard let url else { return nil }
        let key = ambientCacheKey(for: url)
        return memory.object(forKey: key as NSString)
    }

    private func lookupOrStartTask(
        key: String,
        create: () -> Task<UIImage?, Never>
    ) -> Task<UIImage?, Never> {
        stateLock.withLock {
            if let existing = inFlight[key] {
                return existing
            }
            let created = create()
            inFlight[key] = created
            return created
        }
    }

    private func removeInFlight(key: String) {
        stateLock.withLock {
            _ = inFlight.removeValue(forKey: key)
        }
    }

    /// 异步加载远程或本地文件图片（内存 → 后台磁盘解码 → 网络重试 + 落盘）。
    func loadImage(for url: URL, maxPixelSize: CGFloat = 960) async -> UIImage? {
        let key = cacheKey(for: url, maxPixelSize: maxPixelSize)
        if let hit = memory.object(forKey: key as NSString) {
            return hit
        }

        if url.isFileURL {
            let decoded = await Task.detached(priority: .userInitiated) { [self] in
                self.decodeImage(at: url, maxPixelSize: maxPixelSize)
            }.value
            if let decoded {
                storeInMemory(decoded, key: key)
            }
            return decoded
        }

        // 去重合并同 URL 并发请求，并把磁盘 SHA256 / fileExists / 解码全部放到后台线程，确保主线程零 IO 阻塞
        let task = lookupOrStartTask(key: key) {
            Task.detached(priority: .userInitiated) { [self] in
                defer { self.removeInFlight(key: key) }

                let diskURL = self.diskFileURL(for: url)
                if FileManager.default.fileExists(atPath: diskURL.path) {
                    if let decoded = self.decodeImage(at: diskURL, maxPixelSize: maxPixelSize) {
                        self.storeInMemory(decoded, key: key)
                        return decoded
                    }
                    try? FileManager.default.removeItem(at: diskURL)
                }

                let (netCfg, activeSession) = self.currentNetworkAndSession()
                let effectiveURL = netCfg.rewrittenArtworkURL(url) ?? url
                let image = await self.fetchAndPersist(
                    originalURL: url,
                    effectiveURL: effectiveURL,
                    diskURL: diskURL,
                    session: activeSession,
                    maxPixelSize: maxPixelSize
                )
                if let image {
                    self.storeInMemory(image, key: key)
                }
                return image
            }
        }

        return await task.value
    }

    /// 离线生成极轻量的 64px 预模糊氛围底光纹理，彻底取代 4K 实时 GPU 高斯模糊。
    func loadAmbientGlow(for url: URL) async -> UIImage? {
        let key = ambientCacheKey(for: url)
        if let hit = memory.object(forKey: key as NSString) {
            return hit
        }
        guard let source = await loadImage(for: url, maxPixelSize: 120) else {
            return nil
        }
        let glow = await Task.detached(priority: .utility) { [self] in
            self.makeSoftAmbientImage(from: source)
        }.value
        if let glow {
            storeInMemory(glow, key: key)
        }
        return glow
    }

    /// 后台预热首屏及邻近海报进内存，确保首次滑屏全程 60fps 零解码抖动。
    func prefetch(urls: [URL], maxPixelSize: CGFloat = 440, maxCount: Int = 42) {
        let unique = Array(urls.prefix(maxCount))
        guard !unique.isEmpty else { return }
        Task.detached(priority: .utility) { [self] in
            await withTaskGroup(of: Void.self) { group in
                let maxConcurrent = 4
                var idx = 0
                func schedule() {
                    guard idx < unique.count else { return }
                    let target = unique[idx]
                    idx += 1
                    group.addTask {
                        if self.cachedImage(for: target, maxPixelSize: maxPixelSize) == nil {
                            _ = await self.loadImage(for: target, maxPixelSize: maxPixelSize)
                        }
                    }
                }
                for _ in 0..<min(maxConcurrent, unique.count) {
                    schedule()
                }
                while await group.next() != nil {
                    schedule()
                }
            }
        }
    }

    /// 加载本地抽帧目录 `Caches/LocalStills/<fileName>` 下的图片。
    func loadLocalStill(fileName: String, maxPixelSize: CGFloat = 560) async -> UIImage? {
        let fileURL = LocalLibraryStore.localStillsDirectory.appendingPathComponent(fileName)
        return await loadImage(for: fileURL, maxPixelSize: maxPixelSize)
    }

    func cachedLocalStill(fileName: String, maxPixelSize: CGFloat = 560) -> UIImage? {
        let fileURL = LocalLibraryStore.localStillsDirectory.appendingPathComponent(fileName)
        return cachedImage(for: fileURL, maxPixelSize: maxPixelSize)
    }

    private func fetchAndPersist(
        originalURL: URL,
        effectiveURL: URL,
        diskURL: URL,
        session: URLSession,
        maxPixelSize: CGFloat
    ) async -> UIImage? {
        var candidateURLs: [URL] = [effectiveURL]
        if effectiveURL != originalURL {
            candidateURLs.append(originalURL)
        }
        if effectiveURL.host?.contains("tvmaze.com") == true,
           effectiveURL.absoluteString.contains("/original_untouched/") {
            let portrait = effectiveURL.absoluteString.replacingOccurrences(of: "/original_untouched/", with: "/medium_portrait/")
            if let u = URL(string: portrait) { candidateURLs.append(u) }
            let landscape = effectiveURL.absoluteString.replacingOccurrences(of: "/original_untouched/", with: "/medium_landscape/")
            if let u = URL(string: landscape) { candidateURLs.append(u) }
        }

        for candidate in candidateURLs {
            for attempt in 0..<2 {
                if Task.isCancelled { return nil }
                var req = URLRequest(url: candidate)
                req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                req.cachePolicy = .returnCacheDataElseLoad
                do {
                    let (data, resp) = try await session.data(for: req)
                    guard let http = resp as? HTTPURLResponse,
                          (200...299).contains(http.statusCode),
                          data.count > 256 else {
                        if attempt == 0 {
                            try? await Task.sleep(for: .milliseconds(320))
                        }
                        continue
                    }
                    if let decoded = self.decodeImage(data: data, maxPixelSize: maxPixelSize) {
                        try? data.write(to: diskURL, options: .atomic)
                        return decoded
                    }
                } catch {
                    if attempt == 0 {
                        try? await Task.sleep(for: .milliseconds(380))
                    }
                }
            }
        }
        return nil
    }

    private func storeInMemory(_ image: UIImage, key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        memory.setObject(image, forKey: key as NSString, cost: max(cost, 1))
    }

    private func cacheKey(for url: URL, maxPixelSize: CGFloat) -> String {
        "\(Int(maxPixelSize.rounded())):\(url.absoluteString)"
    }

    private func ambientCacheKey(for url: URL) -> String {
        "ambient:\(url.absoluteString)"
    }

    private nonisolated func diskFileURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return diskDirectory.appendingPathComponent("\(hex).img")
    }

    private nonisolated func decodeImage(at fileURL: URL, maxPixelSize: CGFloat) -> UIImage? {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else { return nil }
        return downsample(source: source, maxPixelSize: maxPixelSize)
    }

    private nonisolated func decodeImage(data: Data, maxPixelSize: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return downsample(source: source, maxPixelSize: maxPixelSize)
    }

    private nonisolated func downsample(source: CGImageSource, maxPixelSize: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, Int(maxPixelSize.rounded()))
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            let img = UIImage(cgImage: cg)
            return img.preparingForDisplay() ?? img
        }
        if let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            let img = UIImage(cgImage: cg)
            return img.preparingForDisplay() ?? img
        }
        return nil
    }

    /// 把缩略图在后台一次性合成为 64px 柔光纹理（带轻微饱和度增强与边缘延伸防黑边）。
    private nonisolated func makeSoftAmbientImage(from image: UIImage) -> UIImage? {
        guard let cg = image.cgImage else { return image }
        let input = CIImage(cgImage: cg)
        let extent = input.extent
        guard extent.width > 0, extent.height > 0 else { return image }

        // 先缩到 ~64px 长边，保证模糊只需极少像素运算且视觉过渡极度平滑
        let scale = 64.0 / max(extent.width, extent.height)
        let scaled = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let targetRect = scaled.extent.integral

        let saturated = scaled.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 1.28,
            kCIInputContrastKey: 1.04
        ])
        let blurred = saturated
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 9.0])
            .cropped(to: targetRect)

        guard let outCG = Self.ciContext.createCGImage(blurred, from: targetRect) else {
            return image
        }
        let out = UIImage(cgImage: outCG)
        return out.preparingForDisplay() ?? out
    }
}

/// 统一的电视影院级图片视图（无 GeometryReader 单遍布局 + 内存命中零异步开销 + 后台预解码）。
struct TVArtworkImage<Placeholder: View>: View {
    let url: URL?
    var localStillFileName: String? = nil
    var contentMode: ContentMode = .fill
    var alignment: Alignment = .center
    var maxPixelSize: CGFloat = 960
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var loadedImage: UIImage?
    @State private var loadedKey: String = ""

    private var requestKey: String {
        "\(localStillFileName ?? "")|\(url?.absoluteString ?? "")|\(Int(maxPixelSize))"
    }

    private var immediateImage: UIImage? {
        if loadedKey == requestKey, let loadedImage {
            return loadedImage
        }
        if let local = localStillFileName, !local.isEmpty,
           let cached = TVArtworkCache.shared.cachedLocalStill(fileName: local, maxPixelSize: maxPixelSize) {
            return cached
        }
        if let cached = TVArtworkCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize) {
            return cached
        }
        return nil
    }

    var body: some View {
        let currentImage = immediateImage
        Color.clear
            .overlay(alignment: alignment) {
                if let img = currentImage {
                    Image(uiImage: img)
                        .renderingMode(.original)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                } else {
                    placeholder()
                }
            }
            .clipped()
            .task(id: requestKey) {
                let key = requestKey
                // 内存缓存已命中时直接返回，滑屏复用单元格零 Task 抖动与冗余重绘
                if currentImage != nil {
                    return
                }
                if let local = localStillFileName, !local.isEmpty,
                   let img = await TVArtworkCache.shared.loadLocalStill(fileName: local, maxPixelSize: maxPixelSize) {
                    guard !Task.isCancelled else { return }
                    loadedKey = key
                    loadedImage = img
                    return
                }
                guard let url else {
                    if loadedImage != nil {
                        loadedKey = key
                        loadedImage = nil
                    }
                    return
                }
                if let img = await TVArtworkCache.shared.loadImage(for: url, maxPixelSize: maxPixelSize) {
                    guard !Task.isCancelled else { return }
                    loadedKey = key
                    loadedImage = img
                }
            }
    }
}
