import SwiftUI
import UIKit

/// 本地影院级详情页（全面对标 Infuse 精简版）：
/// - 全屏无损 16:9 Fanart 剧照舞台 + 渐进式影院暗室遮罩（上半屏通透展示摄影质感）
/// - 官方透明 ClearLogo 标题（无 Logo 时采用精排 SF Pro Display 标题）+ 随聚焦集联动的副标题
/// - 左操作区采用 Apple TV 原生磨砂玻璃质感：主播放/续播胶囊（内嵌暖金进度条）+ 紧凑「标为已看 / 删除文件」
/// - 右信息区：评分/时长/日期/分级/工作室风格规格微标 + 随聚焦集切换的简介
/// - 多季切换 + 16:9 独立单集剧照条（优先在线剧照，缺失时自动按需从时光机视频抽帧）
/// - 底部可聚焦、可横滑、可点击的纯正圆演职员表（按演员筛选本地片库作品，绝不裁边）
struct LocalDetailScreen: View {
    let initialItem: LocalMediaItem
    @ObservedObject var coordinator: LocalLibraryCoordinator

    @Environment(\.dismiss) private var dismiss
    @State private var selectedSeasonNumber: Int
    @State private var selectedEpisodeID: String
    @State private var playingEpisode: LocalEpisodeItem?
    @State private var showingDeleteScopePicker = false
    @State private var confirmingDeletePlan: LocalDeletePlan?
    @State private var selectedCastMember: LocalCastMember?
    @State private var seasonCastOverrides: [Int: [LocalCastMember]] = [:]
    @State private var deleteError: String?
    @State private var isDeleting = false
    @FocusState private var playButtonFocused: Bool
    @FocusState private var focusedSeasonNumber: Int?

    init(item: LocalMediaItem, coordinator: LocalLibraryCoordinator) {
        self.initialItem = item
        self.coordinator = coordinator
        let preferred = coordinator.preferredEpisode(for: item) ?? item.primaryEpisode
        _selectedSeasonNumber = State(initialValue: preferred?.seasonNumber ?? item.seasons.first?.seasonNumber ?? 1)
        _selectedEpisodeID = State(initialValue: preferred?.id ?? "")
    }

    private var item: LocalMediaItem {
        coordinator.item(withID: initialItem.id) ?? initialItem
    }

    private var activeSeason: LocalSeasonGroup? {
        item.seasons.first(where: { $0.seasonNumber == selectedSeasonNumber }) ?? item.seasons.first
    }

    private var activeEpisode: LocalEpisodeItem? {
        item.allEpisodes.first(where: { $0.id == selectedEpisodeID }) ?? activeSeason?.episodes.first ?? item.primaryEpisode
    }

    private var activeWatchState: LocalWatchState? {
        guard let ep = activeEpisode else { return nil }
        return coordinator.watchState(for: ep)
    }

    private var activeCast: [LocalCastMember] {
        if let season = activeSeason, !season.cast.isEmpty {
            return season.cast
        }
        if let loaded = seasonCastOverrides[selectedSeasonNumber], !loaded.isEmpty {
            return loaded
        }
        return item.cast
    }

    private var hasLandscapeHeroBackdrop: Bool {
        item.backdropURL != nil
            || activeEpisode?.stillURL != nil
            || activeEpisode?.localStillFileName != nil
    }

