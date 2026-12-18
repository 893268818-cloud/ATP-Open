import AppKit
import ATPCore
import Foundation

private func findExternalTool(_ name: String) -> String? {
    let fm = FileManager.default
    var searchDirs: [String] = []
    if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
        searchDirs.append(contentsOf: pathEnv.split(separator: ":").map(String.init))
    }
    searchDirs.append(contentsOf: ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"])
    for dir in searchDirs {
        let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name).path
        if fm.isExecutableFile(atPath: candidate) {
            return candidate
        }
    }
    return nil
}

/// 单个离线下载任务（与 downloads.py 的 DownloadJob 逻辑 1:1 等价）。
final class DownloadTaskItem {
    enum State {
        case active
        case done
        case failed
    }

    let id = UUID()
    let address: String
    let title: String
    let directory: URL
    var kind: DownloadLinkKind
    var state: State = .active
    var progress: Double? = nil // nil 表示不确定进度（忙碌动画）
    var statusText: String = "准备下载…"
    var resultURL: URL?
    var isWorking: Bool = false

    private var process: Process?
    private var outputPipe: Pipe?
    private var tempDir: URL?
    private var mediaFile: URL?
    private var outputTail: String = ""
    private var cancelled: Bool = false
    var onUpdate: (() -> Void)?

    init(address: String, title: String, directory: URL) {
        self.address = address
        self.title = title
        self.directory = directory
        self.kind = detectLinkKind(address)
    }

    func begin() {
        cancelled = false
        resultURL = nil
        if kind == .invalid {
            kind = detectLinkKind(address)
        }
        let toolName = kind == .hls ? "ffmpeg" : "aria2c"
        guard let executable = findExternalTool(toolName) else {
            let pkg = kind == .hls ? "ffmpeg" : "aria2"
            finish(message: "缺少 \(toolName)，可用 brew install \(pkg) 安装。", ok: false)
            return
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if tempDir == nil {
                let work = directory.appendingPathComponent(".atp-\(UUID().uuidString.prefix(8))", isDirectory: true)
                try fm.createDirectory(at: work, withIntermediateDirectories: true)
                tempDir = work
            }
        } catch {
            finish(message: "无法写入下载位置，请换一个文件夹。", ok: false)
            return
        }

        guard let work = tempDir else { return }
        isWorking = true
        state = .active
        progress = nil
        outputTail = ""

        let args: [String]
        if kind == .hls {
            let media = work.appendingPathComponent("\(safeFilename(title)).mkv")
            mediaFile = media
            args = [
                "-nostdin", "-v", "error", "-xerror", "-progress", "pipe:1", "-nostats", "-n",
                "-rw_timeout", "15000000", "-protocol_whitelist", "http,https,tcp,tls,crypto",
                "-f", "hls", "-i", address, "-map", "0:v:0?", "-map", "0:a:0?",
                "-c", "copy", media.path,
            ]
            statusText = "正在下载 HLS 视频…"
        } else {
            args = [
                "--no-conf=true", "--dir=\(work.path)", "--seed-time=0", "--summary-interval=1",
                "--show-console-readout=true", "--enable-color=false", "--timeout=15",
                "--connect-timeout=10", "--max-tries=3", "--follow-torrent=false",
                "--follow-metalink=false", "--auto-file-renaming=false",
                "--", address,
            ]
            statusText = "正在通过 aria2 下载…"
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        outputPipe = pipe
        process = proc

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                self?.consumeOutput(chunk)
            }
        }

