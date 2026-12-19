import Darwin
import SwiftUI

enum ProcessSignalProtection {
    /// 屏蔽 `SIGPIPE`：底层 `libsmb2`（AMSMB2）与 `libmpv`/`FFmpeg` 使用原生 BSD Socket（未设 `SO_NOSIGPIPE`），
    /// 当时光机 NAS 断开空闲连接或 Apple TV 休眠唤醒后向失效套接字写入时，若未忽略 `SIGPIPE`，
    /// Darwin 会以默认动作静默终止进程（直接退回桌面且无 `.ips` 崩溃日志）。
    static func ignoreSIGPIPE() {
        _ = Darwin.signal(SIGPIPE, SIG_IGN)
    }

    static var isSIGPIPEIgnored: Bool {
        var action = sigaction()
        guard sigaction(SIGPIPE, nil, &action) == 0 else { return false }
        let current = unsafeBitCast(action.__sigaction_u.__sa_handler, to: Int.self)
        let ignored = unsafeBitCast(SIG_IGN, to: Int.self)
        return current == ignored
    }
}

@main
struct ATPTVApp: App {
    init() {
        ProcessSignalProtection.ignoreSIGPIPE()
    }

    var body: some Scene {
        WindowGroup {
            ATPTVHome()
                .preferredColorScheme(.dark)
                .tint(TVTheme.accent)
        }
    }
}

enum TVTheme {
    /// 纯正中性影院黑底（彻底消除旧版在电视背光下发蓝发灰的问题）
    static let background = Color(red: 0.032, green: 0.034, blue: 0.039)
    static let surface = Color.white.opacity(0.085)
    static let surfaceElevated = Color.white.opacity(0.145)
    static let panel = Color(red: 0.075, green: 0.078, blue: 0.086)
    /// 影院暖金：严格克制用于评分、观看进度条与未看折角（<10% 面积）
    static let accent = Color(red: 0.961, green: 0.722, blue: 0.341)
    static let accentInk = Color(red: 0.06, green: 0.06, blue: 0.07)
    static let accentSoft = Color.white.opacity(0.15)
    /// Apple TV / Infuse 原生聚焦态：纯净亮白浮起 + 深邃投影
    static let focusSurface = Color.white
    static let focusInk = Color(red: 0.06, green: 0.06, blue: 0.07)
    static let primaryText = Color(white: 0.965)
    static let secondaryText = Color(white: 0.67)
    static let mutedText = Color(white: 0.45)
    static let outline = Color.white.opacity(0.09)
    static let outlineStrong = Color.white.opacity(0.17)
    static let unwatchedAmber = Color(red: 0.96, green: 0.60, blue: 0.14)
    static let pageInset: CGFloat = 60
    static let controlHeight: CGFloat = 68
    static let pageTitle = Font.system(size: 44, weight: .bold)
    static let sectionTitle = Font.system(size: 32, weight: .bold)
}

/// 独立防抖氛围底光控制器：仅由最底层 `AmbientCanvasBackground` 订阅，
/// 避免遥控器每次移动焦点都触发整页 `LocalHomeScreen` / `LocalCategoryScreen` 视图树重建。
@MainActor
final class AmbientBackdropController: ObservableObject {
    @Published private(set) var artworkURL: URL?
    private var debounceTask: Task<Void, Never>?

    func seedIfNeeded(_ url: URL?) {
        guard artworkURL == nil, let url else { return }
        artworkURL = url
    }

    func schedule(_ url: URL?) {
        guard let url, url != artworkURL else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            self?.artworkURL = url
        }
    }
}

/// 绑定独立 `AmbientBackdropController` 的影院底板（仅重绘底层 64px 预模糊光晕，不连累前景海报墙）。
struct AmbientCanvasBackground: View {
    @ObservedObject var controller: AmbientBackdropController

    var body: some View {
        TVCanvasBackground(ambientArtworkURL: controller.artworkURL)
    }
}

/// 纯正影院暗室底板：深黑中性底色 + 离线一次性生成的 64px 预模糊柔和氛围光晕（彻底消除 4K 实时 GPU `.blur()` 卡顿）。
struct TVCanvasBackground: View {
    var ambientArtworkURL: URL? = nil
    @State private var glowImage: UIImage?
    @State private var glowKey: String = ""

