import SwiftUI

/// 纯本地搜索页：仅检索雷克沙时光机片库（支持片名、原名、拼音首字母与演员名），原生 60fps 7 列海报网格。
struct LocalSearchScreen: View {
    @ObservedObject var coordinator: LocalLibraryCoordinator
    let onSelectItem: (String) -> Void
    let onRematch: (LocalMediaItem) -> Void

    @State private var query = ""
    @FocusState private var fieldFocused: Bool

    private var results: [TVPosterCellModel] {
        let items = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? coordinator.recentlyAdded
            : coordinator.searchLocal(query: query)
        return items.map { item in
            TVPosterCellModel(
                item: item,
                isUnwatched: coordinator.isItemUnwatched(item),
                progressFraction: coordinator.itemProgressFraction(item)
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 18) {
                HStack(spacing: 14) {
                    Image(systemName: "magnifyingglass")
                        .font(.title3)
                        .foregroundStyle(TVTheme.accent)
                    TextField("搜索本地片库（支持中英文片名、首字母、演员）", text: $query)
                        .focused($fieldFocused)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(TVTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(fieldFocused ? TVTheme.accent : TVTheme.outline, lineWidth: fieldFocused ? 2.5 : 1)
                }

                if !query.isEmpty {
                    Button("清空") { query = "" }
                        .buttonStyle(TVPillStyle(compact: true))
                        .focusEffectDisabled()
                }
            }
            .padding(.horizontal, TVTheme.pageInset)
            .focusSection()
            .zIndex(1)

            if results.isEmpty {
                ScreenMessage(symbol: "magnifyingglass", message: "本地时光机片库中没有找到与「\(query)」匹配的影片")
                    .padding(.horizontal, TVTheme.pageInset)
            } else {
                TVNativePosterGridView(
                    items: results,
                    resetScrollToken: query,
                    onSelectItem: onSelectItem,
                    onRematchItem: { id in
                        if let item = coordinator.item(withID: id) {
                            onRematch(item)
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// 雷克沙时光机连接、目录选择与片库管理页（含「未匹配 / 刮削校对」入口）。
struct LocalNASManagerSheet: View {
    @ObservedObject var coordinator: LocalLibraryCoordinator
    @Environment(\.dismiss) private var dismiss

    @State private var discoveredHosts: [DiscoveredNASHost] = []
    @State private var isDiscovering = false
    @State private var hostInput: String
    @State private var displayNameInput: String
    @State private var usernameInput: String
    @State private var passwordInput: String
    @State private var availableShares: [String] = []
    @State private var selectedShare: String
    @State private var browsingPath: String
    @State private var directoryNodes: [SMBDirectoryNode] = []
    @State private var statusMessage: String?
    @State private var isBusy = false
    @State private var showDisconnectConfirm = false
    @State private var rematchTargetFile: LocalFileEntry?
    @State private var playUnmatchedFile: LocalFileEntry?

    // 刮削网络配置（局域网代理 + 自定义 TMDB/Bangumi 反代地址）
    @State private var proxyMode: ScraperProxyMode
    @State private var proxyHostInput: String
    @State private var proxyPortInput: String
    @State private var tmdbAPIBaseInput: String
    @State private var tmdbImageBaseInput: String
    @State private var bangumiAPIBaseInput: String
    @State private var networkSavedMessage: String?

    init(coordinator: LocalLibraryCoordinator) {
        self.coordinator = coordinator
        let cfg = coordinator.nasConfig
        _hostInput = State(initialValue: cfg?.host ?? "")
        _displayNameInput = State(initialValue: cfg?.displayName ?? "Lexar")
        _usernameInput = State(initialValue: cfg?.username ?? "")
        _passwordInput = State(initialValue: coordinator.loadPassword() ?? "")
        _selectedShare = State(initialValue: cfg?.shareName ?? "")
        _browsingPath = State(initialValue: cfg?.rootPath ?? "Video")

        let net = coordinator.scraperNetwork
        _proxyMode = State(initialValue: net.proxyMode)
        _proxyHostInput = State(initialValue: net.proxyHost)
        _proxyPortInput = State(initialValue: String(net.proxyPort))
        _tmdbAPIBaseInput = State(initialValue: net.tmdbAPIBaseURL)
        _tmdbImageBaseInput = State(initialValue: net.tmdbImageBaseURL)
        _bangumiAPIBaseInput = State(initialValue: net.bangumiAPIBaseURL)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                headerBar

                if coordinator.isConfigured {
                    connectedDashboard
                }

                scraperNetworkSection

                HStack(alignment: .top, spacing: 36) {
                    leftConnectionColumn
                        .frame(maxWidth: 740, alignment: .topLeading)
                    rightShareAndActionColumn
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }

                if !coordinator.unmatchedFiles.isEmpty {
                    unmatchedSection
                }
            }
            .padding(.horizontal, TVTheme.pageInset)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(TVCanvasBackground())
        .onExitCommand { dismiss() }
        .task {
            if discoveredHosts.isEmpty {
                await runDiscovery()
            }
            if coordinator.connectivityReport == nil {
                _ = await coordinator.checkScraperConnectivity()
            }
        }
        .fullScreenCover(item: $rematchTargetFile) { file in
            LocalRematchSheet(
                titleHint: MediaNameParser.parse(entry: file).displayFallbackTitle,
                files: [file],
                coordinator: coordinator
            )
        }
        .fullScreenCover(item: $playUnmatchedFile) { file in
            let cue = MediaNameParser.parse(entry: file)
            let ep = LocalEpisodeItem(
                id: file.fileKey,
                file: file,
                seasonNumber: 1,
                episodeNumber: 1,
                partLabel: nil,
                title: cue.displayFallbackTitle,
                overview: "",
                airDate: nil,
                runtimeMinutes: nil,
                stillURL: nil,
                localStillFileName: nil,
                specs: cue.specs
            )
            let stub = LocalMediaItem(
                id: "unmatched:\(file.fileKey)",
                kind: .movie,
                section: cue.sectionHint,
                title: cue.displayFallbackTitle,
                originalTitle: file.fileName,
                overview: "",
                year: nil,
                releaseDate: nil,
                rating: nil,
                contentRating: nil,
                runtimeMinutes: nil,
                genres: [],
                posterURL: nil,
                backdropURL: nil,
                cast: [],
                seasons: [LocalSeasonGroup(seasonNumber: 1, title: "未匹配文件", episodes: [ep])],
                addedAt: file.modifiedAt,
                tmdbID: nil,
                bangumiID: nil,
                isMatched: false
            )
            LocalPlaybackScreen(item: stub, currentEpisode: ep, coordinator: coordinator)
        }
        .alert("断开雷克沙时光机连接？", isPresented: $showDisconnectConfirm) {
            Button("断开并清空索引", role: .destructive) {
                coordinator.disconnectNAS()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("不会删除时光机上的任何文件，但会清除本机保存的 SMB 账密和本地片库索引。")
        }
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text("雷克沙时光机与本地片库")
                    .font(TVTheme.pageTitle)
                    .foregroundStyle(TVTheme.primaryText)
                Text("SMB 3.1.1 直连 · 刮削通道：\(coordinator.scraperNetwork.summaryBadge) · 刮削源：\(coordinator.hasTMDBKey ? "内置免费 TMDB + Bangumi + TVMaze" : "Bangumi / TVMaze")")
                    .font(.callout)
                    .foregroundStyle(TVTheme.secondaryText)
            }
            Spacer()
        }
    }

    private var scraperNetworkSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("刮削网络诊断与代理 / 反代设置")
                        .font(TVTheme.sectionTitle)
                        .foregroundStyle(TVTheme.primaryText)
                    Text("国内宽带直连 TMDB / Bangumi 容易受限；填好局域网代理（如电脑开启允许局域网连接）或自定义反代地址后，所有中文海报、ClearLogo、分集剧照与演职员均可满血补全并缓存到本机。")
                        .font(.caption)
                        .foregroundStyle(TVTheme.secondaryText)
                }
                Spacer()
                Button {
                    Task { _ = await coordinator.checkScraperConnectivity() }
                } label: {
                    Label(coordinator.isCheckingConnectivity ? "检测中…" : "检测连通性", systemImage: "waveform.path.ecg")
                }
                .buttonStyle(TVPillStyle(compact: true))
                .disabled(coordinator.isCheckingConnectivity)
                .focusEffectDisabled()
            }

            if let report = coordinator.connectivityReport {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: report.isTMDBAvailable ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(report.isTMDBAvailable ? Color(red: 0.22, green: 0.84, blue: 0.42) : TVTheme.unwatchedAmber)
                        Text(report.summaryHeadline)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(TVTheme.primaryText)
                    }

                    HStack(spacing: 14) {
                        ForEach(report.allStatuses) { st in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(st.ok ? Color(red: 0.22, green: 0.84, blue: 0.42) : Color(red: 0.96, green: 0.36, blue: 0.34))
                                    .frame(width: 9, height: 9)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(st.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(TVTheme.primaryText)
                                    Text(st.detail)
                                        .font(.caption2)
                                        .foregroundStyle(TVTheme.secondaryText)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }

            HStack(alignment: .top, spacing: 32) {
                // 左：局域网代理配置（tvOS 17+ 原生 ProxyConfiguration）
                VStack(alignment: .leading, spacing: 14) {
                    Text("方式一：局域网代理（推荐，填电脑或旁路由代理）")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(TVTheme.primaryText)

                    HStack(spacing: 10) {
                        ForEach(ScraperProxyMode.allCases, id: \.self) { mode in
                            Button(mode.title) {
                                proxyMode = mode
                            }
                            .buttonStyle(TVPillStyle(selected: proxyMode == mode, compact: true))
                        }
                    }
                    .focusEffectDisabled()

                    if proxyMode != .none {
                        HStack(spacing: 14) {
                            labeledField("代理 IP（例如电脑局域网 IP）") {
                                TextField("192.168.3.45", text: $proxyHostInput)
                            }
                            labeledField("端口") {
                                TextField("2023 或 7890", text: $proxyPortInput)
                            }
                            .frame(width: 220)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // 右：自定义反代域名（零代理方案）
                VStack(alignment: .leading, spacing: 14) {
                    Text("方式二：自定义反代地址（留空使用官方默认域名）")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(TVTheme.primaryText)

                    labeledField("TMDB API 反代（如 https://tmdb.example.com/3）") {
                        TextField("留空默认 api.themoviedb.org", text: $tmdbAPIBaseInput)
                    }
                    HStack(spacing: 14) {
                        labeledField("TMDB 图片反代") {
                            TextField("留空默认 image.tmdb.org", text: $tmdbImageBaseInput)
                        }
                        labeledField("Bangumi 反代") {
                            TextField("留空默认 api.bgm.tv", text: $bangumiAPIBaseInput)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 16) {
                Button {
                    saveAndTestNetwork()
                } label: {
                    Label("保存网络设置并检测", systemImage: "checkmark.shield.fill")
                }
                .buttonStyle(TVPillStyle(primary: true, compact: true))
                .disabled(coordinator.isCheckingConnectivity)

                if coordinator.isConfigured {
                    Button {
                        saveNetworkConfigOnly()
                        coordinator.startScan(forceFullRescrape: false)
                        dismiss()
                    } label: {
                        Label("补全中文海报与剧照", systemImage: "sparkles")
                    }
                    .buttonStyle(TVPillStyle(compact: true))
                    .disabled(coordinator.isScanning)
                }

                if let networkSavedMessage {
                    Text(networkSavedMessage)
                        .font(.callout)
                        .foregroundStyle(TVTheme.secondaryText)
                        .lineLimit(1)
                }
                Spacer()
            }
            .focusEffectDisabled()
        }
        .padding(28)
        .background(TVTheme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8)
        }
        .focusSection()
    }

    private func buildNetworkConfigFromInputs() -> ScraperNetworkConfig {
        let port = Int(proxyPortInput.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 7890
        return ScraperNetworkConfig(
            proxyMode: proxyMode,
            proxyHost: proxyHostInput.trimmingCharacters(in: .whitespacesAndNewlines),
            proxyPort: min(max(port, 1), 65535),
            tmdbAPIBaseURL: tmdbAPIBaseInput.trimmingCharacters(in: .whitespacesAndNewlines),
            tmdbImageBaseURL: tmdbImageBaseInput.trimmingCharacters(in: .whitespacesAndNewlines),
            bangumiAPIBaseURL: bangumiAPIBaseInput.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func saveNetworkConfigOnly() {
        let cfg = buildNetworkConfigFromInputs()
        coordinator.updateScraperNetwork(cfg)
    }

    private func saveAndTestNetwork() {
        saveNetworkConfigOnly()
        networkSavedMessage = "已保存，正在检测连通性…"
        Task {
            let report = await coordinator.checkScraperConnectivity()
            networkSavedMessage = report.isTMDBAvailable
                ? "连通成功！点右侧「补全中文海报与剧照」即可升级全部片库"
                : report.summaryHeadline
        }
    }

    private var connectedDashboard: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let cfg = coordinator.nasConfig {
                HStack(spacing: 14) {
                    Circle().fill(Color(red: 0.22, green: 0.78, blue: 0.35)).frame(width: 11, height: 11)
                    Text("已连接：\(cfg.displayName)（\(cfg.host) / \(cfg.shareName) / \(cfg.rootPath)）")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(TVTheme.primaryText)
                    Spacer()
                    Text("\(coordinator.items.count) 部作品")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(TVTheme.accent)
                }
            }

            if coordinator.isScanning {
                ProgressView(value: coordinator.scanProgress)
                    .tint(TVTheme.accent)
                Text(coordinator.scanStatusText)
                    .font(.callout)
                    .foregroundStyle(TVTheme.secondaryText)
            } else if let err = coordinator.scanError {
                Text(err)
                    .font(.callout)
                    .foregroundStyle(Color(red: 1.0, green: 0.45, blue: 0.42))
            }

            HStack(spacing: 16) {
                Button("立即扫描更新") {
                    coordinator.startScan(forceFullRescrape: false)
                }
                .buttonStyle(TVPillStyle(primary: true, compact: true))
                .disabled(coordinator.isScanning)

                Button("全量重新刮削") {
                    coordinator.startScan(forceFullRescrape: true)
                }
                .buttonStyle(TVPillStyle(compact: true))
                .disabled(coordinator.isScanning)

                Spacer()

                Button("断开连接") {
                    showDisconnectConfirm = true
                }
                .buttonStyle(TVPillStyle(compact: true))
            }
            .focusEffectDisabled()
        }
        .padding(28)
        .background(TVTheme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8)
        }
    }

    private var leftConnectionColumn: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Text("1. 选择设备并登录 SMB")
                    .font(TVTheme.sectionTitle)
                    .foregroundStyle(TVTheme.primaryText)
                Spacer()
                Button {
                    Task { await runDiscovery() }
                } label: {
                    Label(isDiscovering ? "扫描中…" : "重新扫描", systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(TVPillStyle(compact: true))
                .disabled(isDiscovering)
                .focusEffectDisabled()
            }

            if !discoveredHosts.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("局域网已发现设备（点选自动填入 IP）")
                        .font(.caption)
                        .foregroundStyle(TVTheme.secondaryText)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(discoveredHosts) { device in
                                Button {
                                    hostInput = device.host
                                    displayNameInput = device.displayName
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(device.displayName)
                                            .font(.callout.weight(.semibold))
                                        Text("\(device.host) · \(device.discoverySource)")
                                            .font(.caption)
                                            .opacity(0.8)
                                    }
                                    .padding(.vertical, 6)
                                }
                                .buttonStyle(TVControlStyle(selected: hostInput == device.host))
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .focusEffectDisabled()
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                labeledField("服务器 IP 地址") {
                    TextField("例如 192.168.3.5", text: $hostInput)
                }
                labeledField("SMB 用户名") {
                    TextField("输入时光机局域网账号", text: $usernameInput)
                }
                labeledField("SMB 密码") {
                    SecureField("输入时光机局域网密码", text: $passwordInput)
                }
            }

            Button {
                Task { await loadShares() }
            } label: {
                Label(isBusy ? "正在读取共享卷…" : "连接并读取共享卷", systemImage: "externaldrive.badge.wifi")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(TVPillStyle(primary: availableShares.isEmpty))
            .disabled(hostInput.isEmpty || isBusy)
            .focusEffectDisabled()
        }
        .padding(32)
        .background(TVTheme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8)
        }
        .focusSection()
    }

    private var rightShareAndActionColumn: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("2. 选定共享卷与片源目录")
                .font(TVTheme.sectionTitle)
                .foregroundStyle(TVTheme.primaryText)

            if let statusMessage {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(TVTheme.accent)
                    Text(statusMessage)
                        .font(.callout)
                        .foregroundStyle(TVTheme.primaryText)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(TVTheme.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            if !availableShares.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("点选共享卷")
                        .font(.caption)
                        .foregroundStyle(TVTheme.secondaryText)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(availableShares, id: \.self) { share in
                                Button(share) {
                                    selectedShare = share
                                    Task { await loadFolders(share: share, path: "") }
                                }
                                .buttonStyle(TVPillStyle(selected: selectedShare == share, compact: true))
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .focusEffectDisabled()
                }
            }

            if !directoryNodes.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("点选片源文件夹（默认已定位 Video）")
                        .font(.caption)
                        .foregroundStyle(TVTheme.secondaryText)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(directoryNodes.filter(\.isDirectory)) { node in
                                Button {
                                    browsingPath = node.rawSharePath
                                } label: {
                                    Label(node.name, systemImage: "folder.fill")
                                }
                                .buttonStyle(TVPillStyle(selected: browsingPath.lowercased() == node.rawSharePath.lowercased(), compact: true))
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .focusEffectDisabled()
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                labeledField("共享卷名称（读取后自动填入，也可手动填如 DISK0）") {
                    TextField("例如 DISK0", text: $selectedShare)
                }
                labeledField("片源子目录（如 Video）") {
                    TextField("例如 Video", text: $browsingPath)
                }
            }

            Button {
                let cfg = NASShareConfig(
                    displayName: displayNameInput.isEmpty ? "Lexar" : displayNameInput,
                    host: hostInput.trimmingCharacters(in: .whitespacesAndNewlines),
                    port: 445,
                    shareName: selectedShare.trimmingCharacters(in: .whitespacesAndNewlines),
                    rootPath: browsingPath.trimmingCharacters(in: .whitespacesAndNewlines),
                    username: usernameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                coordinator.saveNASConfig(cfg, password: passwordInput)
                dismiss()
            } label: {
                Label("保存连接并开始扫描片库", systemImage: "checkmark.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(TVPillStyle(primary: !selectedShare.isEmpty))
            .disabled(hostInput.isEmpty || selectedShare.isEmpty)
            .focusEffectDisabled()
            .padding(.top, 6)
        }
        .padding(32)
        .background(TVTheme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8)
        }
        .focusSection()
    }

    private func labeledField<Field: View>(_ label: String, @ViewBuilder content: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(TVTheme.secondaryText)
            content()
        }
    }

    private var unmatchedSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("待补全元数据（\(coordinator.unmatchedFiles.count) 个文件，已先按本地目录收纳可播）")
                .font(TVTheme.sectionTitle)
                .foregroundStyle(TVTheme.primaryText)

            ForEach(Array(coordinator.unmatchedFiles.prefix(40)), id: \.fileKey) { file in
                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(file.fileName)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(TVTheme.primaryText)
                            .lineLimit(1)
                        Text("\(file.normalizedRelativePath) · \(file.formattedSize)")
                            .font(.caption)
                            .foregroundStyle(TVTheme.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("直接播放") { playUnmatchedFile = file }
                        .buttonStyle(TVPillStyle(compact: true))
                    Button("手动匹配") { rematchTargetFile = file }
                        .buttonStyle(TVPillStyle(primary: true, compact: true))
                    Button("忽略") { coordinator.ignoreUnmatchedFile(file) }
                        .buttonStyle(TVPillStyle(compact: true))
                }
                .padding(18)
                .background(TVTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .focusEffectDisabled()
            }
        }
        .padding(28)
        .background(TVTheme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8)
        }
    }

    private func runDiscovery() async {
        isDiscovering = true
        discoveredHosts = await NASDiscovery.discoverHosts()
        isDiscovering = false
        if hostInput.isEmpty, let first = discoveredHosts.first {
            hostInput = first.host
            displayNameInput = first.displayName
        }
    }

    private func loadShares() async {
        isBusy = true
        statusMessage = "正在连接 \(hostInput)…"
        do {
            let shares = try await SMBClient.shared.listShares(
                host: hostInput,
                username: usernameInput,
                password: passwordInput
            )
            availableShares = shares
            if selectedShare.isEmpty, let first = shares.first {
                selectedShare = first
            }
            statusMessage = shares.isEmpty ? "已连接，但未发现共享卷" : "找到 \(shares.count) 个共享卷，请选择后确认片源目录"
            if !selectedShare.isEmpty {
                await loadFolders(share: selectedShare, path: "")
            }
        } catch {
            statusMessage = error.localizedDescription
        }
        isBusy = false
    }

    private func loadFolders(share: String, path: String) async {
        do {
            let nodes = try await SMBClient.shared.listDirectory(
                host: hostInput,
                shareName: share,
                username: usernameInput,
                password: passwordInput,
                path: path
            )
            directoryNodes = nodes
            if let videoNode = nodes.first(where: { $0.isDirectory && $0.name.lowercased() == "video" }) {
                browsingPath = videoNode.rawSharePath
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}

extension LocalFileEntry: Identifiable {
    var id: String { fileKey }
}

/// 手动重新匹配元数据弹窗（支持 TMDB + Bangumi 实时中英日搜索）。
struct LocalRematchSheet: View {
    let titleHint: String
    let files: [LocalFileEntry]
    @ObservedObject var coordinator: LocalLibraryCoordinator

    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var candidates: [MetadataSearchCandidate] = []
    @State private var isSearching = false

    init(titleHint: String, files: [LocalFileEntry], coordinator: LocalLibraryCoordinator) {
        self.titleHint = titleHint
        self.files = files
        self.coordinator = coordinator
        _query = State(initialValue: titleHint)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("重新匹配元数据")
                .font(TVTheme.pageTitle)
                .foregroundStyle(TVTheme.primaryText)

            HStack(spacing: 16) {
                TextField("输入中文、英文或日文片名", text: $query)
                Button("搜索") {
                    Task { await runSearch() }
                }
                .buttonStyle(TVPillStyle(primary: true, compact: true))
                .focusEffectDisabled()
            }

            if isSearching {
                ProgressView("正在检索 TMDB 与 Bangumi…").tint(TVTheme.accent)
            } else if candidates.isEmpty {
                ScreenMessage(symbol: "magnifyingglass", message: "输入片名并按「搜索」挑选最准确的匹配项")
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(candidates) { cand in
                            Button {
                                coordinator.applyManualMatch(files: files, candidate: cand)
                                dismiss()
                            } label: {
                                HStack(spacing: 20) {
                                    PosterImage(url: cand.posterURL)
                                        .frame(width: 82)
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 10) {
                                            Text(cand.title)
                                                .font(.title3.weight(.bold))
                                            if let year = cand.year, !year.isEmpty {
                                                Text(year).font(.callout).opacity(0.75)
                                            }
                                            Text(cand.kind == .movie ? "电影" : "剧集")
                                                .font(.caption.weight(.bold))
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(TVTheme.accentSoft, in: Capsule())
                                        }
                                        if !cand.originalTitle.isEmpty && cand.originalTitle != cand.title {
                                            Text(cand.originalTitle)
                                                .font(.callout)
                                                .opacity(0.7)
                                        }
                                        if !cand.overview.isEmpty {
                                            Text(cand.overview)
                                                .font(.caption)
                                                .opacity(0.75)
                                                .lineLimit(2)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(TVControlStyle())
                            .focusEffectDisabled()
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
        }
        .padding(56)
        .background(TVCanvasBackground())
        .task {
            await runSearch()
        }
    }

    private func runSearch() async {
        isSearching = true
        candidates = await MetadataScraper.shared.searchCandidates(
            query: query,
            tmdbKeyOverride: coordinator.durable.tmdbKeyOverride,
            networkConfig: coordinator.scraperNetwork
        )
        isSearching = false
    }
}