        proc.terminationHandler = { [weak self] p in
            pipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                self?.handleTermination(status: p.terminationStatus, reason: p.terminationReason)
            }
        }

        onUpdate?()
        do {
            try proc.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            finish(message: "下载程序未能启动，请检查安装。", ok: false)
        }
    }

    func cancel() {
        guard isWorking else { return }
        cancelled = true
        if let proc = process, proc.isRunning {
            proc.terminate()
            kill(proc.processIdentifier, SIGKILL)
        }
    }

    private func consumeOutput(_ chunk: String) {
        guard isWorking else { return }
        outputTail = String((outputTail + chunk).suffix(2500))
        if kind == .hls {
            if let regex = try? NSRegularExpression(pattern: "out_time=(\\d\\d:\\d\\d:\\d\\d)") {
                let matches = regex.matches(in: outputTail, range: NSRange(outputTail.startIndex..., in: outputTail))
                if let last = matches.last, let r = Range(last.range(at: 1), in: outputTail) {
                    statusText = "已写入视频 \(outputTail[r])"
                    onUpdate?()
                }
            }
        } else {
            if let regex = try? NSRegularExpression(pattern: "\\((\\d+)%\\)") {
                let matches = regex.matches(in: outputTail, range: NSRange(outputTail.startIndex..., in: outputTail))
                if let last = matches.last, let r = Range(last.range(at: 1), in: outputTail),
                   let pct = Double(outputTail[r]) {
                    progress = max(0, min(100, pct))
                    statusText = "aria2 下载中 · \(Int(pct))%"
                    onUpdate?()
                }
            }
        }
    }

    private func handleTermination(status: Int32, reason: Process.TerminationReason) {
        process = nil
        outputPipe = nil
        if cancelled {
            finish(message: "已取消", ok: false)
            return
        }
        if status != 0 || reason != .exit {
            finish(message: "下载失败，链接可能失效、无法访问或格式不受支持。", ok: false)
            return
        }
        guard let work = tempDir else {
            finish(message: "下载临时目录异常。", ok: false)
            return
        }
        let fm = FileManager.default
        do {
            if kind == .hls {
                guard let media = mediaFile,
                      let attrs = try? fm.attributesOfItem(atPath: media.path),
                      let size = attrs[.size] as? NSNumber, size.int64Value > 0 else {
                    finish(message: "HLS 未生成视频文件。", ok: false)
                    return
                }
                resultURL = try publishFile(media)
            } else if kind == .file {
                let items = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
                let files = items.filter { !$0.lastPathComponent.hasSuffix(".aria2") && ((try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false) }
                guard files.count == 1 else {
                    finish(message: "下载未生成完整文件。", ok: false)
                    return
                }
                let media = files[0]
                let handle = try FileHandle(forReadingFrom: media)
                let headData = handle.readData(ofLength: 1024)
                try? handle.close()
                let prefix = (String(data: headData, encoding: .utf8) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if prefix.hasPrefix("#extm3u") {
                    try? fm.removeItem(at: media)
                    kind = .hls
                    begin()
                    return
                }
                let size = (try? media.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if size == 0 || prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html") || prefix.hasPrefix("<head") {
                    finish(message: "链接没有返回可下载的文件。", ok: false)
                    return
                }
                resultURL = try publishFile(media)
            } else {
                let items = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
                let files = items.filter { $0.pathExtension != "aria2" }
                guard !files.isEmpty else {
                    finish(message: "磁力链接未生成文件。", ok: false)
                    return
                }
                let destDir = directory.appendingPathComponent("\(safeFilename(title))-\(UUID().uuidString.prefix(6))", isDirectory: true)
                try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
                for file in files {
                    try fm.moveItem(at: file, to: destDir.appendingPathComponent(file.lastPathComponent))
                }
                resultURL = destDir
            }
            finish(message: "已完成", ok: true)
        } catch {
            finish(message: "无法保存下载文件，请检查磁盘空间和目录权限。", ok: false)
        }
    }

    private func publishFile(_ source: URL) throws -> URL {
        let fm = FileManager.default
        let ext = source.pathExtension
        let stem = source.deletingPathExtension().lastPathComponent
        var number = 1
        while true {
            let name: String
            if number == 1 {
                name = source.lastPathComponent
            } else {
                name = ext.isEmpty ? "\(stem) (\(number))" : "\(stem) (\(number)).\(ext)"
            }
            let dest = directory.appendingPathComponent(name)
            if !fm.fileExists(atPath: dest.path) {
                try fm.moveItem(at: source, to: dest)
                return dest
            }
            number += 1
        }
    }

    private func finish(message: String, ok: Bool) {
        isWorking = false
        if let work = tempDir {
            try? FileManager.default.removeItem(at: work)
            tempDir = nil
        }
        state = ok ? .done : .failed
        progress = ok ? 100 : 0
        statusText = message
        onUpdate?()
    }
}

/// 单个任务行视图。
private final class DownloadTaskRowView: NSView {
    let taskID: UUID
    private let titleLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let barBg = NSView()
    private let barFill = NSView()
    private var barWidthConstraint: NSLayoutConstraint!
    private let divider = NSView()
    var onSelect: ((UUID) -> Void)?

    var isSelected: Bool = false {
        didSet { updateHighlight() }
    }

    init(job: DownloadTaskItem) {
        self.taskID = job.id
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = NSFont.systemFont(ofSize: 13.0, weight: .semibold)
        titleLabel.textColor = ATPTheme.text
        titleLabel.lineBreakMode = .byTruncatingTail

        statusLabel.font = NSFont.systemFont(ofSize: 12.0, weight: .regular)
        statusLabel.textColor = ATPTheme.textMuted
        statusLabel.alignment = .right
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)

        let topRow = NSStackView(views: [titleLabel, statusLabel])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 12
        topRow.translatesAutoresizingMaskIntoConstraints = false

        barBg.wantsLayer = true
        barBg.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        barBg.layer?.cornerRadius = 1.5
        barBg.translatesAutoresizingMaskIntoConstraints = false

        barFill.wantsLayer = true
        barFill.layer?.backgroundColor = ATPTheme.accent.cgColor
        barFill.layer?.cornerRadius = 1.5
        barFill.translatesAutoresizingMaskIntoConstraints = false
        barBg.addSubview(barFill)

        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.07).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false

        addSubview(topRow)
        addSubview(barBg)
        addSubview(divider)

        barWidthConstraint = barFill.widthAnchor.constraint(equalTo: barBg.widthAnchor, multiplier: 0.25)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 52),
            topRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            topRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            topRow.topAnchor.constraint(equalTo: topAnchor, constant: 10),

            barBg.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            barBg.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            barBg.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 8),
            barBg.heightAnchor.constraint(equalToConstant: 3),

            barFill.leadingAnchor.constraint(equalTo: barBg.leadingAnchor),
            barFill.topAnchor.constraint(equalTo: barBg.topAnchor),
            barFill.bottomAnchor.constraint(equalTo: barBg.bottomAnchor),
            barWidthConstraint,

            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
        ])

        refresh(from: job)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?(taskID)
    }

    func refresh(from job: DownloadTaskItem) {
        titleLabel.stringValue = job.title
        statusLabel.stringValue = job.statusText
        toolTip = "\(job.title)\n\(job.statusText)"

        let fraction: CGFloat
        switch job.state {
        case .active:
            barFill.layer?.backgroundColor = ATPTheme.accent.cgColor
            fraction = job.progress.map { CGFloat(max(0.03, min(1.0, $0 / 100.0))) } ?? 0.35
        case .done:
            barFill.layer?.backgroundColor = ATPTheme.ok.cgColor
            fraction = 1.0
        case .failed:
            barFill.layer?.backgroundColor = ATPTheme.danger.cgColor
            fraction = 0.0
        }
        barWidthConstraint.isActive = false
        barWidthConstraint = barFill.widthAnchor.constraint(equalTo: barBg.widthAnchor, multiplier: max(0.001, fraction))
        barWidthConstraint.isActive = true
    }

    private func updateHighlight() {
        layer?.backgroundColor = isSelected
            ? ATPTheme.accent.withAlphaComponent(0.16).cgColor
            : ATPTheme.bgSurface.cgColor
    }
}

