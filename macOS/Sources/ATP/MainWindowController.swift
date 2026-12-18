import AppKit
import ATPCore
import Foundation
import UniformTypeIdentifiers

/// 沉浸式原生 macOS 主窗口：单窗口双页（片库 WKWebView / 原生 libmpv 播放页），彻底消除 Qt 全屏标题栏问题。
final class MainWindowController: NSWindowController, NSWindowDelegate {
    private static let toolbarIdentifier = NSToolbar.Identifier("ATPMacImmersiveToolbar")

    private let backend: BackendProcess
    private let settings: PlayerSettings
    private let libraryView = LibraryWebViewContainer(frame: .zero)
    private let playerController: PlayerController
    private var downloadsController: DownloadsWindowController?

    private var showingPlayer: Bool = false
    private var isFullscreen: Bool = false
    private var localEventMonitor: Any?

    init(backend: BackendProcess, settings: PlayerSettings) {
        self.backend = backend
        self.settings = settings
        self.playerController = PlayerController(backend: backend, settings: settings)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1360, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "ATP"
        window.contentMinSize = NSSize(width: 1000, height: 680)
        window.minSize = NSSize(width: 1000, height: 680)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = ATPTheme.bg
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
        window.collectionBehavior = [.fullScreenPrimary]

        super.init(window: window)
        window.delegate = self

        attachUnifiedToolbar()
        setupViews()
        window.setContentSize(NSSize(width: 1360, height: 860))
        window.center()
        wireCallbacks()
        installEventMonitor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func loadInitialLibrary() {
        libraryView.loadLibrary(baseURL: backend.baseURL, token: backend.token)
        libraryView.syncFullscreenState(isFullscreen)
    }

    func showDownloadsPanel(address: String = "", title: String = "") {
        if downloadsController == nil {
            downloadsController = DownloadsWindowController(backend: backend)
        }
        downloadsController?.present(address: address, title: title, relativeTo: window)
    }

    func toggleFullscreen() {
        window?.toggleFullScreen(nil)
    }

    func navigateLibraryBack() {
        guard !showingPlayer else { return }
        if libraryView.webView.canGoBack {
            libraryView.webView.goBack()
        } else {
            libraryView.webView.evaluateJavaScript("history.back()", completionHandler: nil)
        }
    }

    func navigateLibraryForward() {
        guard !showingPlayer else { return }
        if libraryView.webView.canGoForward {
            libraryView.webView.goForward()
        } else {
            libraryView.webView.evaluateJavaScript("history.forward()", completionHandler: nil)
        }
    }

    func reloadLibrary() {
        guard !showingPlayer else { return }
        libraryView.webView.reload()
    }

    func prepareForTermination() {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
        playerController.shutdown()
        downloadsController?.shutdown()
        libraryView.trimCaches()
    }

    // MARK: - 内部装配

    private func attachUnifiedToolbar() {
        guard let window, !isFullscreen else { return }
        if window.toolbar == nil {
            let tb = NSToolbar(identifier: Self.toolbarIdentifier)
            tb.showsBaselineSeparator = false
            window.toolbar = tb
        }
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
    }

    private func detachToolbarForFullscreen() {
        guard let window else { return }
        window.toolbar = nil
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
    }

    private func setTrafficLightsVisible(_ visible: Bool) {
        guard let window, !isFullscreen else { return }
        let hidden = !visible
        window.standardWindowButton(.closeButton)?.isHidden = hidden
        window.standardWindowButton(.miniaturizeButton)?.isHidden = hidden
        window.standardWindowButton(.zoomButton)?.isHidden = hidden
    }

    private func setupViews() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = ATPTheme.bg.cgColor

        libraryView.translatesAutoresizingMaskIntoConstraints = true
        libraryView.frame = content.bounds
        libraryView.autoresizingMask = [.width, .height]

        playerController.view.translatesAutoresizingMaskIntoConstraints = true
        playerController.view.frame = content.bounds
        playerController.view.autoresizingMask = [.width, .height]
        playerController.view.isHidden = true

        content.addSubview(libraryView)
        content.addSubview(playerController.view)
    }