    var body: some View {
        let activeImage: UIImage? = {
            if let ambientArtworkURL {
                let key = ambientArtworkURL.absoluteString
                if glowKey == key, let glowImage { return glowImage }
                if let cached = TVArtworkCache.shared.cachedAmbientGlow(for: ambientArtworkURL) {
                    return cached
                }
            }
            return glowImage
        }()

        // 用 Color.clear.overlay 严控布局尺寸等于父容器，防止 2:3 竖版海报/头像在 .aspectRatio(.fill) 下把外层 ZStack 撑高到 2880pt 导致前景内容被顶出屏幕外黑屏
        Color.clear
            .overlay {
                ZStack {
                    TVTheme.background

                    if let activeImage {
                        Image(uiImage: activeImage)
                            .renderingMode(.original)
                            .resizable()
                            .interpolation(.medium)
                            .aspectRatio(contentMode: .fill)
                            .opacity(0.28)
                            .scaleEffect(1.06)
                    }

                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.035), location: 0.0),
                            .init(color: TVTheme.background.opacity(0.55), location: 0.45),
                            .init(color: TVTheme.background, location: 0.92)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .clipped()
            .ignoresSafeArea()
            .allowsHitTesting(false)
        .task(id: ambientArtworkURL) {
            guard let url = ambientArtworkURL else { return }
            let key = url.absoluteString
            if let cached = TVArtworkCache.shared.cachedAmbientGlow(for: url) {
                glowKey = key
                glowImage = cached
                return
            }
            if let generated = await TVArtworkCache.shared.loadAmbientGlow(for: url) {
                guard !Task.isCancelled else { return }
                glowKey = key
                withAnimation(.easeInOut(duration: 0.35)) {
                    glowImage = generated
                }
            }
        }
    }
}

/// 零 GeometryReader 的轻量进度条（纯 GPU scaleEffect 变换，滑屏与聚焦零二次布局开销）。
struct TVProgressBar: View {
    let progress: Double
    var height: CGFloat = 4
    var capsule: Bool = true

    var body: some View {
        let clamped = min(max(progress, 0.03), 1.0)
        ZStack(alignment: .leading) {
            if capsule {
                Capsule().fill(Color.white.opacity(0.22))
                Capsule()
                    .fill(TVTheme.accent)
                    .scaleEffect(x: clamped, y: 1, anchor: .leading)
            } else {
                Rectangle().fill(Color.white.opacity(0.22))
                Rectangle()
                    .fill(TVTheme.accent)
                    .scaleEffect(x: clamped, y: 1, anchor: .leading)
            }
        }
        .frame(height: height)
    }
}

/// Apple TV / Infuse 风格深色熏黑玻璃胶囊控件：常规态零实时模糊开销；落焦时亮白浮起配硬件加速投影。
struct TVPillStyle: ButtonStyle {
    var selected = false
    var primary = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        TVPillFace(selected: selected, primary: primary, compact: compact, label: configuration.label)
    }
}

private struct TVPillFace<Content: View>: View {
    let selected: Bool
    let primary: Bool
    let compact: Bool
    let label: Content
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fg: Color = focused
            ? TVTheme.focusInk
            : (primary ? TVTheme.primaryText : (selected ? TVTheme.primaryText : TVTheme.primaryText.opacity(0.86)))

        label
            .font(.system(size: compact ? 27 : 30, weight: focused || primary || selected ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(fg)
            .padding(.horizontal, compact ? 26 : 34)
            .frame(minHeight: compact ? 58 : 68)
            .background {
                if focused {
                    Capsule(style: .continuous)
                        .fill(TVTheme.focusSurface)
                        .shadow(color: Color.black.opacity(0.60), radius: 18, y: 10)
                } else if primary {
                    Capsule(style: .continuous)
                        .fill(Color(white: 0.22, opacity: 0.86))
                } else if selected {
                    Capsule(style: .continuous)
                        .fill(Color(white: 0.20, opacity: 0.82))
                } else {
                    Capsule(style: .continuous)
                        .fill(Color(white: 0.13, opacity: 0.76))
                }
            }
            .overlay {
                if !focused {
                    Capsule(style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(selected || primary ? 0.28 : 0.16), Color.white.opacity(0.05)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.8
                        )
                }
            }
            .scaleEffect(focused && !reduceMotion ? 1.05 : 1.0)
            .zIndex(focused ? 1 : 0)
            .animation(.spring(response: 0.16, dampingFraction: 0.86), value: focused)
            .opacity(enabled ? 1 : 0.34)
    }
}

/// 顶层模式分段按钮（「本地 | 线上」轻量玻璃切换，落焦纯净亮白）。
struct TVModeSegmentStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        TVModeSegmentFace(selected: selected, label: configuration.label)
    }
}