/// 原生深色下载管理面板（替代 Qt DownloadsDialog）。
final class DownloadsWindowController: NSWindowController, NSWindowDelegate {
    private let backend: BackendProcess
    private var directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/ATP", isDirectory: true)
    private var pendingTitle: String = ""
    private var jobs: [DownloadTaskItem] = []
    private var rowViews: [UUID: DownloadTaskRowView] = [:]
    private var selectedJobID: UUID?
    private var resolver: OnlineResolver?

    private let urlField = NSTextField()
    private let locationField = NSTextField()
    private let startButton = LiquidGlassButton(title: "开始下载", variant: .primary, radius: 13.0, fontSize: 13.0, weight: .bold)
    private let chooseButton = LiquidGlassButton(title: "选择位置…", variant: .glass, radius: 13.0, fontSize: 13.0)
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let emptyLabel = NSTextField(labelWithString: "还没有下载任务。粘贴链接或从片库点击「下载」即可开始。")
    private let listStack = NSStackView()
    private let cancelButton = LiquidGlassButton(title: "取消任务", variant: .glass, radius: 12.0)
    private let openFileButton = LiquidGlassButton(title: "打开文件", variant: .glass, radius: 12.0)
    private let openFolderButton = LiquidGlassButton(title: "打开文件夹", variant: .glass, radius: 12.0)
    private let clearDoneButton = LiquidGlassButton(title: "移除已完成", variant: .glass, radius: 12.0)
    private let closeButton = LiquidGlassButton(title: "关闭", variant: .glass, radius: 12.0)

