import AppKit
import ATPCore
import CMPVHeaders
import Darwin
import OpenGL.GL3
import QuartzCore

private let openglFrameworkHandle: UnsafeMutableRawPointer? = dlopen(
    "/System/Library/Frameworks/OpenGL.framework/OpenGL",
    RTLD_NOW | RTLD_LOCAL
)

private func mpvGetGLProcAddress(_ ctx: UnsafeMutableRawPointer?, _ name: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    guard let name, let handle = openglFrameworkHandle else { return nil }
    return dlsym(handle, name)
}

private func mpvRenderUpdateCallback(_ ctx: UnsafeMutableRawPointer?) {
    guard let ctx else { return }
    let layer = Unmanaged<MPVOpenGLLayer>.fromOpaque(ctx).takeUnretainedValue()
    DispatchQueue.main.async { [weak layer] in
        layer?.requestRedraw()
    }
}

struct CapturedRGBFrame {
    let data: Data
    let width: Int
    let height: Int
    let stride: Int
}

/// 基于 CAOpenGLLayer 的原生 Core Animation 视频渲染层：
/// - 支持 VideoToolbox 零拷贝硬解；
/// - 与上层 AppKit 液态玻璃浮层无缝合成（无 Z-order 遮挡问题）；
/// - 按需触发重绘（isAsynchronous = false），静止/暂停时零 GPU 空转；
/// - 附带轻量 FBO 采样通道供顶部跑马灯自动检测。
final class MPVOpenGLLayer: CAOpenGLLayer {
    private var lib: MPVLibrary?
    private var mpvHandle: OpaquePointer?
    private var renderContext: OpaquePointer?
    private var cglContext: CGLContextObj?
    private var attached = false

    private var pendingCapture: (osdDims: OSDDimensions?, completion: (CapturedRGBFrame?) -> Void)?