private struct TVModeSegmentFace<Content: View>: View {
    let selected: Bool
    let label: Content
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fg: Color = focused
            ? TVTheme.focusInk
            : (selected ? TVTheme.primaryText : TVTheme.primaryText.opacity(0.58))

        label
            .font(.system(size: 27, weight: focused || selected ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(fg)
            .padding(.horizontal, 24)
            .frame(minHeight: 54)
            .background {
                if focused {
                    Capsule(style: .continuous)
                        .fill(TVTheme.focusSurface)
                        .shadow(color: Color.black.opacity(0.52), radius: 14, y: 7)
                } else if selected {
                    Capsule(style: .continuous).fill(Color.white.opacity(0.16))
                } else {
                    Color.clear
                }
            }
            .scaleEffect(focused && !reduceMotion ? 1.045 : 1.0)
            .zIndex(focused ? 1 : 0)
            .animation(.spring(response: 0.16, dampingFraction: 0.86), value: focused)
    }
}

/// 顶部频道导航标签：Apple TV 原生无框通透排版，当前项柔和玻璃底托，落焦纯净亮白浮起。
struct TVNavTabStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        TVNavTabFace(selected: selected, label: configuration.label)
    }
}

private struct TVNavTabFace<Content: View>: View {
    let selected: Bool
    let label: Content
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fg: Color = focused
            ? TVTheme.focusInk
            : (selected ? TVTheme.primaryText : TVTheme.primaryText.opacity(0.60))

        label
            .font(.system(size: 29, weight: focused || selected ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(fg)
            .padding(.horizontal, 26)
            .frame(minHeight: 58)
            .background {
                if focused {
                    Capsule(style: .continuous)
                        .fill(TVTheme.focusSurface)
                        .shadow(color: Color.black.opacity(0.54), radius: 16, y: 8)
                } else if selected {
                    Capsule(style: .continuous).fill(Color.white.opacity(0.14))
                } else {
                    Color.clear
                }
            }
            .scaleEffect(focused && !reduceMotion ? 1.05 : 1.0)
            .zIndex(focused ? 1 : 0)
            .animation(.spring(response: 0.16, dampingFraction: 0.86), value: focused)
    }
}

/// 卡片型控件：用于线路按钮、设置卡片行与匹配列表行（连续曲率圆角 + 深色熏黑玻璃）。
struct TVControlStyle: ButtonStyle {
    var selected = false
    var primary = false
    var cornerRadius: CGFloat = 16

    func makeBody(configuration: Configuration) -> some View {
        TVControlFace(selected: selected, primary: primary, cornerRadius: cornerRadius, label: configuration.label)
    }
}

private struct TVControlFace<Content: View>: View {
    let selected: Bool
    let primary: Bool
    let cornerRadius: CGFloat
    let label: Content
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fg: Color = focused
            ? TVTheme.focusInk
            : (selected ? TVTheme.primaryText : TVTheme.primaryText.opacity(0.88))

        label
            .font(.system(size: 27, weight: focused || selected || primary ? .semibold : .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, 22)
            .frame(minHeight: TVTheme.controlHeight)
            .background {
                if focused {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(TVTheme.focusSurface)
                        .shadow(color: Color.black.opacity(0.58), radius: 18, y: 10)
                } else if selected || primary {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color(white: 0.19, opacity: 0.82))
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color(white: 0.12, opacity: 0.76))
                }
            }
            .overlay {
                if !focused {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(selected ? 0.26 : 0.11), lineWidth: 0.8)
                }
            }
            .scaleEffect(focused && !reduceMotion ? 1.03 : 1.0)
            .zIndex(focused ? 1 : 0)
            .animation(.spring(response: 0.16, dampingFraction: 0.86), value: focused)
            .opacity(enabled ? 1 : 0.34)
    }
}

private struct ATPTVHome: View {
    private enum OnlineTab: Hashable {
        case channel(Channel)
        case search
        case history
    }