    init(backend: BackendProcess) {
        self.backend = backend
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 430),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "下载"
        win.minSize = NSSize(width: 620, height: 390)
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = ATPTheme.bg
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present(address: String = "", title: String = "", relativeTo parent: NSWindow?) {
        if !address.isEmpty {
            urlField.stringValue = address
            pendingTitle = title
            setResolving(false)
            messageLabel.stringValue = title.isEmpty ? "已填入下载链接，点击「开始下载」即可。" : "已获取《\(title)》的链接，点击「开始下载」即可。"
        }
        if let parent, !(window?.isVisible ?? false) {
            let pf = parent.frame
            let wf = window?.frame ?? NSRect(x: 0, y: 0, width: 720, height: 430)
            let x = pf.midX - wf.width / 2
            let y = pf.midY - wf.height / 2
            window?.setFrameOrigin(NSPoint(x: x, y: y))
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func resolveOnlineDownload(episode: OnlineEpisodePayload, relativeTo parent: NSWindow?) {
        present(relativeTo: parent)
        setResolving(true)
        if resolver == nil {
            let r = OnlineResolver(backend: backend)
            r.onReady = { [weak self] media, address in
                self?.present(address: address, title: media.label, relativeTo: parent)
            }
            r.onFailed = { [weak self] msg, _ in
                self?.setResolving(false)
                self?.messageLabel.stringValue = msg
            }
            resolver = r
        }
        resolver?.open(episode)
    }

    func shutdown() {
        resolver?.close()
        resolver = nil
        jobs.forEach { $0.cancel() }
    }

    func windowWillClose(_ notification: Notification) {
        if resolver?.activeEpisode != nil {
            resolver?.reset()
            setResolving(false)
            messageLabel.stringValue = ""
        }
    }

    private func setResolving(_ resolving: Bool) {
        urlField.isEnabled = !resolving
        startButton.isEnabled = !resolving
        if resolving {
            messageLabel.stringValue = "正在解析剧集下载链接…"
        }
    }

    private func buildUI() {
        guard let root = window?.contentView else { return }
        root.wantsLayer = true
        root.layer?.backgroundColor = ATPTheme.bg.cgColor

        let urlBox = wrapInputField(urlField, placeholder: "粘贴文件直链、HLS 链接或磁力链接", readOnly: false)
        urlField.target = self
        urlField.action = #selector(submitFromEnter)

        let locBox = wrapInputField(locationField, placeholder: "", readOnly: true)
        locationField.stringValue = directory.path
        locationField.textColor = ATPTheme.textMuted

        startButton.fixedHeight = 36
        startButton.widthAnchor.constraint(equalToConstant: 112).isActive = true
        startButton.setContentHuggingPriority(.required, for: .horizontal)
        startButton.onClick = { [weak self] in self?.submit() }

        chooseButton.fixedHeight = 36
        chooseButton.widthAnchor.constraint(equalToConstant: 112).isActive = true
        chooseButton.setContentHuggingPriority(.required, for: .horizontal)
        chooseButton.onClick = { [weak self] in self?.chooseDirectory() }

        let l1 = makeFormLabel("链接")
        let l2 = makeFormLabel("保存到")

        let row1 = NSStackView(views: [l1, urlBox, startButton])
        row1.orientation = .horizontal
        row1.alignment = .centerY
        row1.distribution = .fill
        row1.spacing = 10

        let row2 = NSStackView(views: [l2, locBox, chooseButton])
        row2.orientation = .horizontal
        row2.alignment = .centerY
        row2.distribution = .fill
        row2.spacing = 10

        messageLabel.font = NSFont.systemFont(ofSize: 12.5)
        messageLabel.textColor = NSColor(srgbRed: 216.0 / 255.0, green: 194.0 / 255.0, blue: 166.0 / 255.0, alpha: 1.0)
        messageLabel.maximumNumberOfLines = 2
        messageLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 20).isActive = true

        let sectionLabel = NSTextField(labelWithString: "下载任务")
        sectionLabel.font = NSFont.systemFont(ofSize: 14.5, weight: .bold)
        sectionLabel.textColor = ATPTheme.text

        let tasksBox = NSView()
        tasksBox.wantsLayer = true
        tasksBox.layer?.backgroundColor = ATPTheme.bgSurface.cgColor
        tasksBox.layer?.cornerRadius = 12
        tasksBox.layer?.cornerCurve = .continuous
        tasksBox.layer?.borderWidth = 1
        tasksBox.layer?.borderColor = NSColor.white.withAlphaComponent(0.11).cgColor
        tasksBox.layer?.masksToBounds = true
        tasksBox.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 0
        listStack.translatesAutoresizingMaskIntoConstraints = false

        let clipDoc = FlippedClipContainer()
        clipDoc.translatesAutoresizingMaskIntoConstraints = false
        clipDoc.addSubview(listStack)
        scroll.documentView = clipDoc

        emptyLabel.font = NSFont.systemFont(ofSize: 13.0)
        emptyLabel.textColor = ATPTheme.textMuted
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        tasksBox.addSubview(scroll)
        tasksBox.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: tasksBox.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: tasksBox.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: tasksBox.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: tasksBox.bottomAnchor),

            clipDoc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            listStack.leadingAnchor.constraint(equalTo: clipDoc.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: clipDoc.trailingAnchor),
            listStack.topAnchor.constraint(equalTo: clipDoc.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: clipDoc.bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: tasksBox.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tasksBox.centerYAnchor),
        ])

        cancelButton.onClick = { [weak self] in self?.cancelSelected() }
        openFileButton.onClick = { [weak self] in self?.openSelectedFile() }
        openFolderButton.onClick = { [weak self] in self?.openDownloadFolder() }
        clearDoneButton.onClick = { [weak self] in self?.clearFinished() }
        closeButton.onClick = { [weak self] in self?.window?.close() }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let actionsRow = NSStackView(views: [cancelButton, openFileButton, openFolderButton, clearDoneButton, spacer, closeButton])
        actionsRow.orientation = .horizontal
        actionsRow.alignment = .centerY
        actionsRow.spacing = 8

        let main = NSStackView(views: [row1, row2, messageLabel, sectionLabel, tasksBox, actionsRow])
        main.orientation = .vertical
        main.alignment = .leading
        main.spacing = 10
        main.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(main)

        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            main.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            main.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            main.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            row1.widthAnchor.constraint(equalTo: main.widthAnchor),
            row2.widthAnchor.constraint(equalTo: main.widthAnchor),
            messageLabel.widthAnchor.constraint(equalTo: main.widthAnchor),
            tasksBox.widthAnchor.constraint(equalTo: main.widthAnchor),
            actionsRow.widthAnchor.constraint(equalTo: main.widthAnchor),
        ])

        updateActions()
    }

    private func makeFormLabel(_ text: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = NSFont.systemFont(ofSize: 13.0, weight: .medium)
        lbl.textColor = ATPTheme.text
        lbl.alignment = .right
        lbl.widthAnchor.constraint(equalToConstant: 48).isActive = true
        return lbl
    }

    private func wrapInputField(_ field: NSTextField, placeholder: String, readOnly: Bool) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = (readOnly
            ? ATPTheme.bgSurface
            : NSColor(srgbRed: 24.0 / 255.0, green: 26.0 / 255.0, blue: 32.0 / 255.0, alpha: 0.92)).cgColor
        box.layer?.cornerRadius = 11
        box.layer?.cornerCurve = .continuous
        box.layer?.borderWidth = 1
        box.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        box.translatesAutoresizingMaskIntoConstraints = false
        box.setContentHuggingPriority(.init(1), for: .horizontal)
        box.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        field.placeholderString = placeholder
        field.isEditable = !readOnly
        field.isSelectable = true
        field.isBezeled = false
        field.drawsBackground = false
        field.textColor = ATPTheme.text
        field.font = NSFont.systemFont(ofSize: 13.0)
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingMiddle
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setContentHuggingPriority(.init(1), for: .horizontal)
        field.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        box.addSubview(field)
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: 36),
            field.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 11),
            field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -11),
            field.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        return box
    }

    @objc private func submitFromEnter() {
        submit()
    }

    private func submit() {
        let addr = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard detectLinkKind(addr) != .invalid else {
            messageLabel.stringValue = "请输入有效的文件直链（http/https）、HLS（.m3u8）或磁力链接。"
            return
        }
        let title = pendingTitle.isEmpty ? (URL(string: addr)?.lastPathComponent.nonEmpty ?? "视频") : pendingTitle
        pendingTitle = ""
        urlField.stringValue = ""
        messageLabel.stringValue = ""

        let job = DownloadTaskItem(address: addr, title: title, directory: directory)
        let row = DownloadTaskRowView(job: job)
        row.onSelect = { [weak self] id in self?.selectJob(id) }
        job.onUpdate = { [weak self, weak row, weak job] in
            guard let self, let row, let job else { return }
            row.refresh(from: job)
            self.updateActions()
        }

        jobs.insert(job, at: 0)
        rowViews[job.id] = row
        listStack.insertArrangedSubview(row, at: 0)
        row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        emptyLabel.isHidden = true
        selectJob(job.id)
        job.begin()
        updateActions()
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择下载保存位置"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = directory
        if panel.runModal() == .OK, let url = panel.url {
            directory = url
            locationField.stringValue = url.path
        }
    }

    private func selectJob(_ id: UUID?) {
        selectedJobID = id
        for (jid, view) in rowViews {
            view.isSelected = (jid == id)
        }
        updateActions()
    }

    private func selectedJob() -> DownloadTaskItem? {
        guard let id = selectedJobID else { return nil }
        return jobs.first(where: { $0.id == id })
    }

    private func cancelSelected() {
        selectedJob()?.cancel()
    }

    private func openSelectedFile() {
        if let url = selectedJob()?.resultURL {
            NSWorkspace.shared.open(url)
        }
    }

    private func openDownloadFolder() {
        let target = selectedJob()?.resultURL?.deletingLastPathComponent() ?? directory
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        NSWorkspace.shared.open(target)
    }

    private func clearFinished() {
        let toRemove = jobs.filter { !$0.isWorking }
        for job in toRemove {
            if let row = rowViews.removeValue(forKey: job.id) {
                listStack.removeArrangedSubview(row)
                row.removeFromSuperview()
            }
        }
        jobs.removeAll { !$0.isWorking }
        if let sel = selectedJobID, !jobs.contains(where: { $0.id == sel }) {
            selectJob(jobs.first?.id)
        }
        emptyLabel.isHidden = !jobs.isEmpty
        updateActions()
    }

    private func updateActions() {
        let sel = selectedJob()
        cancelButton.isEnabled = sel?.isWorking ?? false
        openFileButton.isEnabled = sel?.resultURL != nil
        clearDoneButton.isEnabled = jobs.contains { !$0.isWorking }
    }
}

private final class FlippedClipContainer: NSView {
    override var isFlipped: Bool { true }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
