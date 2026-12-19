import SwiftUI

/// 在线影院级详情页（与本地时光机详情页保持统一视觉语言）：
/// - 全屏高清 Fanart 背景图（由内置免费 TMDB 静默补齐，未命中时优雅回落至模糊海报）
/// - 左侧操作区：`👁 标为已看/已看`、紧凑「播放线路」切换，以及内嵌暖金进度填充的主播放按钮
/// - 右侧评分/时长/日期/分级/标签 + 随聚焦集联动的剧情简介
/// - 有 TMDB 单集剧照时展示 16:9 单集剧照横滑条（右上角未看折角 + 底部进度条）；短剧/综艺无剧照时自动回落简洁选集卡片
/// - 底部纯正圆头像演职员表
struct DetailScreen: View {
    let title: CatalogTitle
    var historyEpisode: Episode? = nil
    let recordPlayback: (CatalogTitle, Episode) -> Void

    @ObservedObject private var watchStore = OnlineWatchStore.shared
    @State private var detail: CatalogDetail?
    @State private var enriched: OnlineEnrichedMetadata?
    @State private var activeLine: Int?
    @State private var showLinePicker = false
    @State private var selectedEpisodeID: URL?
    @State private var playing: PlaybackRequest?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var selectedCastMember: LocalCastMember?
    @FocusState private var primaryPlayFocused: Bool
    @FocusState private var focusedEpisodeID: URL?

    private var activeLineObject: PlaybackLine? {
        guard let detail else { return nil }
        return detail.lines.first(where: { $0.id == activeLine }) ?? detail.lines.first
    }

    private var currentEpisodes: [Episode] {
        activeLineObject?.episodes ?? []
    }

    private var activeEpisode: Episode? {
        if let selectedEpisodeID, let hit = currentEpisodes.first(where: { $0.id == selectedEpisodeID }) {
            return hit
        }
        if let detail, let historyEpisode, let matched = detail.episode(from: historyEpisode) {
            return matched
        }
        return currentEpisodes.first
    }

    private var activeEpisodeArtwork: OnlineEpisodeArtwork? {
        guard let ep = activeEpisode,
              let num = OnlineMetadataEnricher.extractEpisodeNumber(from: ep.name) else { return nil }
        return enriched?.episodeArtwork[num]
    }

    private var activeWatchState: LocalWatchState? {
        guard let ep = activeEpisode else { return nil }
        return watchStore.state(titleID: title.id, episode: ep)
    }

    private var shouldShowStillStrip: Bool {
        guard let enriched, enriched.hasAnyEpisodeStill, currentEpisodes.count > 1 else { return false }
        let matchedCount = currentEpisodes.prefix(12).filter { ep in
            guard let num = OnlineMetadataEnricher.extractEpisodeNumber(from: ep.name) else { return false }
            return enriched.episodeArtwork[num]?.stillURL != nil
        }.count
        return matchedCount > 0
    }