    private enum TopBarFocus: Hashable {
        case mode(AppMediaMode)
        case localTab(LocalTab)
        case onlineTab(OnlineTab)
        case nas
    }

    @AppStorage("atp.tv.mediaMode") private var storedModeRaw = AppMediaMode.online.rawValue
    @AppStorage("atp.tv.playbackHistory") private var historyData = Data()

    @StateObject private var localCoordinator = LocalLibraryCoordinator.shared
    @State private var navPath = NavigationPath()
    @State private var onlineTab = OnlineTab.channel(.movies)
    @State private var localTab = LocalTab.home
    @State private var showNASManager = false
    @State private var rematchItem: LocalMediaItem?
    @FocusState private var focusedTopBar: TopBarFocus?

    private var activeMode: AppMediaMode {
        AppMediaMode(rawValue: storedModeRaw) ?? .online
    }

    private var history: [PlaybackHistoryEntry] {
        let decoded = (try? JSONDecoder().decode([PlaybackHistoryEntry].self, from: historyData)) ?? []
        return PlaybackHistoryEntry.merged(decoded)
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            VStack(spacing: 0) {
                topNavigationBar
                    .layoutPriority(1)
                    .zIndex(2)
                contentArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
            .toolbar(.hidden, for: .navigationBar)
            .ignoresSafeArea(edges: .bottom)
            .background(TVTheme.background.ignoresSafeArea())
            .overlay(alignment: .top) {
                if let notice = localCoordinator.completionNotice {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color(red: 0.22, green: 0.78, blue: 0.35))
                        Text(notice)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(TVTheme.primaryText)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 16)
                    .background(Color(white: 0.12, opacity: 0.94), in: Capsule(style: .continuous))
                    .overlay {
                        Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                    }
                    .shadow(color: .black.opacity(0.65), radius: 20, y: 10)
                    .padding(.top, 92)
                    .allowsHitTesting(false)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .navigationDestination(for: CatalogTitle.self) { title in
                DetailScreen(title: title, recordPlayback: recordPlayback)
            }
            .navigationDestination(for: PlaybackHistoryEntry.self) { entry in
                DetailScreen(title: entry.title, historyEpisode: entry.episode, recordPlayback: recordPlayback)
            }
            .navigationDestination(for: LocalMediaRoute.self) { route in
                if let item = localCoordinator.item(withID: route.id) {
                    LocalDetailScreen(item: item, coordinator: localCoordinator)
                }
            }
            .navigationDestination(for: LocalMediaItem.self) { item in
                LocalDetailScreen(item: item, coordinator: localCoordinator)
            }
        }
        .onChange(of: focusedTopBar) { _, target in
            guard let target else { return }
            var tx = Transaction()
            tx.disablesAnimations = true
            switch target {
            case .localTab(let tab):
                if localTab != tab {
                    withTransaction(tx) { localTab = tab }
                }
            case .onlineTab(let tab):
                if onlineTab != tab {
                    withTransaction(tx) { onlineTab = tab }
                }
            case .mode, .nas:
                // 「本地 | 线上」模式分段与「Lexar」设置需点击确认切换，避免往右划到频道胶囊时误切模式
                break
            }
        }
        .fullScreenCover(isPresented: $showNASManager) {
            LocalNASManagerSheet(coordinator: localCoordinator)
        }
        .fullScreenCover(item: $rematchItem) { item in
            LocalRematchSheet(
                titleHint: item.title,
                files: item.allEpisodes.map(\.file),
                coordinator: localCoordinator
            )
        }
    }

    /// 方案 A：顶层左侧常驻「本地 | 线上」双模式分段开关，右侧无杂框大号频道标签，彻底隔离且通透易读。
    private var topNavigationBar: some View {
        HStack(spacing: 18) {
            HStack(spacing: 4) {
                ForEach(AppMediaMode.allCases, id: \.self) { mode in
                    Button {
                        storedModeRaw = mode.rawValue
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: mode == .local ? "externaldrive.fill" : "globe")
                                .font(.system(size: 23, weight: .bold))
                            Text(mode.title)
                        }
                    }
                    .buttonStyle(TVModeSegmentStyle(selected: activeMode == mode))
                    .focused($focusedTopBar, equals: .mode(mode))
                    .accessibilityIdentifier("mode-\(mode.rawValue)")
                }
            }
            .padding(5)
            .background(Color(white: 0.12, opacity: 0.82), in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
            }

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(width: 1, height: 24)