    override init() {
        super.init()
        isAsynchronous = false
        isOpaque = true
        needsDisplayOnBoundsChange = true
        contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(library: MPVLibrary, handle: OpaquePointer) throws {
        self.lib = library
        self.mpvHandle = handle
        self.attached = true
        if let ctx = cglContext {
            try createRenderContextIfNeeded(on: ctx)
        }
        requestRedraw()
    }

    func detach() {
        attached = false
        if let cap = pendingCapture {
            pendingCapture = nil
            cap.completion(nil)
        }
        destroyRenderContext()
        mpvHandle = nil
        lib = nil
        setNeedsDisplay()
    }

    func requestRedraw() {
        setNeedsDisplay()
    }

    func captureFrame(osdDims: OSDDimensions?, completion: @escaping (CapturedRGBFrame?) -> Void) {
        guard attached, renderContext != nil else {
            completion(nil)
            return
        }
        if let old = pendingCapture {
            old.completion(nil)
        }
        pendingCapture = (osdDims, completion)
        setNeedsDisplay()
    }

    override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj {
        let attrs: [CGLPixelFormatAttribute] = [
            kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(kCGLOGLPVersion_3_2_Core.rawValue),
            kCGLPFAAccelerated,
            kCGLPFADoubleBuffer,
            kCGLPFAAllowOfflineRenderers,
            kCGLPFASupportsAutomaticGraphicsSwitching,
            CGLPixelFormatAttribute(0),
        ]
        var pix: CGLPixelFormatObj?
        var count: GLint = 0
        CGLChoosePixelFormat(attrs, &pix, &count)
        if let pix { return pix }
        return super.copyCGLPixelFormat(forDisplayMask: mask)
    }

    override func copyCGLContext(forPixelFormat pf: CGLPixelFormatObj) -> CGLContextObj {
        let ctx = super.copyCGLContext(forPixelFormat: pf)
        self.cglContext = ctx
        return ctx
    }

    override func releaseCGLContext(_ ctx: CGLContextObj) {
        destroyRenderContext()
        if cglContext == ctx {
            cglContext = nil
        }
        super.releaseCGLContext(ctx)
    }

    private func createRenderContextIfNeeded(on ctx: CGLContextObj) throws {
        guard attached, renderContext == nil, let library = lib, let mpv = mpvHandle else { return }
        CGLLockContext(ctx)
        defer { CGLUnlockContext(ctx) }
        CGLSetCurrentContext(ctx)

        let apiType = strdup(MPV_RENDER_API_TYPE_OPENGL)!
        defer { free(apiType) }
        var glInit = mpv_opengl_init_params(
            get_proc_address: mpvGetGLProcAddress,
            get_proc_address_ctx: nil
        )
        var renderCtx: OpaquePointer?
        let status: CInt = withUnsafeMutablePointer(to: &glInit) { glPtr in
            var params: [mpv_render_param] = [
                mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: apiType),
                mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: glPtr),
                mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
            ]
            return params.withUnsafeMutableBufferPointer { buf in
                library.mpv_render_context_create(&renderCtx, mpv, buf.baseAddress)
            }
        }
        if status < 0 || renderCtx == nil {
            throw MPVError.initFailed("render_context_create: \(library.errorMessage(status))")
        }
        self.renderContext = renderCtx
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        library.mpv_render_context_set_update_callback(renderCtx, mpvRenderUpdateCallback, selfPtr)
    }

    private func destroyRenderContext() {
        guard let renderCtx = renderContext, let library = lib else { return }
        renderContext = nil
        library.mpv_render_context_set_update_callback(renderCtx, nil, nil)
        if let ctx = cglContext {
            CGLLockContext(ctx)
            CGLSetCurrentContext(ctx)
            library.mpv_render_context_free(renderCtx)
            CGLSetCurrentContext(nil)
            CGLUnlockContext(ctx)
        } else {
            library.mpv_render_context_free(renderCtx)
        }
    }

    override func draw(
        inCGLContext ctx: CGLContextObj,
        pixelFormat pf: CGLPixelFormatObj,
        forLayerTime t: CFTimeInterval,
        displayTime ts: UnsafePointer<CVTimeStamp>?
    ) {
        self.cglContext = ctx
        CGLSetCurrentContext(ctx)

        if attached && renderContext == nil {
            try? createRenderContextIfNeeded(on: ctx)
        }

        let scale = contentsScale > 0 ? contentsScale : 1.0
        let pixelW = max(1, Int32((bounds.width * scale).rounded()))
        let pixelH = max(1, Int32((bounds.height * scale).rounded()))

        guard attached, let renderCtx = renderContext, let library = lib else {
            glClearColor(0.027, 0.031, 0.043, 1.0)
            glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
            glFlush()
            return
        }

        var currentFBO: GLint = 0
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &currentFBO)
        var fbo = mpv_opengl_fbo(fbo: currentFBO, w: pixelW, h: pixelH, internal_format: 0)
        var flipY: CInt = 1

        withUnsafeMutablePointer(to: &fbo) { fboPtr in
            withUnsafeMutablePointer(to: &flipY) { flipPtr in
                var params: [mpv_render_param] = [
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fboPtr),
                    mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flipPtr),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                _ = params.withUnsafeMutableBufferPointer { buf in
                    library.mpv_render_context_render(renderCtx, buf.baseAddress)
                }
            }
        }

        if let capture = pendingCapture {
            pendingCapture = nil
            let frame = readDownsampledRGB(pixelW: Int(pixelW), pixelH: Int(pixelH), osdDims: capture.osdDims)
            DispatchQueue.main.async {
                capture.completion(frame)
            }
        }

        glFlush()
        library.mpv_render_context_report_swap(renderCtx)
    }

    private func readDownsampledRGB(pixelW: Int, pixelH: Int, osdDims: OSDDimensions?) -> CapturedRGBFrame? {
        guard pixelW >= 64, pixelH >= 48 else { return nil }
        var cropX = 0
        var cropYTop = 0
        var cropW = pixelW
        var cropH = pixelH
        if let d = osdDims, d.w > 0, d.h > 0 {
            let ml = max(0.0, d.ml)
            let mr = max(0.0, d.mr)
            let mt = max(0.0, d.mt)
            let mb = max(0.0, d.mb)
            let vw = max(1.0, d.w - ml - mr)
            let vh = max(1.0, d.h - mt - mb)
            cropX = max(0, min(pixelW - 1, Int((Double(pixelW) * (ml / d.w)).rounded())))
            cropYTop = max(0, min(pixelH - 1, Int((Double(pixelH) * (mt / d.h)).rounded())))
            cropW = max(1, min(pixelW - cropX, Int((Double(pixelW) * (vw / d.w)).rounded())))
            cropH = max(1, min(pixelH - cropYTop, Int((Double(pixelH) * (vh / d.h)).rounded())))
        }
        guard cropW >= 64, cropH >= 48 else { return nil }

        let glY = max(0, pixelH - cropYTop - cropH)
        var raw = Data(count: cropW * cropH * 3)
        glPixelStorei(GLenum(GL_PACK_ALIGNMENT), 1)
        raw.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                glReadPixels(GLint(cropX), GLint(glY), GLsizei(cropW), GLsizei(cropH), GLenum(GL_RGB), GLenum(GL_UNSIGNED_BYTE), base)
            }
        }

        // 缩放到 <= 480x270 并翻转 Y 轴为从上到下 RGB888，单次采样 < 1ms
        let targetW = min(480, cropW)
        let targetH = max(90, min(270, Int((Double(targetW * cropH) / Double(max(1, cropW))).rounded())))
        let stride = targetW * 3
        var out = Data(count: targetH * stride)
        raw.withUnsafeBytes { srcBuf in
            out.withUnsafeMutableBytes { dstBuf in
                guard let src = srcBuf.bindMemory(to: UInt8.self).baseAddress,
                      let dst = dstBuf.bindMemory(to: UInt8.self).baseAddress else { return }
                for y in 0..<targetH {
                    let topDownSrcY = min(cropH - 1, (y * cropH) / targetH)
                    let glSrcY = cropH - 1 - topDownSrcY
                    let srcRow = glSrcY * cropW * 3
                    let dstRow = y * stride
                    for x in 0..<targetW {
                        let sx = min(cropW - 1, (x * cropW) / targetW)
                        let sIdx = srcRow + sx * 3
                        let dIdx = dstRow + x * 3
                        dst[dIdx] = src[sIdx]
                        dst[dIdx + 1] = src[sIdx + 1]
                        dst[dIdx + 2] = src[sIdx + 2]
                    }
                }
            }
        }
        return CapturedRGBFrame(data: out, width: targetW, height: targetH, stride: stride)
    }
}

/// 承载 MPVOpenGLLayer 的 AppKit 视频视图（自动响应 Retina 缩放与双击全屏）。
final class MPVVideoView: NSView {
    let mpvLayer = MPVOpenGLLayer()
    var onDoubleClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = mpvLayer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeBackingLayer() -> CALayer {
        mpvLayer
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        mpvLayer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        mpvLayer.requestRedraw()
    }

    override func layout() {
        super.layout()
        mpvLayer.frame = bounds
        mpvLayer.requestRedraw()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        super.mouseDown(with: event)
    }

    func attachMPV(library: MPVLibrary, handle: OpaquePointer) throws {
        try mpvLayer.attach(library: library, handle: handle)
    }

    func detachMPV() {
        mpvLayer.detach()
    }

    func captureVideoFrame(osdDims: OSDDimensions?, completion: @escaping (CapturedRGBFrame?) -> Void) {
        mpvLayer.captureFrame(osdDims: osdDims, completion: completion)
    }
}