    var body: some View {
        ZStack(alignment: .top) {
            TVTheme.background.ignoresSafeArea()
            backdropLayer

            ScrollView {
                VStack(alignment: .leading, spacing: 38) {
                    heroHeader
                        .padding(.horizontal, TVNativeMetrics.fullBleedHorizontalInset)
                    if item.showsEpisodeStrip {
                        seasonAndEpisodeSection
                    }
                    if !activeCast.isEmpty {
                        castSection
                    }
                }
                .padding(.top, hasLandscapeHeroBackdrop ? 240 : 140)
                .padding(.bottom, 88)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .ignoresSafeArea(.container, edges: .horizontal)
        }
        .defaultFocus($playButtonFocused, true)
        .onChange(of: focusedSeasonNumber) { _, newSeason in
            guard let newSeason, newSeason != selectedSeasonNumber else { return }
            selectedSeasonNumber = newSeason
            if let first = item.seasons.first(where: { $0.seasonNumber == newSeason })?.episodes.first {
                selectedEpisodeID = first.id
            }
        }
        .task(id: "\(item.id)-s\(selectedSeasonNumber)") {
            if let cfg = coordinator.nasConfig, let pwd = coordinator.loadPassword() {
                SMBClient.shared.prewarmConnection(config: cfg, password: pwd)
            }
            guard item.kind == .series, (activeSeason?.cast.isEmpty ?? true) else { return }
            let targetSeason = selectedSeasonNumber
            let fetched = await coordinator.ensureSeasonCast(for: item, seasonNumber: targetSeason)
            guard !Task.isCancelled, !fetched.isEmpty else { return }
            seasonCastOverrides[targetSeason] = fetched
        }
        .fullScreenCover(item: $playingEpisode) { ep in
            LocalPlaybackScreen(item: item, currentEpisode: ep, coordinator: coordinator)
        }
        .fullScreenCover(item: $selectedCastMember) { member in
            LocalActorWorksSheet(
                member: member,
                works: coordinator.items(featuringActor: member.name),
                currentItemID: item.id,
                coordinator: coordinator
            )
        }
        .confirmationDialog(
            "选择要从时光机删除的范围",
            isPresented: $showingDeleteScopePicker,
            titleVisibility: .visible
        ) {
            if let ep = activeEpisode {
                Button(currentEpisodeDeleteOptionTitle(for: ep), role: .destructive) {
                    scheduleDeleteConfirmation(LocalDeletePlan.singleEpisode(ep, itemTitle: item.title))
                }
            }
            if item.seasons.count > 1, let season = activeSeason, season.episodes.count > 1 {
                let seasonPlan = LocalDeletePlan.season(season, itemTitle: item.title)
                Button("删除\(season.title)全部 \(season.episodes.count) 集（\(seasonPlan.formattedTotalSize)）", role: .destructive) {
                    scheduleDeleteConfirmation(seasonPlan)
                }
            }
            let allPlan = LocalDeletePlan.entireItem(item)
            let unit = item.kind == .series ? "集" : (item.isMultiVersionMovie ? "个版本" : "段")
            Button("删除整部作品全部 \(allPlan.episodes.count) \(unit)（\(allPlan.formattedTotalSize)）", role: .destructive) {
                scheduleDeleteConfirmation(allPlan)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("选定范围后还会再做一次永久删除确认，防止误删。")
        }
        .alert(
            confirmingDeletePlan?.confirmTitle ?? "从时光机永久删除文件？",
            isPresented: Binding(
                get: { confirmingDeletePlan != nil },
                set: { if !$0 { confirmingDeletePlan = nil } }
            ),
            presenting: confirmingDeletePlan
        ) { plan in
            Button("永久删除", role: .destructive) {
                performDelete(plan)
            }
            Button("取消", role: .cancel) {}
        } message: { plan in
            Text(plan.confirmMessage)
        }
        .alert(
            "删除失败",
            isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    // MARK: - Full-Bleed Cinema Backdrop (Infuse Progressive Scrim)

    private var backdropLayer: some View {
        let heroURL = item.backdropURL ?? activeEpisode?.stillURL
        let localStill = item.backdropURL == nil ? activeEpisode?.localStillFileName : nil
        return LocalCinemaBackdropView(
            fanartURL: heroURL,
            localStillFileName: localStill,
            fallbackPosterURL: item.posterURL
        )
        .equatable()
    }

    // MARK: - Hero Header (ClearLogo / Refined Title + Glass Actions + Studio Metadata)

    private var heroHeader: some View {
        let ep = activeEpisode
        let watched = activeWatchState?.isWatched == true
        let sourceLabel = coordinator.nasConfig?.shortBadgeName ?? "Lexar"

        return VStack(alignment: .leading, spacing: 22) {
            // 轻量来源标识
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(red: 0.22, green: 0.84, blue: 0.42))
                    .frame(width: 8, height: 8)
                Text("在 \(sourceLabel) 上")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.78))
            }
            .shadow(color: .black.opacity(0.65), radius: 8, y: 2)

            // 官方透明 ClearLogo 或大号精排主标题 + 分集副标题
            VStack(alignment: .leading, spacing: 12) {
                if let logoURL = item.logoURL {
                    TVArtworkImage(
                        url: logoURL,
                        contentMode: .fit,
                        alignment: .bottomLeading,
                        maxPixelSize: 800
                    ) {
                        fallbackHeroTitle
                    }
                    .frame(width: 480, height: 108, alignment: .bottomLeading)
                    .shadow(color: .black.opacity(0.75), radius: 18, y: 6)
                } else {
                    fallbackHeroTitle
                }

                if item.showsEpisodeStrip, let ep {
                    Text(episodeSubheadline(for: ep))
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.80))
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.65), radius: 10, y: 3)
                }
            }

            // 左右双栏：左毛玻璃操作区（紧凑均衡比例） | 右规格与剧情简介
            HStack(alignment: .top, spacing: 52) {
                VStack(alignment: .leading, spacing: 14) {
                    if let ep {
                        Button {
                            playingEpisode = ep
                        } label: {
                            ProgressFilledPlayLabel(
                                title: playButtonTitle(for: activeWatchState),
                                progress: activeWatchState?.isInProgress == true ? (activeWatchState?.progressFraction ?? 0) : 0
                            )
                        }
                        .buttonStyle(ProgressCapsuleButtonStyle())
                        .focused($playButtonFocused)
                        .focusEffectDisabled()
                    }

                    HStack(spacing: 12) {
                        Button {
                            if let ep { coordinator.toggleWatched(for: ep) }
                        } label: {
                            Label(watched ? "已看" : "标为已看", systemImage: watched ? "checkmark.circle.fill" : "eye")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(TVPillStyle(selected: watched, compact: true))
                        .focusEffectDisabled()

                        Button {
                            if item.allEpisodes.count > 1 {
                                showingDeleteScopePicker = true
                            } else if let ep {
                                confirmingDeletePlan = LocalDeletePlan.singleEpisode(ep, itemTitle: item.title)
                            }
                        } label: {
                            Label(isDeleting ? "删除中…" : "删除文件", systemImage: "trash")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(TVPillStyle(compact: true))
                        .disabled(ep == nil || isDeleting)
                        .focusEffectDisabled()
                    }
                }
                .frame(width: 488, alignment: .leading)
                .focusSection()

                VStack(alignment: .leading, spacing: 14) {
                    metadataRow(episode: ep)

                    let synopsisText = (ep?.overview.isEmpty == false ? ep!.overview : item.overview)
                    if !synopsisText.isEmpty {
                        Text(synopsisText)
                            .font(.system(size: 23, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.86))
                            .lineSpacing(7)
                            .lineLimit(4)
                            .shadow(color: .black.opacity(0.55), radius: 8, y: 2)
                    } else if let ep {
                        Text(ep.file.fileName)
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(TVTheme.secondaryText)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: 960, alignment: .leading)
            }
        }
    }

    private var fallbackHeroTitle: some View {
        Text(item.title)
            .font(.system(size: 52, weight: .bold))
            .tracking(-0.6)
            .foregroundStyle(Color.white)
            .lineLimit(2)
            .shadow(color: .black.opacity(0.72), radius: 18, y: 6)
    }

    private func episodeSubheadline(for ep: LocalEpisodeItem) -> String {
        if item.isMultiVersionMovie, let idx = item.allEpisodes.firstIndex(where: { $0.id == ep.id }) {
            return ep.versionSubheadline(index: idx + 1)
        }
        if let part = ep.partLabel, !part.isEmpty {
            return part
        }
        let seasonText = ep.seasonNumber == 0 ? "特别篇" : "第 \(ep.seasonNumber) 季"
        let epNumText = "第 \(ep.episodeNumber) 集"
        let cleanedTitle = ep.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanedTitle.isEmpty || cleanedTitle == item.title || cleanedTitle == epNumText || cleanedTitle == "第\(ep.episodeNumber)集" {
            return "\(seasonText) · \(epNumText)"
        }
        return "\(seasonText) · \(epNumText) · \(cleanedTitle)"
    }

    private func metadataRow(episode: LocalEpisodeItem?) -> some View {
        HStack(spacing: 12) {
            if let rating = item.rating {
                HStack(spacing: 5) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(TVTheme.accent)
                    Text(rating, format: .number.precision(.fractionLength(1)))
                        .fontWeight(.bold)
                        .foregroundStyle(Color.white)
                        .monospacedDigit()
                }
            }
            if let mins = episode?.runtimeMinutes ?? item.runtimeMinutes, mins > 0 {
                metadataDotIfNeeded(hasLeading: item.rating != nil)
                Text("\(mins) 分钟")
            }
            if let date = episode?.airDate ?? item.releaseDate, !date.isEmpty {
                metadataDotIfNeeded(hasLeading: item.rating != nil || (episode?.runtimeMinutes ?? item.runtimeMinutes ?? 0) > 0)
                Text(date)
                    .monospacedDigit()
            }
            if !item.genres.isEmpty {
                metadataDotIfNeeded(hasLeading: true)
                Text(item.genres.prefix(3).joined(separator: " / "))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(1)
            }
            if let cert = item.contentRating, !cert.isEmpty {
                studioSpecBadge(cert)
            }
            ForEach(episode?.specs.displayBadges ?? [], id: \.self) { badge in
                studioSpecBadge(badge)
            }
        }
        .font(.system(size: 21, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.9))
        .shadow(color: .black.opacity(0.6), radius: 8, y: 2)
    }

    @ViewBuilder
    private func metadataDotIfNeeded(hasLeading: Bool) -> some View {
        if hasLeading {
            Text("·")
                .foregroundStyle(Color.white.opacity(0.4))
        }
    }

    private func studioSpecBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(Color.white.opacity(0.92))
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Color(white: 0.16, opacity: 0.80), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.7)
            }
    }

    private func playButtonTitle(for state: LocalWatchState?) -> String {
        if let state, state.isInProgress {
            return "继续 \(state.formattedResumeTime)"
        }
        return "立即播放"
    }

    // MARK: - Seasons & 16:9 Episode Stills

    private var seasonAndEpisodeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if item.seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(item.seasons) { season in
                            Button {
                                selectedSeasonNumber = season.seasonNumber
                                if let first = season.episodes.first {
                                    selectedEpisodeID = first.id
                                }
                            } label: {
                                Text("\(season.title) (\(season.episodes.count))")
                            }
                            .buttonStyle(TVPillStyle(selected: season.seasonNumber == activeSeason?.seasonNumber, compact: true))
                            .focused($focusedSeasonNumber, equals: season.seasonNumber)
                        }
                    }
                    .padding(.horizontal, TVNativeMetrics.focusPadX)
                    .padding(.vertical, 12)
                }
                .padding(.horizontal, TVNativeMetrics.fullBleedHorizontalInset - TVNativeMetrics.focusPadX)
                .focusEffectDisabled()
                .focusSection()
            } else if let onlySeason = item.seasons.first {
                let headerTitle = item.isMultiVersionMovie ? "多版本片源" : onlySeason.title
                let countText: String = {
                    if item.isMultiVersionMovie {
                        return "共 \(onlySeason.episodes.count) 个版本"
                    }
                    if item.kind == .movie {
                        return "共 \(onlySeason.episodes.count) 段"
                    }
                    return "共 \(onlySeason.episodes.count) 集"
                }()
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(headerTitle)
                        .font(TVTheme.sectionTitle)
                        .foregroundStyle(TVTheme.primaryText)
                    Text(countText)
                        .font(.system(size: 20, weight: .medium).monospacedDigit())
                        .foregroundStyle(TVTheme.secondaryText)
                }
                .padding(.horizontal, TVNativeMetrics.fullBleedHorizontalInset)
            }

            if let season = activeSeason {
                let showSize = item.kind == .movie && season.episodes.count > 1
                let episodeModels = season.episodes.enumerated().map { idx, ep in
                    TVEpisodeCellModel(
                        episode: ep,
                        watchState: coordinator.watchState(for: ep),
                        captionOverride: item.isMultiVersionMovie ? ep.versionDisplayCaption(index: idx + 1) : nil,
                        sizeLabel: showSize && ep.file.size > 0 ? ep.file.formattedSize : nil
                    )
                }
                let episodesByID = Dictionary(uniqueKeysWithValues: season.episodes.map { ($0.id, $0) })
                TVNativeEpisodeStripView(
                    episodes: episodeModels,
                    seasonToken: season.seasonNumber,
                    onFocusEpisode: { epID in
                        if selectedEpisodeID != epID {
                            selectedEpisodeID = epID
                        }
                    },
                    onSelectEpisode: { epID in
                        if let ep = episodesByID[epID] {
                            selectedEpisodeID = ep.id
                            playingEpisode = ep
                        }
                    },
                    onToggleWatched: { epID in
                        if let ep = episodesByID[epID] {
                            coordinator.toggleWatched(for: ep)
                        }
                    },
                    onDeleteEpisode: { epID in
                        if let ep = episodesByID[epID] {
                            confirmingDeletePlan = LocalDeletePlan.singleEpisode(ep, itemTitle: item.title)
                        }
                    },
                    requestLocalStill: { epID in
                        guard let ep = episodesByID[epID] else { return nil }
                        return await coordinator.ensureLocalStill(for: ep, in: item.id)
                    }
                )
                .frame(height: TVNativeMetrics.episodeSize.height + TVNativeMetrics.stripFocusPadY * 2)
                .focusSection()
            }
        }
    }

    // MARK: - Focusable & Clickable Circular Cast Row (Per-Season Cast)

    private var castSection: some View {
        let castList = activeCast
        let castModels = castList.map(TVCastCellModel.init)
        let castByID = Dictionary(uniqueKeysWithValues: castList.map { ($0.id, $0) })
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("演职员")
                    .font(TVTheme.sectionTitle)
                    .foregroundStyle(TVTheme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                if item.seasons.count > 1, let season = activeSeason {
                    Text(season.title)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(TVTheme.secondaryText)
                }
            }
            .padding(.horizontal, TVNativeMetrics.fullBleedHorizontalInset)

            TVNativeCastStripView(cast: castModels) { memberID in
                if let member = castByID[memberID] {
                    selectedCastMember = member
                }
            }
            .frame(height: TVNativeMetrics.castSize.height + TVNativeMetrics.stripFocusPadY * 2)
            .focusSection()
        }
    }

    // MARK: - Deletion Handler

    private func currentEpisodeDeleteOptionTitle(for ep: LocalEpisodeItem) -> String {
        if item.isMultiVersionMovie, let idx = item.allEpisodes.firstIndex(where: { $0.id == ep.id }) {
            return "仅删当前版本：\(ep.versionDisplayCaption(index: idx + 1))（\(ep.file.formattedSize)）"
        }
        if let part = ep.partLabel, !part.isEmpty {
            return "仅删当前段：\(part)（\(ep.file.formattedSize)）"
        }
        let seasonPrefix = ep.seasonNumber == 0 ? "特别篇" : "第\(ep.seasonNumber)季"
        return "仅删当前集：\(seasonPrefix) 第\(ep.episodeNumber)集（\(ep.file.formattedSize)）"
    }

    /// 等待范围选择 ActionSheet 收起动画完成后再弹出最终确认 Alert，防止 tvOS UIKit 并发弹窗被吞。
    private func scheduleDeleteConfirmation(_ plan: LocalDeletePlan) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            confirmingDeletePlan = plan
        }
    }

    private func performDelete(_ plan: LocalDeletePlan) {
        isDeleting = true
        Task {
            do {
                let totalBefore = item.allEpisodes.count
                let willBeEmpty = plan.episodes.count >= totalBefore
                try await coordinator.deleteEpisodes(plan.episodes, from: item)
                isDeleting = false
                if willBeEmpty || coordinator.item(withID: initialItem.id) == nil {
                    dismiss()
                } else if let updated = coordinator.item(withID: initialItem.id),
                          let next = coordinator.preferredEpisode(for: updated) {
                    selectedSeasonNumber = next.seasonNumber
                    selectedEpisodeID = next.id
                }
            } catch {
                isDeleting = false
                deleteError = error.localizedDescription
            }
        }
    }
}