            if activeMode == .local {
                HStack(spacing: 8) {
                    ForEach(LocalTab.allCases) { tab in
                        Button {
                            localTab = tab
                        } label: {
                            if tab == .search {
                                Label(tab.title, systemImage: "magnifyingglass")
                            } else {
                                Text(tab.title)
                            }
                        }
                        .buttonStyle(TVNavTabStyle(selected: localTab == tab))
                        .focused($focusedTopBar, equals: .localTab(tab))
                        .accessibilityIdentifier("local-tab-\(tab.rawValue)")
                    }
                }
            } else {
                HStack(spacing: 6) {
                    ForEach(Channel.allCases) { channel in
                        Button(channel.title) {
                            onlineTab = .channel(channel)
                        }
                        .buttonStyle(TVNavTabStyle(selected: onlineTab == .channel(channel)))
                        .focused($focusedTopBar, equals: .onlineTab(.channel(channel)))
                    }
                    Button {
                        onlineTab = .search
                    } label: {
                        Label("搜索", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(TVNavTabStyle(selected: onlineTab == .search))
                    .focused($focusedTopBar, equals: .onlineTab(.search))

                    Button {
                        onlineTab = .history
                    } label: {
                        Label("记录", systemImage: "clock.arrow.circlepath")
                    }
                    .buttonStyle(TVNavTabStyle(selected: onlineTab == .history))
                    .focused($focusedTopBar, equals: .onlineTab(.history))
                }
            }

            Spacer(minLength: 12)

            if activeMode == .local {
                Button {
                    showNASManager = true
                } label: {
                    HStack(spacing: 10) {
                        if localCoordinator.isScanning {
                            ProgressView()
                                .scaleEffect(0.75)
                                .tint(TVTheme.accent)
                            Text("刮削 \(Int((localCoordinator.scanProgress * 100).rounded()))%")
                                .monospacedDigit()
                        } else {
                            let needsNet = localCoordinator.connectivityReport?.isTMDBAvailable == false
                                || (localCoordinator.isConfigured && localCoordinator.upgradeableItemCount > 0)
                            Circle()
                                .fill(localCoordinator.isConfigured
                                      ? (needsNet ? TVTheme.unwatchedAmber : Color(red: 0.22, green: 0.82, blue: 0.40))
                                      : TVTheme.accent)
                                .frame(width: 9, height: 9)
                            Text(localCoordinator.nasConfig?.shortBadgeName ?? "连接时光机")
                        }
                    }
                }
                .buttonStyle(TVPillStyle(compact: true))
                .focused($focusedTopBar, equals: .nas)
                .accessibilityIdentifier("nas-manager-button")
            } else if localCoordinator.isScanning {
                Button {
                    storedModeRaw = AppMediaMode.local.rawValue
                } label: {
                    HStack(spacing: 10) {
                        ProgressView()
                            .scaleEffect(0.75)
                            .tint(TVTheme.accent)
                        Text("本地刮削 \(Int((localCoordinator.scanProgress * 100).rounded()))%")
                            .monospacedDigit()
                    }
                }
                .buttonStyle(TVPillStyle(compact: true))
                .focused($focusedTopBar, equals: .nas)
            }
        }
        .padding(.horizontal, TVTheme.pageInset)
        .frame(height: 84)
        .focusEffectDisabled()
        .focusSection()
    }