    var body: some View {
        ZStack(alignment: .top) {
            TVTheme.background.ignoresSafeArea()
            backdropLayer

            ScrollView {
                VStack(alignment: .leading, spacing: 44) {
                    heroHeader

                    if let failure {
                        ScreenMessage(symbol: "exclamationmark.circle", message: failure) { attempt += 1 }
                            .padding(.top, 20)
                    } else if let detail {
                        if showLinePicker && detail.lines.count > 1 {
                            linePicker(detail)
                                .transition(.opacity)
                        }
                        episodeSection(detail)
                    } else {
                        HStack(spacing: 16) {
                            ProgressView().tint(TVTheme.accent)
                            Text("正在载入线路与剧集…")
                                .font(.callout)
                                .foregroundStyle(TVTheme.secondaryText)
                        }
                        .padding(.vertical, 32)
                    }

                    if let cast = enriched?.cast, !cast.isEmpty {
                        castSection(cast)
                    }
                }
                .padding(.horizontal, TVTheme.pageInset)
                .padding(.top, enriched?.backdropURL != nil ? 230 : 140)
                .padding(.bottom, 96)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .defaultFocus($primaryPlayFocused, true)
        .onChange(of: focusedEpisodeID) { _, newID in
            if let newID { selectedEpisodeID = newID }
        }
        .fullScreenCover(item: $selectedCastMember) { member in
            LocalActorWorksSheet(
                member: member,
                works: LocalLibraryCoordinator.shared.items(featuringActor: member.name),
                currentItemID: String(title.id),
                coordinator: LocalLibraryCoordinator.shared
            )
        }
        .fullScreenCover(item: $playing) { request in
            let saved = watchStore.state(titleID: title.id, episode: request.episode)
            let startPos = saved?.isInProgress == true ? (saved?.positionSeconds ?? 0) : 0
            PlaybackScreen(
                title: title.name,
                request: request,
                startPosition: startPos,
                onStart: {
                    recordPlayback(title, request.episode)
                },
                onProgress: { pos, dur in
                    watchStore.recordProgress(titleID: title.id, episode: request.episode, position: pos, duration: dur)
                }
            )
        }
        .task(id: attempt) {
            await load()
        }
    }

    // MARK: - Full-Bleed Cinema Backdrop

    private var backdropLayer: some View {
        ZStack {
            if let fanart = enriched?.backdropURL ?? activeEpisodeArtwork?.stillURL {
                TVArtworkImage(url: fanart, contentMode: .fill, alignment: .top, maxPixelSize: 1600) {
                    TVCanvasBackground(ambientArtworkURL: title.poster)
                }
            } else {
                TVCanvasBackground(ambientArtworkURL: title.poster)
            }

            LinearGradient(
                stops: [
                    .init(color: TVTheme.background.opacity(0.08), location: 0.0),
                    .init(color: TVTheme.background.opacity(0.16), location: 0.34),
                    .init(color: TVTheme.background.opacity(0.68), location: 0.58),
                    .init(color: TVTheme.background.opacity(0.95), location: 0.78),
                    .init(color: TVTheme.background, location: 0.94)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            LinearGradient(
                stops: [
                    .init(color: TVTheme.background.opacity(0.56), location: 0.0),
                    .init(color: TVTheme.background.opacity(0.24), location: 0.34),
                    .init(color: .clear, location: 0.62)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Hero Header (Unified with Local Detail Screen)

    private var heroHeader: some View {
        let ep = activeEpisode
        let watched = activeWatchState?.isWatched == true
        let epArtwork = activeEpisodeArtwork

        return VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(TVTheme.accent)
                        .frame(width: 8, height: 8)
                    Text("在线片源")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.78))
                }
                if title.isEnglishEdition {
                    HStack(spacing: 6) {
                        Image(systemName: "globe")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(TVTheme.accent)
                        Text("英文原声")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.white.opacity(0.92))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .background(Color(white: 0.16, opacity: 0.80), in: Capsule(style: .continuous))
                    .overlay { Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.7) }
                }
            }
            .shadow(color: .black.opacity(0.6), radius: 8, y: 2)

            VStack(alignment: .leading, spacing: 12) {
                if let logoURL = enriched?.logoURL {
                    TVArtworkImage(url: logoURL, contentMode: .fit, alignment: .bottomLeading, maxPixelSize: 800) {
                        fallbackHeroTitle
                    }
                    .frame(width: 480, height: 108, alignment: .bottomLeading)
                    .shadow(color: .black.opacity(0.75), radius: 18, y: 6)
                } else {
                    fallbackHeroTitle
                }

                if let ep, currentEpisodes.count > 1 {
                    Text(episodeSubheadline(episode: ep, artwork: epArtwork))
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.80))
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.65), radius: 10, y: 3)
                }
            }