/// 本地片库永久删除计划（支持单集 / 整季 / 整部作品三种清晰范围与体积统计）。
struct LocalDeletePlan: Identifiable, Equatable {
    enum Scope: Equatable {
        case episode(LocalEpisodeItem)
        case season(LocalSeasonGroup)
        case entireItem
    }

    let id = UUID()
    let scope: Scope
    let itemTitle: String
    let episodes: [LocalEpisodeItem]

    static func singleEpisode(_ ep: LocalEpisodeItem, itemTitle: String) -> LocalDeletePlan {
        LocalDeletePlan(scope: .episode(ep), itemTitle: itemTitle, episodes: [ep])
    }

    static func season(_ season: LocalSeasonGroup, itemTitle: String) -> LocalDeletePlan {
        LocalDeletePlan(scope: .season(season), itemTitle: itemTitle, episodes: season.episodes)
    }

    static func entireItem(_ item: LocalMediaItem) -> LocalDeletePlan {
        LocalDeletePlan(scope: .entireItem, itemTitle: item.title, episodes: item.allEpisodes)
    }

    var totalBytes: Int64 {
        episodes.reduce(0) { $0 + $1.file.size }
    }

    var formattedTotalSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    var sidecarSubtitleCount: Int {
        episodes.reduce(0) { $0 + $1.file.sidecarSubtitles.count }
    }

