import SwiftUI

/// 右上角精致暖琥珀金未看折角（精确贴合连续曲率圆角卡片）。
struct UnwatchedCornerRibbon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// 干净立体暖金渐变未看折角（供 SwiftUI 卡片复用，与 UIKit 原生折角一致：纯净渐变 + 柔和羽化投影，零锯齿斜杠）。
struct UnwatchedCornerBadge: View {
    var size: CGFloat = 42

    var body: some View {
        UnwatchedCornerRibbon()
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 1.00, green: 0.76, blue: 0.24),
                        Color(red: 0.96, green: 0.57, blue: 0.10),
                        Color(red: 0.88, green: 0.46, blue: 0.05)
                    ],
                    startPoint: .topTrailing,
                    endPoint: .bottomLeading
                )
            )
            .shadow(color: Color.black.opacity(0.26), radius: 3.5, x: -1.2, y: 1.4)
            .frame(width: size, height: size)
            .allowsHitTesting(false)
    }
}

/// 16:9 横图视图（用于「正在观看」与单集剧照），支持远程缓存图与本地抽帧缓存无缝切换。
struct LandscapeArtworkView: View {
    let url: URL?
    var localStillFileName: String? = nil
    let fallbackSymbol: String
    var fallbackLabel: String? = nil
    var cornerRadius: CGFloat = 14