    @ViewBuilder
    private var contentArea: some View {
        if activeMode == .local {
            switch localTab {
            case .home:
                LocalHomeScreen(
                    coordinator: localCoordinator,
                    openNASManager: { showNASManager = true },
                    onSelectItem: { id in navPath.append(LocalMediaRoute(id: id)) },
                    onRematch: { rematchItem = $0 }
                )
            case .movies:
                LocalCategoryScreen(
                    section: .movies,
                    coordinator: localCoordinator,
                    openNASManager: { showNASManager = true },
                    onSelectItem: { id in navPath.append(LocalMediaRoute(id: id)) },
                    onRematch: { rematchItem = $0 }
                )
            case .series:
                LocalCategoryScreen(
                    section: .series,
                    coordinator: localCoordinator,
                    openNASManager: { showNASManager = true },
                    onSelectItem: { id in navPath.append(LocalMediaRoute(id: id)) },
                    onRematch: { rematchItem = $0 }
                )
            case .anime:
                LocalCategoryScreen(
                    section: .anime,
                    coordinator: localCoordinator,
                    openNASManager: { showNASManager = true },
                    onSelectItem: { id in navPath.append(LocalMediaRoute(id: id)) },
                    onRematch: { rematchItem = $0 }
                )
            case .search:
                LocalSearchScreen(
                    coordinator: localCoordinator,
                    onSelectItem: { id in navPath.append(LocalMediaRoute(id: id)) },
                    onRematch: { rematchItem = $0 }
                )
            }
        } else {
            switch onlineTab {
            case .channel(let channel):
                BrowseScreen(channel: channel)
                    .id(channel)
            case .search:
                SearchScreen(recentHistory: history)
            case .history:
                PlaybackHistoryScreen(entries: history, clearHistory: clearHistory)
            }
        }
    }

    private func recordPlayback(_ title: CatalogTitle, _ episode: Episode) {
        let entry = PlaybackHistoryEntry(title: title, episode: episode, playedAt: .now)
        let updated = PlaybackHistoryEntry.recording(entry, in: history)
        if let data = try? JSONEncoder().encode(updated) {
            historyData = data
        }
    }

    private func clearHistory() {
        historyData = Data()
        OnlineWatchStore.shared.clearAll()
    }
}

private struct PlaybackHistoryScreen: View {
    let entries: [PlaybackHistoryEntry]
    let clearHistory: () -> Void
    @ObservedObject private var watchStore = OnlineWatchStore.shared
    @FocusState private var highlightedEntry: String?
    @State private var lastEntry: String?
    @State private var confirmClear = false

    private var inProgressEntries: [(entry: PlaybackHistoryEntry, state: LocalWatchState)] {
        entries.compactMap { entry in
            guard let st = watchStore.state(titleID: entry.title.id, episode: entry.episode), st.isInProgress else { return nil }
            return (entry, st)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .center, spacing: 18) {
                Text("播放记录")
                    .font(.system(size: 36, weight: .bold))
                    .foregroundStyle(TVTheme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                if !entries.isEmpty {
                    Text("最近 \(entries.count) 部")
                        .font(.system(size: 21, weight: .medium).monospacedDigit())
                        .foregroundStyle(TVTheme.secondaryText)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(TVTheme.surface, in: Capsule())
                }
                Spacer()
                if !entries.isEmpty {
                    Button {
                        confirmClear = true
                    } label: {
                        Label("清空记录", systemImage: "trash")
                    }
                    .buttonStyle(TVPillStyle(compact: true))
                    .focusEffectDisabled()
                }
            }
            .padding(.horizontal, 14)
            .zIndex(1)

            if entries.isEmpty {
                ScreenMessage(symbol: "clock.arrow.circlepath", message: "开始播放后，看过的剧集会以海报卡片出现在这里")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 34) {
                        if !inProgressEntries.isEmpty {
                            VStack(alignment: .leading, spacing: 16) {
                                Text("正在观看")
                                    .font(TVTheme.sectionTitle)
                                    .foregroundStyle(TVTheme.primaryText)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(alignment: .top, spacing: 26) {
                                        ForEach(inProgressEntries, id: \.entry.id) { item in
                                            NavigationLink(value: item.entry) {
                                                OnlineContinueCard(entry: item.entry, state: item.state)
                                            }
                                            .buttonStyle(UnstyledButtonStyle())
                                            .focusEffectDisabled()
                                        }
                                    }
                                    .padding(.vertical, 14)
                                    .padding(.horizontal, 10)
                                }
                                .focusSection()
                            }
                        }

                        VStack(alignment: .leading, spacing: 16) {
                            if !inProgressEntries.isEmpty {
                                Text("全部历史")
                                    .font(TVTheme.sectionTitle)
                                    .foregroundStyle(TVTheme.primaryText)
                            }
                            let columns = Array(repeating: GridItem(.flexible(minimum: 200), spacing: 30, alignment: .top), count: 5)
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 34) {
                                ForEach(entries) { entry in
                                    NavigationLink(value: entry) {
                                        HistoryPosterCard(
                                            entry: entry,
                                            watchState: watchStore.state(titleID: entry.title.id, episode: entry.episode)
                                        )
                                    }
                                    .buttonStyle(UnstyledButtonStyle())
                                    .focusEffectDisabled()
                                    .focused($highlightedEntry, equals: entry.id)
                                }
                            }
                            .padding(.vertical, 16)
                            .padding(.horizontal, 14)
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .padding(.horizontal, TVTheme.pageInset)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: highlightedEntry) { _, entry in
            if let entry { lastEntry = entry }
        }
        .alert("清空全部播放记录？", isPresented: $confirmClear) {
            Button("清空", role: .destructive, action: clearHistory)
            Button("取消", role: .cancel) {}
        } message: {
            Text("清空后无法恢复，但不会影响在线片源。")
        }
    }
}