    var confirmTitle: String {
        switch scope {
        case .episode:
            return "从时光机永久删除该文件？"
        case .season(let season):
            return "从时光机永久删除「\(season.title)」？"
        case .entireItem:
            return "从时光机永久删除整部作品？"
        }
    }

    var confirmMessage: String {
        let subHint = sidecarSubtitleCount > 0 ? "（同时清理 \(sidecarSubtitleCount) 个同名外挂字幕）" : ""
        switch scope {
        case .episode(let ep):
            return "文件：\(ep.file.fileName)\n大小：\(ep.file.formattedSize)\(subHint)\n\n删除后将直接从雷克沙时光机移除，无法恢复。"
        case .season(let season):
            return "范围：《\(itemTitle)》\(season.title)（共 \(episodes.count) 个视频文件）\n总大小：\(formattedTotalSize)\(subHint)\n\n删除后将直接从雷克沙时光机移除，无法恢复。"
        case .entireItem:
            return "范围：《\(itemTitle)》全部 \(episodes.count) 个视频文件\n总大小：\(formattedTotalSize)\(subHint)\n\n删除后将直接从雷克沙时光机移除，无法恢复。"
        }
    }
}

/// 内嵌暖金进度填充的主播放按钮内容（与 Apple TV 磨砂玻璃 / 亮白落焦协调）。
struct ProgressFilledPlayLabel: View {
    let title: String
    let progress: Double
    @Environment(\.isFocused) private var focused

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "play.fill")
                .font(.system(size: 24, weight: .bold))
            Text(title)
                .font(.system(size: 29, weight: .bold).monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .frame(height: 72)
        .background(alignment: .leading) {
            if progress > 0.01 {
                Rectangle()
                    .fill(focused ? TVTheme.accent.opacity(0.32) : TVTheme.accent.opacity(0.42))
                    .scaleEffect(x: min(max(progress, 0.06), 1), y: 1, anchor: .leading)
            }
        }
    }
}