            HStack(alignment: .top, spacing: 52) {
                VStack(alignment: .leading, spacing: 14) {
                    if let detail, let ep {
                        Button {
                            playing = detail.playbackRequest(for: ep, manualLineID: activeLine)
                        } label: {
                            ProgressFilledPlayLabel(
                                title: primaryButtonText(episode: ep, state: activeWatchState),
                                progress: activeWatchState?.isInProgress == true ? (activeWatchState?.progressFraction ?? 0) : 0
                            )
                        }
                        .buttonStyle(ProgressCapsuleButtonStyle())
                        .focused($primaryPlayFocused)
                        .focusEffectDisabled()
                        .accessibilityIdentifier("play-history-episode")
                    }

                    HStack(spacing: 12) {
                        if let ep {
                            Button {
                                watchStore.toggleWatched(titleID: title.id, episode: ep)
                            } label: {
                                Label(watched ? "已看" : "标为已看", systemImage: watched ? "checkmark.circle.fill" : "eye")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(TVPillStyle(selected: watched, compact: true))
                            .focusEffectDisabled()
                        }

                        if let detail, detail.lines.count > 1 {
                            Button {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    showLinePicker.toggle()
                                }
                            } label: {
                                let label = activeLine.flatMap { id in detail.lines.first { $0.id == id }?.name } ?? "自动选线"
                                Label("\(label) (\(detail.lines.count))", systemImage: "antenna.radiowaves.left.and.right")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(TVPillStyle(selected: showLinePicker || activeLine != nil, compact: true))
                            .focusEffectDisabled()
                        }
                    }
                }
                .frame(width: 496, alignment: .leading)
                .focusSection()

                VStack(alignment: .leading, spacing: 14) {
                    metadataRow(artwork: epArtwork)

                    let synopsis = preferredSynopsis(artwork: epArtwork)
                    if !synopsis.isEmpty {
                        Text(synopsis)
                            .font(.system(size: 23, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.86))
                            .lineSpacing(7)
                            .lineLimit(4)
                            .shadow(color: .black.opacity(0.55), radius: 8, y: 2)
                    }
                }
                .frame(maxWidth: 940, alignment: .leading)
            }
        }
    }

    private var fallbackHeroTitle: some View {
        Text(title.name)
            .font(.system(size: 52, weight: .bold))
            .tracking(-0.6)
            .foregroundStyle(Color.white)
            .lineLimit(2)
            .shadow(color: .black.opacity(0.72), radius: 18, y: 6)
            .accessibilityAddTraits(.isHeader)
    }

    private func episodeSubheadline(episode: Episode, artwork: OnlineEpisodeArtwork?) -> String {
        if let epTitle = artwork?.title, !epTitle.isEmpty, epTitle != title.name {
            return "\(episode.name) · \(epTitle)"
        }
        return episode.name
    }

    private func primaryButtonText(episode: Episode, state: LocalWatchState?) -> String {
        if let state, state.isInProgress {
            return "继续 \(state.formattedResumeTime)"
        }
        if currentEpisodes.count > 1 {
            return "播放 \(episode.name)"
        }
        return "立即播放"
    }

    private func preferredSynopsis(artwork: OnlineEpisodeArtwork?) -> String {
        if let ov = artwork?.overview, !ov.isEmpty { return ov }
        if let ov = detail?.synopsis, !ov.isEmpty { return ov }
        return enriched?.overview ?? ""
    }

    private func metadataRow(artwork: OnlineEpisodeArtwork?) -> some View {
        let displayRating = title.rating ?? enriched?.rating
        let runtime = artwork?.runtimeMinutes ?? enriched?.runtimeMinutes
        let date = artwork?.airDate ?? enriched?.releaseDate
        let tags = enriched?.genres.isEmpty == false ? (enriched?.genres ?? []) : metadataTags

        return HStack(spacing: 14) {
            if let displayRating {
                HStack(spacing: 5) {
                    Image(systemName: "star.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(TVTheme.accent)
                    Text(displayRating, format: .number.precision(.fractionLength(1)))
                        .fontWeight(.bold)
                        .monospacedDigit()
                }
            }
            if let runtime, runtime > 0 {
                Text("\(runtime) 分钟")
            }
            if let date, !date.isEmpty {
                Text(date)
            }
            if let cert = enriched?.contentRating, !cert.isEmpty {
                Text(cert)
                    .font(.system(size: 18, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.32), lineWidth: 1.2)
                    }
            }
            if !tags.isEmpty {
                Text(tags.prefix(3).joined(separator: " · "))
                    .foregroundStyle(TVTheme.secondaryText)
                    .lineLimit(1)
            }
        }
        .font(.system(size: 22, weight: .medium))
        .foregroundStyle(TVTheme.primaryText.opacity(0.9))
    }

    private var metadataTags: [String] {
        let parts = title.subtitle.split { "/，,·".contains($0) }
        var seen = Set<String>()
        return ((detail?.tags ?? []) + parts.map(String.init))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    // MARK: - Episodes (16:9 Stills Strip when enriched, Cinema Card Grid fallback)

    @ViewBuilder
    private func episodeSection(_ detail: CatalogDetail) -> some View {
        if let line = activeLineObject {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("选集")
                        .font(TVTheme.sectionTitle)
                        .foregroundStyle(TVTheme.primaryText)
                        .accessibilityAddTraits(.isHeader)
                    Text("共 \(line.episodes.count) 集")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(TVTheme.secondaryText)
                }

                if shouldShowStillStrip {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 26) {
                            ForEach(line.episodes) { episode in
                                let epNum = OnlineMetadataEnricher.extractEpisodeNumber(from: episode.name)
                                let artwork = epNum.flatMap { enriched?.episodeArtwork[$0] }
                                let st = watchStore.state(titleID: title.id, episode: episode)
                                Button {
                                    selectedEpisodeID = episode.id
                                    playing = detail.playbackRequest(for: episode, manualLineID: activeLine)
                                } label: {
                                    OnlineEpisodeStillCard(
                                        episode: episode,
                                        artwork: artwork,
                                        fallbackBackdrop: enriched?.backdropURL ?? title.poster,
                                        watchState: st
                                    )
                                }
                                .buttonStyle(UnstyledButtonStyle())
                                .focusEffectDisabled()
                                .focused($focusedEpisodeID, equals: episode.id)
                                .accessibilityIdentifier("episode-\(episode.id.lastPathComponent)")
                            }
                        }
                        .padding(.vertical, 20)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                } else {
                    let matchedHistory = historyEpisode.flatMap { detail.episode(from: $0) }
                    let columns = Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: 6)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                        ForEach(line.episodes) { episode in
                            let st = watchStore.state(titleID: title.id, episode: episode)
                            let isHistory = matchedHistory?.matchingName == episode.matchingName
                            let isUnwatched = st == nil || (st?.isWatched == false && st?.isInProgress == false)
                            Button {
                                selectedEpisodeID = episode.id
                                playing = detail.playbackRequest(for: episode, manualLineID: activeLine)
                            } label: {
                                OnlineCompactEpisodeCard(
                                    name: episode.name,
                                    watchState: st,
                                    isHistory: isHistory,
                                    isUnwatched: isUnwatched && !isHistory
                                )
                            }
                            .buttonStyle(UnstyledButtonStyle())
                            .focusEffectDisabled()
                            .focused($focusedEpisodeID, equals: episode.id)
                            .accessibilityIdentifier("episode-\(episode.id.lastPathComponent)")
                        }
                    }
                    .padding(.vertical, 6)
                    .focusSection()
                }
            }
        } else {
            ScreenMessage(symbol: "film", message: "片源暂未提供可选剧集")
        }
    }

    // MARK: - Compact Line Picker (Expandable)

    private func linePicker(_ detail: CatalogDetail) -> some View {
        let columnCount = 6
        let spacing: CGFloat = 16
        let columns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: columnCount)
        let visibleRows = detail.lines.count + 1 > columnCount ? 2 : 1
        let height: CGFloat = visibleRows == 1 ? 78 : 156
        return VStack(alignment: .leading, spacing: 14) {
            Text("选择播放线路")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(TVTheme.secondaryText)
            ScrollView {
                LazyVGrid(columns: columns, spacing: spacing) {
                    lineButton("自动选线", id: nil)
                    ForEach(detail.lines) { choice in
                        lineButton(choice.name, id: choice.id)
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 8)
            }
            .scrollDisabled(detail.lines.count + 1 <= 2 * columnCount)
            .frame(height: height)
            .focusSection()
        }
        .padding(20)
        .background(TVTheme.panel.opacity(0.9), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(TVTheme.outline, lineWidth: 1)
        }
    }

    private func lineButton(_ name: String, id: Int?) -> some View {
        let selected = id == activeLine
        return Button {
            activeLine = id
            withAnimation(.easeOut(duration: 0.2)) { showLinePicker = false }
        } label: {
            HStack(spacing: 8) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .accessibilityHidden(true)
                }
                Text(name).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(TVPillStyle(selected: selected, compact: true))
        .focusEffectDisabled()
        .accessibilityIdentifier(id.map { "line-\($0)" } ?? "line-automatic")
    }

    private func castSection(_ cast: [LocalCastMember]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("演职员")
                .font(TVTheme.sectionTitle)
                .foregroundStyle(TVTheme.primaryText)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 28) {
                    ForEach(cast) { member in
                        Button {
                            selectedCastMember = member
                        } label: {
                            CastAvatarCard(member: member)
                        }
                        .buttonStyle(UnstyledButtonStyle())
                        .focusEffectDisabled()
                    }
                }
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .focusSection()
        }
    }

    // MARK: - Parallel Detail + TMDB Enrichment Load

    private func load() async {
        failure = nil
        do {
            let loaded = try await KekeCatalog.shared.detail(title)
            guard !Task.isCancelled else { return }
            detail = loaded
            if selectedEpisodeID == nil {
                if let historyEpisode, let matched = loaded.episode(from: historyEpisode) {
                    selectedEpisodeID = matched.id
                } else {
                    selectedEpisodeID = loaded.lines.first?.episodes.first?.id
                }
            }
            // 后台静默补齐高清 Fanart 背景图、16:9 剧照与演职员（不影响起播速度）
            let meta = await OnlineMetadataEnricher.shared.enrich(
                title: title,
                detail: loaded,
                tmdbKeyOverride: LocalLibraryCoordinator.shared.durable.tmdbKeyOverride
            )
            guard !Task.isCancelled else { return }
            if let meta {
                withAnimation(.easeInOut(duration: 0.25)) {
                    enriched = meta
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
    }
}

/// 在线紧凑选集卡片（无剧照回落态）：背景、描边、右上角未看折角与底部进度条严格对齐同一外框，杜绝内边距偏移。
private struct OnlineCompactEpisodeCard: View {
    let name: String
    let watchState: LocalWatchState?
    let isHistory: Bool
    let isUnwatched: Bool

    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selected: Bool {
        isHistory || watchState?.isInProgress == true
    }

    var body: some View {
        let bg: Color = focused
            ? TVTheme.accent
            : (selected ? TVTheme.accentSoft : TVTheme.surface)
        let fg: Color = focused
            ? TVTheme.accentInk
            : (selected ? TVTheme.accent : TVTheme.primaryText)
        let border: Color = focused
            ? TVTheme.accent
            : (selected ? TVTheme.accent.opacity(0.55) : TVTheme.outline)

        VStack(spacing: 4) {
            Text(name)
                .font(.system(size: name.count > 12 ? 22 : 26, weight: focused || selected ? .semibold : .medium))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let watchState, watchState.isWatched {
                Text("已看").font(.caption2.weight(.semibold)).opacity(0.85)
            } else if let watchState, watchState.isInProgress {
                Text("已看 \(Int((watchState.progressFraction * 100).rounded()))%")
                    .font(.caption2.weight(.semibold)).opacity(0.9)
            } else if isHistory {
                Text("上次观看").font(.caption2.weight(.semibold)).opacity(0.85)
            }
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, minHeight: 74)
        .background(bg)
        .overlay(alignment: .topTrailing) {
            if isUnwatched && !focused {
                UnwatchedCornerBadge(size: 36)
            }
        }
        .overlay(alignment: .bottom) {
            if let progress = watchState?.progressFraction, progress > 0.01 {
                TVProgressBar(progress: progress, height: 4, capsule: false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .background {
            if focused {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black)
                    .shadow(color: TVTheme.accent.opacity(0.32), radius: 14, y: 6)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(border, lineWidth: focused ? 3 : 1)
        }
        .scaleEffect(focused && !reduceMotion ? 1.03 : 1.0)
        .zIndex(focused ? 1 : 0)
        .animation(.spring(response: 0.16, dampingFraction: 0.86), value: focused)
    }
}

/// 在线单集 16:9 剧照卡片（与本地单集卡片视觉完全一致）。
private struct OnlineEpisodeStillCard: View {
    let episode: Episode
    let artwork: OnlineEpisodeArtwork?
    let fallbackBackdrop: URL?
    let watchState: LocalWatchState?

    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isUnwatched: Bool {
        guard let watchState else { return true }
        return !watchState.isWatched && !watchState.isInProgress
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            LandscapeArtworkView(url: artwork?.stillURL ?? fallbackBackdrop, fallbackSymbol: "tv", fallbackLabel: episode.name, cornerRadius: 14)
                .frame(width: 376)
                .overlay(alignment: .topTrailing) {
                    if isUnwatched {
                        UnwatchedCornerBadge(size: 36)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let progress = watchState?.progressFraction, progress > 0.01 {
                        TVProgressBar(progress: progress, height: 4, capsule: true)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .background {
                    if focused {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.black)
                            .shadow(color: Color.black.opacity(0.86), radius: 22, y: 12)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(focused ? Color.white.opacity(0.94) : Color.white.opacity(0.11), lineWidth: focused ? 2.5 : 0.8)
                }

            VStack(alignment: .leading, spacing: 3) {
                let caption = (artwork?.title.isEmpty == false)
                    ? "\(episode.name) · \(artwork!.title)"
                    : episode.name
                Text(caption)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(focused ? Color.white : TVTheme.primaryText.opacity(0.92))
                    .lineLimit(1)

                HStack(spacing: 8) {
                    if let mins = artwork?.runtimeMinutes, mins > 0 {
                        Text("\(mins) 分钟")
                        Text("·").opacity(0.45)
                    }
                    if let watchState {
                        if watchState.isWatched {
                            Text("已看").foregroundStyle(TVTheme.accent)
                        } else if watchState.isInProgress {
                            Text("已看 \(Int((watchState.progressFraction * 100).rounded()))%")
                                .foregroundStyle(TVTheme.accent)
                        }
                    } else {
                        Text("未看")
                    }
                }
                .font(.system(size: 18, weight: .regular).monospacedDigit())
                .foregroundStyle(focused ? Color.white.opacity(0.76) : TVTheme.secondaryText)
            }
            .frame(width: 376, alignment: .leading)
        }
        .scaleEffect(focused && !reduceMotion ? 1.05 : 1.0)
        .zIndex(focused ? 1 : 0)
        .animation(.spring(response: 0.22, dampingFraction: 0.82), value: focused)
    }
}