    private func wireCallbacks() {
        libraryView.onAction = { [weak self] action, params in
            self?.handleWebAction(action, params: params)
        }

        playerController.isPlayerActive = { [weak self] in self?.showingPlayer ?? false }
        playerController.isFullscreen = { [weak self] in self?.isFullscreen ?? false }
        playerController.onTitleChanged = { [weak self] title in self?.window?.title = title }
        playerController.onToggleFullscreen = { [weak self] in self?.toggleFullscreen() }
        playerController.onOpenDownload = { [weak self] addr, title in
            self?.showDownloadsPanel(address: addr, title: title)
        }
        playerController.onHUDVisibilityChanged = { [weak self] visible in
            guard let self else { return }
            self.setTrafficLightsVisible(visible || !self.showingPlayer)
        }
        playerController.onWindowDrag = { [weak self] event in
            guard let self, !self.isFullscreen else { return }
            self.window?.performDrag(with: event)
        }
        playerController.onWindowZoom = { [weak self] in
            guard let self, !self.isFullscreen else { return }
            self.window?.performZoom(nil)
        }
        playerController.onBackToLibrary = { [weak self] titleID, lineID in
            self?.switchToLibrary(titleID: titleID, lineID: lineID)
        }
    }

    private func handleWebAction(_ action: String, params: [String: Any]) {
        switch action {
        case "window-drag":
            if !isFullscreen, let event = NSApp.currentEvent {
                window?.performDrag(with: event)
            }
        case "window-zoom":
            if !isFullscreen {
                window?.performZoom(nil)
            }
        case "downloads":
            showDownloadsPanel()
        case "add-source":
            let kind = (params["kind"] as? String) ?? "folder"
            pickAndAddSource(kind: kind)
        case "play":
            if let ep = intParam(params["episode"]) {
                switchToPlayer()
                playerController.playLocalEpisode(id: ep)
            }
        case "play-online":
            if let ref = params["ref"] as? String,
               let lineID = params["line"] as? String,
               let idx = intParam(params["index"]) {
                switchToPlayer()
                playerController.playOnline(ref: ref, lineID: lineID, index: idx)
            }
        case "download-online":
            if let ref = params["ref"] as? String,
               let lineID = params["line"] as? String,
               let idx = intParam(params["index"]) {
                resolveOnlineDownload(ref: ref, lineID: lineID, index: idx)
            }
        default:
            break
        }
    }