struct ProgressCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ProgressCapsuleFace(label: configuration.label)
    }
}

private struct ProgressCapsuleFace<Content: View>: View {
    let label: Content
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        label
            .foregroundStyle(focused ? TVTheme.focusInk : Color.white)
            .background {
                if focused {
                    Capsule(style: .continuous).fill(TVTheme.focusSurface)
                } else {
                    Capsule(style: .continuous)
                        .fill(Color(white: 0.22, opacity: 0.86))
                }
            }
            .clipShape(Capsule(style: .continuous))
            .background {
                if focused {
                    Capsule(style: .continuous)
                        .fill(Color.black)
                        .shadow(color: Color.black.opacity(0.55), radius: 12, y: 8)
                }
            }
            .overlay {
                if !focused {
                    Capsule(style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.30), Color.white.opacity(0.06)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                }
            }
            .scaleEffect(focused && !reduceMotion ? 1.045 : 1.0)
            .zIndex(focused ? 1 : 0)
            .animation(.spring(response: 0.16, dampingFraction: 0.86), value: focused)
    }
}

/// 隔离的可比对影院背景层（无 GeometryReader、无实时 4K `.blur()`，切集时仅在背景图真的变化才重绘）。
private struct LocalCinemaBackdropView: View, Equatable {
    let fanartURL: URL?
    let localStillFileName: String?
    let fallbackPosterURL: URL?