private struct OnlineContinueCard: View {
    let entry: PlaybackHistoryEntry
    let state: LocalWatchState
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LandscapeArtworkView(url: entry.title.poster, fallbackSymbol: "play.rectangle")
                .frame(width: 440)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, Color.black.opacity(0.78)], startPoint: .center, endPoint: .bottom)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .overlay(alignment: .bottomLeading) {
                    if let rem = state.remainingMinutes {
                        Text("剩余 \(rem) 分钟")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TVTheme.primaryText)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.68), in: Capsule())
                            .padding(.leading, 14)
                            .padding(.bottom, 16)
                    }
                }
                .overlay(alignment: .bottom) {
                    TVProgressBar(progress: state.progressFraction, height: 5, capsule: false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .background {
                    if focused {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.black)
                            .shadow(color: Color.black.opacity(0.84), radius: 22, y: 12)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(focused ? Color.white.opacity(0.92) : Color.white.opacity(0.10), lineWidth: focused ? 2.5 : 0.8)
                }

            TVMarqueeText(
                text: entry.title.name,
                fontSize: 24,
                weight: .semibold,
                color: focused ? .white : UIColor(white: 0.90, alpha: 1),
                isActive: focused
            )
            .frame(height: 30)
            TVMarqueeText(
                text: "\(entry.episode.name) · 继续 \(state.formattedResumeTime)",
                fontSize: 19,
                weight: .regular,
                color: UIColor(white: 0.67, alpha: 1),
                isActive: focused
            )
            .frame(height: 24)
        }
        .frame(width: 440, alignment: .leading)
        .scaleEffect(focused && !reduceMotion ? 1.05 : 1.0)
        .zIndex(focused ? 1 : 0)
        .animation(.spring(response: 0.16, dampingFraction: 0.86), value: focused)
    }
}

private struct HistoryPosterCard: View {
    private static let playedAtFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    let entry: PlaybackHistoryEntry
    var watchState: LocalWatchState? = nil
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PosterImage(url: entry.title.poster)
                .overlay(alignment: .bottomLeading) {
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.84)],
                        startPoint: .center,
                        endPoint: .bottom
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .font(.caption2)
                            .foregroundStyle(TVTheme.accent)
                        Text(entry.episode.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TVTheme.primaryText)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .padding(.leading, 12)
                    .padding(.bottom, 16)
                }
                .overlay(alignment: .bottom) {
                    if let progress = watchState?.progressFraction, progress > 0.01 {
                        TVProgressBar(progress: progress, height: 5, capsule: false)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .background {
                    if focused {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.black)
                            .shadow(color: Color.black.opacity(0.84), radius: 22, y: 12)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(focused ? Color.white.opacity(0.92) : Color.white.opacity(0.10), lineWidth: focused ? 2.5 : 0.8)
                }

            VStack(alignment: .leading, spacing: 4) {
                TVMarqueeText(
                    text: entry.title.name,
                    fontSize: 25,
                    weight: .semibold,
                    color: focused ? .white : UIColor(white: 0.92, alpha: 1),
                    isActive: focused
                )
                .frame(height: 32)
                Text(Self.playedAtFormatter.string(from: entry.playedAt))
                    .font(.system(size: 19, weight: .regular).monospacedDigit())
                    .foregroundStyle(TVTheme.secondaryText)
            }
        }
        .scaleEffect(focused && !reduceMotion ? 1.055 : 1.0)
        .zIndex(focused ? 1 : 0)
        .animation(.spring(response: 0.16, dampingFraction: 0.86), value: focused)
    }
}