    private func intParam(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s) }
        return nil
    }

    private func switchToPlayer() {
        showingPlayer = true
        playerController.view.isHidden = false
        playerController.syncFullscreenLayout(isFullscreen)
        setTrafficLightsVisible(true)
        window?.makeFirstResponder(playerController.view)
    }

    private func switchToLibrary(titleID: String?, lineID: String?) {
        showingPlayer = false
        playerController.view.isHidden = true
        if isFullscreen {
            window?.toggleFullScreen(nil)
        }
        setTrafficLightsVisible(true)
        window?.title = "ATP"
        libraryView.focusWebView()
        libraryView.notifyDesktopRefresh(titleID: titleID, lineID: lineID)
    }

    private func pickAndAddSource(kind: String) {
        let panel = NSOpenPanel()
        if kind == "playlist" {
            panel.title = "选择 M3U 片库"
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowedContentTypes = [
                UTType(filenameExtension: "m3u") ?? .plainText,
                UTType(filenameExtension: "m3u8") ?? .plainText,
            ]
        } else {
            panel.title = "选择视频文件夹"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            do {
                try await backend.addSource(path: url.path)
                libraryView.notifySourceMessage("已添加，正在后台扫描。", isError: false)
            } catch {
                libraryView.notifySourceMessage(error.localizedDescription, isError: true)
            }
        }
    }

    private func resolveOnlineDownload(ref: String, lineID: String, index: Int) {
        Task { @MainActor in
            do {
                let details = try await backend.fetchPlaybackTitle(ref: ref)
                guard let line = details.lines.first(where: { $0.id == lineID }),
                      index >= 0, index < line.episodes.count else {
                    showAlert("这条线路上没有找到所选剧集。")
                    return
                }
                if downloadsController == nil {
                    downloadsController = DownloadsWindowController(backend: backend)
                }
                downloadsController?.resolveOnlineDownload(episode: line.episodes[index], relativeTo: window)
            } catch {
                showAlert(error.localizedDescription)
            }
        }
    }

    private func showAlert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "ATP"
        alert.informativeText = message
        alert.alertStyle = .warning
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - 键盘与指针事件监听

    private func installEventMonitor() {
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .leftMouseDown]) { [weak self] event in
            guard let self, let win = self.window, event.window === win else { return event }
            switch event.type {
            case .mouseMoved:
                if self.showingPlayer {
                    self.playerController.handlePointerMove(screenPoint: NSEvent.mouseLocation)
                }
                return event
            case .leftMouseDown:
                if self.showingPlayer {
                    self.playerController.handleUserInteraction(screenPoint: NSEvent.mouseLocation)
                }
                return event
            case .keyDown:
                if self.handleKeyDown(event) {
                    return nil
                }
                return event
            default:
                return event
            }
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = event.keyCode

        // F11 全屏切换
        if code == 103 && mods.isEmpty {
            toggleFullscreen()
            return true
        }
        // Ctrl+Cmd+F 全屏切换
        if code == 3 && mods == [.control, .command] {
            toggleFullscreen()
            return true
        }
        // Cmd+J 下载面板
        if code == 38 && mods == [.command] {
            showDownloadsPanel()
            return true
        }

        // 以下播放快捷键仅在播放页生效，绝不拦截片库搜索框输入
        guard showingPlayer else { return false }

        if code == 53 && mods.isEmpty { // Esc
            if isFullscreen {
                toggleFullscreen()
            } else {
                playerController.returnToLibrary()
            }
            return true
        }
        if code == 49 && mods.isEmpty { // Space
            playerController.togglePause()
            return true
        }
        if code == 124 && mods.isEmpty { // Right
            playerController.nudge(10)
            return true
        }
        if code == 123 && mods.isEmpty { // Left
            playerController.nudge(-10)
            return true
        }
        if code == 126 && mods.isEmpty { // Up
            playerController.stepVolume(5)
            return true
        }
        if code == 125 && mods.isEmpty { // Down
            playerController.stepVolume(-5)
            return true
        }
        if code == 46 && mods.isEmpty { // M
            playerController.toggleMute()
            return true
        }
        if code == 124 && mods == [.control] { // Ctrl+Right
            playerController.playSibling(next: true)
            return true
        }
        if code == 123 && mods == [.control] { // Ctrl+Left
            playerController.playSibling(next: false)
            return true
        }
        return false
    }

    // MARK: - NSWindowDelegate

    func windowWillEnterFullScreen(_ notification: Notification) {
        isFullscreen = true
        detachToolbarForFullscreen()
        libraryView.syncFullscreenState(true)
        playerController.syncFullscreenLayout(true)
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        isFullscreen = true
        detachToolbarForFullscreen()
        libraryView.syncFullscreenState(true)
        playerController.syncFullscreenLayout(true)
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        isFullscreen = false
        libraryView.syncFullscreenState(false)
        playerController.syncFullscreenLayout(false)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        isFullscreen = false
        attachUnifiedToolbar()
        setTrafficLightsVisible(!showingPlayer || playerController.hudVisible)
        libraryView.syncFullscreenState(false)
        playerController.syncFullscreenLayout(false)
    }

    func windowWillClose(_ notification: Notification) {
        prepareForTermination()
        NSApp.terminate(nil)
    }
}