    var body: some View {
        ZStack {
            if let fanartURL {
                TVArtworkImage(
                    url: fanartURL,
                    contentMode: .fill,
                    alignment: .top,
                    maxPixelSize: 1600
                ) {
                    TVCanvasBackground(ambientArtworkURL: fallbackPosterURL)
                }
            } else if let localStillFileName {
                TVArtworkImage(
                    url: nil,
                    localStillFileName: localStillFileName,
                    contentMode: .fill,
                    alignment: .center,
                    maxPixelSize: 1280
                ) {
                    TVCanvasBackground(ambientArtworkURL: fallbackPosterURL)
                }
            } else {
                TVCanvasBackground(ambientArtworkURL: fallbackPosterURL)
            }

            // 渐进式影院竖向遮罩：上方 36% 保持通透明亮，中段自然加深保障亮色背景上的文字高对比度
            LinearGradient(
                stops: [
                    .init(color: TVTheme.background.opacity(0.08), location: 0.0),
                    .init(color: TVTheme.background.opacity(0.16), location: 0.30),
                    .init(color: TVTheme.background.opacity(0.74), location: 0.54),
                    .init(color: TVTheme.background.opacity(0.96), location: 0.76),
                    .init(color: TVTheme.background, location: 0.92)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // 柔和左侧文字可读性羽化层（绝不把右侧画面糊灰）
            LinearGradient(
                stops: [
                    .init(color: TVTheme.background.opacity(0.62), location: 0.0),
                    .init(color: TVTheme.background.opacity(0.28), location: 0.36),
                    .init(color: .clear, location: 0.64)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 纯正圆演职员头像卡片（严格保持 Circle() 正圆、顶部人像对齐、硬件加速落焦投影）。
struct CastAvatarCard: View {
    let member: LocalCastMember
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 11) {
            TVArtworkImage(
                url: member.profileURL,
                contentMode: .fill,
                alignment: .top,
                maxPixelSize: 280
            ) {
                ZStack {
                    LinearGradient(
                        colors: [Color.white.opacity(0.14), Color.white.opacity(0.05)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "person.fill")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.32))
                }
            }
            .frame(width: 136, height: 136)
            .clipShape(Circle())
            .background {
                if focused {
                    Circle()
                        .fill(Color.black)
                        .shadow(color: Color.black.opacity(0.58), radius: 10, y: 8)
                }
            }
            .overlay {
                Circle()
                    .strokeBorder(focused ? Color.white : Color.white.opacity(0.14), lineWidth: focused ? 3 : 0.8)
            }

            VStack(spacing: 3) {
                Text(member.name)
                    .font(.system(size: 20, weight: focused ? .bold : .semibold))
                    .foregroundStyle(focused ? Color.white : TVTheme.primaryText.opacity(0.9))
                    .lineLimit(1)
                let displayRole = member.formattedRoleDisplay
                if !displayRole.isEmpty {
                    Text(displayRole)
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(focused ? Color.white.opacity(0.76) : TVTheme.secondaryText)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: 158)
        .scaleEffect(focused && !reduceMotion ? 1.08 : 1.0)
        .zIndex(focused ? 1 : 0)
        .animation(.spring(response: 0.16, dampingFraction: 0.86), value: focused)
    }
}

/// 点击演职员头像后弹出的「演员个人资料与片库作品」统一页（本地与在线详情页共用）。
struct LocalActorWorksSheet: View {
    let member: LocalCastMember
    let works: [LocalMediaItem]
    let currentItemID: String
    @ObservedObject var coordinator: LocalLibraryCoordinator

    @Environment(\.dismiss) private var dismiss
    @State private var personProfile: ActorPersonProfile?
    @State private var isLoadingProfile = false
    @State private var showingFullBiography = false
    @FocusState private var focusedWorkID: String?

    private static let bioPreviewMaxWidth: CGFloat = 1500
    private static let bioPreviewFontSize: CGFloat = 20
    private static let bioPreviewLineSpacing: CGFloat = 5
    private static let bioPreviewMaxLines: Int = 4

    private var subtitleLine: String {
        let roleText = member.formattedRoleDisplay
        if works.isEmpty {
            return roleText.isEmpty ? "演职员资料来自 TMDB" : roleText
        }
        if roleText.isEmpty {
            return "本地片库共收录 \(works.count) 部相关作品"
        }
        return "\(roleText) · 本地片库共 \(works.count) 部相关作品"
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .top, spacing: 26) {
                    TVArtworkImage(url: member.profileURL, contentMode: .fill, alignment: .top, maxPixelSize: 320) {
                        Color.white.opacity(0.08).overlay {
                            Image(systemName: "person.fill")
                                .font(.largeTitle)
                                .foregroundStyle(Color.white.opacity(0.3))
                        }
                    }
                    .frame(width: 124, height: 124)
                    .clipShape(Circle())
                    .overlay { Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1.2) }
                    .shadow(color: Color.black.opacity(0.45), radius: 12, y: 6)

                    VStack(alignment: .leading, spacing: 10) {
                        Text(member.name)
                            .font(.system(size: 40, weight: .bold))
                            .foregroundStyle(Color.white)

                        Text(subtitleLine)
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(TVTheme.primaryText.opacity(0.86))

                        if let lifeSpan = personProfile?.lifeSpanSummary() {
                            HStack(spacing: 12) {
                                Label(lifeSpan, systemImage: "calendar")
                                    .font(.system(size: 19, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(TVTheme.accent)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                                    }

                                if let place = personProfile?.placeOfBirth?.trimmingCharacters(in: .whitespacesAndNewlines), !place.isEmpty {
                                    Text(place)
                                        .font(.system(size: 19, weight: .regular))
                                        .foregroundStyle(TVTheme.secondaryText)
                                        .lineLimit(1)
                                }
                            }
                        } else if isLoadingProfile {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .scaleEffect(0.75)
                                Text("正在载入生卒与简介…")
                                    .font(.system(size: 18))
                                    .foregroundStyle(TVTheme.secondaryText)
                            }
                        } else if personProfile == nil {
                            Text("暂未获取到生卒资料（可在时光机网络设置配置反代或代理）")
                                .font(.system(size: 18))
                                .foregroundStyle(TVTheme.secondaryText.opacity(0.8))
                        }

                        if let bio = personProfile?.cleanedBiography {
                            let isTruncated = ActorBiographyLayout.exceedsPreviewLines(
                                text: bio,
                                width: Self.bioPreviewMaxWidth,
                                fontSize: Self.bioPreviewFontSize,
                                lineSpacing: Self.bioPreviewLineSpacing,
                                maxLines: Self.bioPreviewMaxLines
                            )
                            if isTruncated {
                                Button {
                                    showingFullBiography = true
                                } label: {
                                    ActorBiographyPreviewCard(
                                        biography: bio,
                                        maxLines: Self.bioPreviewMaxLines,
                                        fontSize: Self.bioPreviewFontSize,
                                        lineSpacing: Self.bioPreviewLineSpacing
                                    )
                                }
                                .buttonStyle(UnstyledButtonStyle())
                                .focusEffectDisabled()
                                .frame(maxWidth: Self.bioPreviewMaxWidth, alignment: .leading)
                                .padding(.top, 4)
                            } else {
                                Text(bio)
                                    .font(.system(size: Self.bioPreviewFontSize, weight: .regular))
                                    .foregroundStyle(Color.white.opacity(0.78))
                                    .lineSpacing(Self.bioPreviewLineSpacing)
                                    .frame(maxWidth: Self.bioPreviewMaxWidth, alignment: .leading)
                                    .padding(.top, 2)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }

                if works.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "film")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(TVTheme.secondaryText)
                        Text("本地片库暂未收录该演员的作品")
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(TVTheme.secondaryText)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("片库相关作品")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(TVTheme.primaryText)

                        ScrollView {
                            let columns = Array(repeating: GridItem(.flexible(minimum: 200), spacing: 30, alignment: .top), count: 6)
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 34) {
                                ForEach(works) { work in
                                    NavigationLink(value: work) {
                                        LocalPosterCard(
                                            item: work,
                                            isUnwatched: coordinator.isItemUnwatched(work),
                                            progressFraction: coordinator.itemProgressFraction(work)
                                        )
                                    }
                                    .buttonStyle(UnstyledButtonStyle())
                                    .focusEffectDisabled()
                                    .focused($focusedWorkID, equals: work.id)
                                }
                            }
                            .padding(.vertical, 16)
                            .padding(.horizontal, 12)
                        }
                        .focusSection()
                    }
                }
            }
            .padding(.horizontal, TVTheme.pageInset)
            .padding(.vertical, 44)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                TVCanvasBackground(ambientArtworkURL: member.profileURL)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: LocalMediaItem.self) { target in
                LocalDetailScreen(item: target, coordinator: coordinator)
            }
            .defaultFocus($focusedWorkID, works.first?.id)
            .fullScreenCover(isPresented: $showingFullBiography) {
                ActorBiographyReaderSheet(
                    member: member,
                    profile: personProfile
                )
            }
            .task(id: member.id) {
                isLoadingProfile = true
                let loaded = await coordinator.fetchPersonProfile(for: member)
                guard !Task.isCancelled else { return }
                personProfile = loaded
                isLoadingProfile = false
            }
        }
        .onExitCommand { dismiss() }
    }
}