    var body: some View {
        Color.clear
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                TVArtworkImage(
                    url: url,
                    localStillFileName: localStillFileName,
                    maxPixelSize: 560
                ) {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color(red: 0.118, green: 0.122, blue: 0.136),
                                Color(red: 0.058, green: 0.060, blue: 0.070)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        VStack(spacing: 8) {
                            Image(systemName: fallbackSymbol)
                                .font(.system(size: 28, weight: .light))
                                .foregroundStyle(Color.white.opacity(0.28))
                            if let fallbackLabel, !fallbackLabel.isEmpty {
                                Text(fallbackLabel)
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.54))
                                    .lineLimit(1)
                                    .padding(.horizontal, 18)
                            }
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// 本地片库首页（原生 UIKit 60fps 复用货架 + 严格边缘裁剪整卡吸附 + 纯正中性影院暗室底板）。
struct LocalHomeScreen: View {
    @ObservedObject var coordinator: LocalLibraryCoordinator
    let openNASManager: () -> Void
    let onSelectItem: (String) -> Void
    let onRematch: (LocalMediaItem) -> Void

    @State private var quickPlayTarget: LocalContinueWatchingCard?

    private var shelves: [TVHomeShelfModel] {
        var result: [TVHomeShelfModel] = []
        let cw = coordinator.continueWatchingCards
        if !cw.isEmpty {
            result.append(.continueWatching(title: "正在观看", cards: cw.map(TVContinueCellModel.init)))
        }
        let recent = Array(coordinator.recentlyAdded.prefix(18))
        if !recent.isEmpty {
            result.append(.posters(
                id: "recent",
                title: "最近添加",
                count: recent.count,
                items: recent.map { TVPosterCellModel(item: $0, isUnwatched: coordinator.isItemUnwatched($0), progressFraction: coordinator.itemProgressFraction($0)) }
            ))
        }
        let series = Array(coordinator.items(in: .series).prefix(18))
        if !series.isEmpty {
            result.append(.posters(
                id: "series",
                title: "剧集",
                count: coordinator.items(in: .series).count,
                items: series.map { TVPosterCellModel(item: $0, isUnwatched: coordinator.isItemUnwatched($0), progressFraction: coordinator.itemProgressFraction($0)) }
            ))
        }
        let movies = Array(coordinator.items(in: .movies).prefix(18))
        if !movies.isEmpty {
            result.append(.posters(
                id: "movies",
                title: "电影",
                count: coordinator.items(in: .movies).count,
                items: movies.map { TVPosterCellModel(item: $0, isUnwatched: coordinator.isItemUnwatched($0), progressFraction: coordinator.itemProgressFraction($0)) }
            ))
        }
        let anime = Array(coordinator.items(in: .anime).prefix(18))
        if !anime.isEmpty {
            result.append(.posters(
                id: "anime",
                title: "动漫",
                count: coordinator.items(in: .anime).count,
                items: anime.map { TVPosterCellModel(item: $0, isUnwatched: coordinator.isItemUnwatched($0), progressFraction: coordinator.itemProgressFraction($0)) }
            ))
        }
        return result
    }

    var body: some View {
        ZStack {
            TVTheme.background.ignoresSafeArea()

            if !coordinator.isConfigured {
                onboardingView
            } else if coordinator.items.isEmpty && coordinator.isScanning {
                scanningEmptyView
            } else if coordinator.items.isEmpty {
                emptyLibraryView
            } else {
                VStack(spacing: 0) {
                    if coordinator.isScanning {
                        inlineScanBanner
                            .padding(.horizontal, TVTheme.pageInset)
                            .padding(.top, 8)
                            .padding(.bottom, 10)
                    } else if shouldShowNetworkHint {
                        networkHintBanner
                            .padding(.horizontal, TVTheme.pageInset)
                            .padding(.top, 8)
                            .padding(.bottom, 10)
                    }

                    TVNativeHomeCollectionView(
                        shelves: shelves,
                        onSelectItem: onSelectItem,
                        onRematchItem: { id in
                            if let item = coordinator.item(withID: id) {
                                onRematch(item)
                            }
                        },
                        onQuickPlayContinue: { cardModel in
                            if let match = coordinator.continueWatchingCards.first(where: { $0.id == cardModel.id }) {
                                quickPlayTarget = match
                            }
                        },
                        onToggleWatchedContinue: { cardModel in
                            if let match = coordinator.continueWatchingCards.first(where: { $0.id == cardModel.id }) {
                                coordinator.toggleWatched(for: match.episode)
                            }
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .horizontal)
                    .clipped()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            coordinator.restoreIfCacheEvicted()
        }
        .fullScreenCover(item: $quickPlayTarget) { target in
            LocalPlaybackScreen(
                item: target.item,
                currentEpisode: target.episode,
                coordinator: coordinator
            )
        }
    }

    private var shouldShowNetworkHint: Bool {
        coordinator.connectivityReport?.isTMDBAvailable == false || coordinator.upgradeableItemCount > 0
    }

    private var networkHintBanner: some View {
        HStack(spacing: 18) {
            Image(systemName: "network.badge.shield.half.filled")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(TVTheme.unwatchedAmber)
            VStack(alignment: .leading, spacing: 3) {
                Text(coordinator.connectivityReport?.isTMDBAvailable == false
                     ? "TMDB / Bangumi 当前直连受限，已用基础源与本地片名整理"
                     : "有 \(coordinator.upgradeableItemCount) 部作品待补全中文海报与剧照")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(TVTheme.primaryText)
                Text(coordinator.connectivityReport?.isTMDBAvailable == false
                     ? "在时光机设置中配置局域网代理或自定义反代地址后，点「立即扫描更新」即可自动补全全部中文海报、标题 Logo 与分集剧照。"
                     : "点「立即补全」重新匹配缺失海报与剧照，或进入时光机设置检查网络连通性。")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(TVTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 16)
            if coordinator.connectivityReport?.isTMDBAvailable != false {
                Button("立即补全") {
                    coordinator.startScan(forceFullRescrape: false)
                }
                .buttonStyle(TVPillStyle(compact: true))
                .focusEffectDisabled()
            }
            Button("配置网络 / 诊断") {
                openNASManager()
            }
            .buttonStyle(TVPillStyle(compact: true))
            .focusEffectDisabled()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(Color(white: 0.11, opacity: 0.90), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8)
        }
    }

    private var onboardingView: some View {
        VStack(spacing: 24) {
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.system(size: 60, weight: .light))
                .foregroundStyle(TVTheme.primaryText.opacity(0.9))
            Text("连接雷克沙时光机")
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(TVTheme.primaryText)
            Text("直连家庭局域网 SMB 共享片源，自动整理高清海报、多季合集、16:9 单集剧照与演职员，4K MKV 原盘与特效字幕开箱即播。")
                .font(.callout)
                .foregroundStyle(TVTheme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 780)
            Button {
                openNASManager()
            } label: {
                Label("扫描并连接时光机", systemImage: "magnifyingglass")
            }
            .buttonStyle(TVPillStyle(primary: true))
            .focusEffectDisabled()
            .padding(.top, 8)
        }
        .padding(56)
        .background(TVTheme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
        }
    }

    private var scanningEmptyView: some View {
        VStack(spacing: 24) {
            ProgressView(value: coordinator.scanProgress)
                .tint(TVTheme.accent)
                .frame(width: 520)
            Text(coordinator.scanStatusText.isEmpty ? "正在扫描并整理时光机片库…" : coordinator.scanStatusText)
                .font(.title3.weight(.semibold))
                .foregroundStyle(TVTheme.primaryText)
            Text("首次全量整理完成后会缓存至本机，之后打开即可秒进海报墙。")
                .font(.callout)
                .foregroundStyle(TVTheme.secondaryText)
        }
        .padding(52)
        .background(TVTheme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
        }
    }

    private var emptyLibraryView: some View {
        VStack(spacing: 22) {
            Image(systemName: "film.stack")
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(TVTheme.primaryText.opacity(0.75))
            Text(coordinator.scanError ?? "当前目录还没有扫描到影片")
                .font(.title3.weight(.semibold))
                .foregroundStyle(TVTheme.primaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 700)
            HStack(spacing: 16) {
                Button("重新扫描") { coordinator.startScan(forceFullRescrape: false) }
                    .buttonStyle(TVPillStyle(primary: true))
                    .focusEffectDisabled()
                Button("时光机设置", action: openNASManager)
                    .buttonStyle(TVPillStyle())
                    .focusEffectDisabled()
            }
        }
    }

    private var inlineScanBanner: some View {
        HStack(spacing: 18) {
            ProgressView().tint(TVTheme.accent)
            Text(coordinator.scanStatusText)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(TVTheme.primaryText)
                .lineLimit(1)
            Spacer()
            Text("\(Int((coordinator.scanProgress * 100).rounded()))%")
                .font(.system(size: 21, weight: .semibold).monospacedDigit())
                .foregroundStyle(TVTheme.accent)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(Color(white: 0.11, opacity: 0.90), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
        }
    }
}

/// 本地 2:3 竖版海报卡片（供同演员作品页等轻量 SwiftUI 弹层复用）。
struct LocalPosterCard: View {
    let item: LocalMediaItem
    let isUnwatched: Bool
    let progressFraction: Double?
    var width: CGFloat? = nil

    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            PosterImage(
                url: item.posterURL,
                fallbackTitle: item.title,
                fallbackYear: item.year
            )
            .overlay(alignment: .topLeading) {
                if let badge = item.posterCornerBadge {
                    Text(badge)
                        .font(.system(size: 17, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.95))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                        }
                        .padding(10)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isUnwatched {
                    UnwatchedCornerBadge(size: 38)
                }
            }
            .overlay(alignment: .bottom) {
                if let progress = progressFraction, progress > 0.01 {
                    TVProgressBar(progress: progress, height: 4, capsule: true)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .background {
                if focused {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.black)
                        .shadow(color: Color.black.opacity(0.60), radius: 11, y: 9)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(focused ? Color.white.opacity(0.94) : Color.white.opacity(0.10), lineWidth: focused ? 2.5 : 0.8)
            }

            VStack(alignment: .leading, spacing: 4) {
                TVMarqueeText(
                    text: item.title,
                    fontSize: 23,
                    weight: .semibold,
                    color: focused ? .white : UIColor(white: 0.92, alpha: 1),
                    isActive: focused
                )
                .frame(height: 30)
                HStack(spacing: 8) {
                    if let year = item.year, !year.isEmpty {
                        Text(year)
                    }
                    if let rating = item.rating {
                        HStack(spacing: 3) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(TVTheme.accent)
                            Text("\(rating, specifier: "%.1f")")
                                .foregroundStyle(TVTheme.primaryText.opacity(0.86))
                        }
                    } else if !item.isMatched {
                        Text("本地片源")
                            .foregroundStyle(TVTheme.mutedText)
                    }
                }
                .font(.system(size: 19, weight: .regular).monospacedDigit())
                .foregroundStyle(TVTheme.secondaryText)
            }
        }
        .frame(width: width)
        .scaleEffect(focused && !reduceMotion ? 1.06 : 1.0)
        .zIndex(focused ? 1 : 0)
        .animation(.spring(response: 0.16, dampingFraction: 0.86), value: focused)
    }
}

/// 本地分类页（电影 / 剧集 / 动漫）：原生 60fps 7 列海报网格 + 同系列自然序号聚合排序 + 整行吸附无截半。
struct LocalCategoryScreen: View {
    let section: LocalLibrarySection
    @ObservedObject var coordinator: LocalLibraryCoordinator
    let openNASManager: () -> Void
    let onSelectItem: (String) -> Void
    let onRematch: (LocalMediaItem) -> Void

    private enum SortMode: String, CaseIterable {
        case title = "片名排序"
        case added = "最近添加"
        case rating = "评分优先"
        case year = "年份最新"
    }

    private struct CacheKey: Equatable {
        let section: LocalLibrarySection
        let revision: Int
        let sortMode: SortMode
        let onlyUnwatched: Bool
    }

    @State private var sortMode: SortMode = .title
    @State private var onlyUnwatched = false
    @State private var cachedModels: [TVPosterCellModel] = []

    private var cacheKey: CacheKey {
        CacheKey(section: section, revision: coordinator.libraryRevision, sortMode: sortMode, onlyUnwatched: onlyUnwatched)
    }

    private func computeCellModels() -> [TVPosterCellModel] {
        var list = coordinator.items(in: section)
        if onlyUnwatched {
            list = list.filter { coordinator.isItemUnwatched($0) }
        }
        let sorted: [LocalMediaItem]
        switch sortMode {
        case .added:
            sorted = list.sorted { lhs, rhs in
                if lhs.isMatched != rhs.isMatched { return lhs.isMatched && !rhs.isMatched }
                return lhs.addedAt > rhs.addedAt
            }
        case .rating:
            sorted = list.sorted { ($0.rating ?? -1) > ($1.rating ?? -1) }
        case .year:
            sorted = list.sorted { ($0.year ?? "") > ($1.year ?? "") }
        case .title:
            // 系列聚拢 + 中文自然序（空之境界 第一章→第七章→终章→未来福音，EVA / 星河战队 / 星球大战 / 攻壳 同系紧排）
            sorted = LocalTitleSorter.sortByTitle(list)
        }
        return sorted.map { item in
            TVPosterCellModel(
                item: item,
                isUnwatched: coordinator.isItemUnwatched(item),
                progressFraction: coordinator.itemProgressFraction(item)
            )
        }
    }

    var body: some View {
        let models = cachedModels.isEmpty && !coordinator.items(in: section).isEmpty && !onlyUnwatched
            ? computeCellModels()
            : cachedModels

        ZStack {
            TVTheme.background.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 4) {
                if !coordinator.isConfigured {
                    ScreenMessage(symbol: "externaldrive", message: "尚未连接雷克沙时光机，先配置连接即可浏览本地\(section.title)") {
                        openNASManager()
                    }
                    .padding(.horizontal, TVTheme.pageInset)
                } else {
                    HStack(spacing: 14) {
                        Text(section.title)
                            .font(.system(size: 38, weight: .bold))
                            .foregroundStyle(TVTheme.primaryText)
                        Text("\(models.count) 部")
                            .font(.system(size: 23, weight: .medium).monospacedDigit())
                            .foregroundStyle(TVTheme.secondaryText)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.08), in: Capsule(style: .continuous))

                        Spacer()

                        if coordinator.connectivityReport?.isTMDBAvailable == false {
                            Button {
                                openNASManager()
                            } label: {
                                Label("补全中文海报", systemImage: "network.badge.shield.half.filled")
                            }
                            .buttonStyle(TVPillStyle(compact: true))
                        }

                        Button {
                            onlyUnwatched.toggle()
                        } label: {
                            Label("仅看未看", systemImage: onlyUnwatched ? "checkmark.circle.fill" : "circle")
                        }
                        .buttonStyle(TVPillStyle(selected: onlyUnwatched, compact: true))

                        Button {
                            let all = SortMode.allCases
                            if let idx = all.firstIndex(of: sortMode) {
                                sortMode = all[(idx + 1) % all.count]
                            }
                        } label: {
                            Label(sortMode.rawValue, systemImage: "arrow.up.arrow.down")
                        }
                        .buttonStyle(TVPillStyle(selected: sortMode != .title, compact: true))
                    }
                    .padding(.horizontal, TVTheme.pageInset)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
                    .focusEffectDisabled()
                    .zIndex(1)

                    if models.isEmpty {
                        ScreenMessage(symbol: "film", message: onlyUnwatched ? "当前分类的片子你都已经看过了" : "暂无本地\(section.title)")
                            .padding(.horizontal, TVTheme.pageInset)
                    } else {
                        TVNativePosterGridView(
                            items: models,
                            resetScrollToken: "\(section.rawValue)|\(sortMode.rawValue)|\(onlyUnwatched)",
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
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear {
            cachedModels = computeCellModels()
        }
        .onChange(of: cacheKey) { _, _ in
            cachedModels = computeCellModels()
        }
    }
}