/// 确定性判断演员简介在客厅大屏宽度下是否超过预览行数（避免 SwiftUI 测量回调触发多轮重排）。
enum ActorBiographyLayout {
    static func exceedsPreviewLines(
        text: String,
        width: CGFloat,
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        maxLines: Int
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, width > 40, maxLines > 0 else { return false }
        let font = UIFont.systemFont(ofSize: fontSize, weight: .regular)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.lineBreakMode = .byWordWrapping
        let rect = (trimmed as NSString).boundingRect(
            with: CGSize(width: width - 36, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: style],
            context: nil
        )
        let singleLineHeight = font.lineHeight + lineSpacing
        let allowedHeight = singleLineHeight * CGFloat(maxLines) + 2
        return rect.height > allowedHeight
    }
}

/// 可落焦的演员长简介预览卡片（连续曲率圆角 + 落焦高亮 + 右下角「展开全文」提示）。
private struct ActorBiographyPreviewCard: View {
    let biography: String
    let maxLines: Int
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    @Environment(\.isFocused) private var focused

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(biography)
                .font(.system(size: fontSize, weight: .regular))
                .foregroundStyle(focused ? Color.white.opacity(0.95) : Color.white.opacity(0.78))
                .lineSpacing(lineSpacing)
                .lineLimit(maxLines)
                .multilineTextAlignment(.leading)

            HStack {
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Text("展开完整简介")
                        .font(.system(size: 16, weight: .semibold))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(focused ? Color.black : TVTheme.accent)
                .padding(.horizontal, 13)
                .padding(.vertical, 5)
                .background(
                    focused ? Color.white : Color.white.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(
            focused ? Color.white.opacity(0.14) : Color.white.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(focused ? Color.white : Color.white.opacity(0.12), lineWidth: focused ? 2.5 : 0.8)
        }
        .scaleEffect(focused ? 1.015 : 1.0)
        .animation(.spring(response: 0.16, dampingFraction: 0.86), value: focused)
    }
}

/// 演员完整简介全屏阅读浮层（大字舒适排版 + 原生 Siri 遥控器上下滑动滚动）。
struct ActorBiographyReaderSheet: View {
    let member: LocalCastMember
    let profile: ActorPersonProfile?
    @Environment(\.dismiss) private var dismiss

    private var fullText: String {
        profile?.formattedBiographyParagraphs
            ?? profile?.cleanedBiography
            ?? "暂无演职员简介"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack(alignment: .center, spacing: 24) {
                TVArtworkImage(url: member.profileURL, contentMode: .fill, alignment: .top, maxPixelSize: 280) {
                    Color.white.opacity(0.08).overlay {
                        Image(systemName: "person.fill")
                            .font(.largeTitle)
                            .foregroundStyle(Color.white.opacity(0.3))
                    }
                }
                .frame(width: 104, height: 104)
                .clipShape(Circle())
                .overlay { Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 1.2) }
                .shadow(color: Color.black.opacity(0.45), radius: 10, y: 5)

                VStack(alignment: .leading, spacing: 8) {
                    Text(member.name)
                        .font(.system(size: 40, weight: .bold))
                        .foregroundStyle(Color.white)

                    HStack(spacing: 14) {
                        if let lifeSpan = profile?.lifeSpanSummary() {
                            Label(lifeSpan, systemImage: "calendar")
                                .font(.system(size: 19, weight: .semibold).monospacedDigit())
                                .foregroundStyle(TVTheme.accent)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                                }
                        }

                        if let place = profile?.placeOfBirth?.trimmingCharacters(in: .whitespacesAndNewlines), !place.isEmpty {
                            Text(place)
                                .font(.system(size: 20, weight: .regular))
                                .foregroundStyle(TVTheme.secondaryText)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            TVScrollableBiographyTextView(text: fullText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 34)
                .padding(.vertical, 28)
                .background(
                    Color.black.opacity(0.46),
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                }

            HStack {
                Text("上下滑动或按方向键阅读完整简介 · 按返回键关闭")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(TVTheme.secondaryText)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, TVTheme.pageInset)
        .padding(.vertical, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            TVCanvasBackground(ambientArtworkURL: member.profileURL)
        }
        .onExitCommand { dismiss() }
    }
}

/// 支持 Siri 遥控器触摸板滑屏与方向键步进滚动的原生 tvOS 长文控件。
final class TVFocusableBiographyTextView: UITextView {
    override var canBecomeFocused: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let maxY = max(0, contentSize.height - bounds.height + adjustedContentInset.bottom)
        guard maxY > 4 else {
            super.pressesBegan(presses, with: event)
            return
        }
        for press in presses {
            switch press.type {
            case .downArrow:
                let nextY = min(maxY, contentOffset.y + 240)
                setContentOffset(CGPoint(x: 0, y: nextY), animated: true)
                flashScrollIndicators()
                return
            case .upArrow:
                let nextY = max(0, contentOffset.y - 240)
                setContentOffset(CGPoint(x: 0, y: nextY), animated: true)
                flashScrollIndicators()
                return
            default:
                break
            }
        }
        super.pressesBegan(presses, with: event)
    }
}

/// tvOS 原生可遥控器滚动的长文本阅读控件（支持触摸板滑屏与方向键滚动）。
struct TVScrollableBiographyTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> TVFocusableBiographyTextView {
        let tv = TVFocusableBiographyTextView()
        tv.backgroundColor = .clear
        tv.isSelectable = true
        tv.isScrollEnabled = true
        tv.isUserInteractionEnabled = true
        tv.showsVerticalScrollIndicator = true
        tv.indicatorStyle = .white
        tv.bounces = true
        tv.textContainerInset = UIEdgeInsets(top: 6, left: 4, bottom: 24, right: 16)
        tv.textContainer.lineFragmentPadding = 0
        tv.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        applyStyledText(to: tv)
        return tv
    }

    func updateUIView(_ uiView: TVFocusableBiographyTextView, context: Context) {
        if uiView.text != text {
            applyStyledText(to: uiView)
            uiView.setContentOffset(.zero, animated: false)
        }
    }

    private func applyStyledText(to tv: UITextView) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 11
        style.paragraphSpacing = 22
        style.lineBreakMode = .byWordWrapping
        let compactParagraphs = text.replacingOccurrences(of: "\n\n", with: "\n")
        tv.attributedText = NSAttributedString(
            string: compactParagraphs,
            attributes: [
                .font: UIFont.systemFont(ofSize: 28, weight: .regular),
                .foregroundColor: UIColor.white.withAlphaComponent(0.92),
                .paragraphStyle: style
            ]
        )
    }
}
