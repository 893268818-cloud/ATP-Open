import SwiftUI

struct DetailScreen: View {
    let title: CatalogTitle
    var historyEpisode: Episode? = nil
    let recordPlayback: (CatalogTitle, Episode) -> Void
    @State private var detail: CatalogDetail?
    @State private var activeLine: Int?
    @State private var playing: PlaybackRequest?
    @State private var failure: String?
    @State private var attempt = 0
    @FocusState private var historyButtonFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 30) {
                    PosterImage(url: title.poster).frame(width: 204)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(title.name).font(TVTheme.pageTitle).accessibilityAddTraits(.isHeader)
                        let facts = metadata
                        if !facts.isEmpty {
                            Text(facts.joined(separator: " · "))
                                .font(.callout).foregroundStyle(TVTheme.secondaryText)
                        }
                        if let rating = title.rating {
                            Label("豆瓣 \(rating, specifier: "%.1f")", systemImage: "star.fill")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(TVTheme.accent)
                                .accessibilityHint("评分由片源提供")
                        }
                        if let synopsis = detail?.synopsis, !synopsis.isEmpty {
                            Text(synopsis)
                                .font(.body)
                                .foregroundStyle(TVTheme.secondaryText)
                                .lineSpacing(4)
                                .lineLimit(5)
                        }
                    }
                    .frame(maxWidth: 1120, alignment: .leading)
                }
                if let failure {
                    ScreenMessage(symbol: "exclamationmark.circle", message: failure) { attempt += 1 }
                } else if let detail {
                    if let historyEpisode {
                        if let episode = detail.episode(from: historyEpisode) {
                            Button {
                                playing = detail.playbackRequest(for: episode, manualLineID: nil)
                            } label: {
                                Label("播放上次观看的 \(episode.name)", systemImage: "play.fill")
                            }
                            .buttonStyle(TVControlStyle(primary: true))
                            .focusEffectDisabled()
                            .focused($historyButtonFocused)
                            .accessibilityIdentifier("play-history-episode")
                        } else {
                            Text("上次观看的 \(historyEpisode.name) 已从片源移除")
                                .foregroundStyle(TVTheme.secondaryText)
                        }
                    }
                    episodePicker(detail)
                } else {
                    ProgressView("正在载入线路和剧集").padding(.vertical, 30)
                }
            }
            .padding(.horizontal, TVTheme.pageInset)
            .padding(.vertical, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultFocus($historyButtonFocused, true)
        .background(TVTheme.background.ignoresSafeArea())
        .fullScreenCover(item: $playing) { request in
            PlaybackScreen(title: title.name, request: request) {
                recordPlayback(title, request.episode)
            }
        }
        .task(id: attempt) {
            await load()
        }
    }

    private var metadata: [String] {
        let parts = title.subtitle.split { "/，,·".contains($0) }
        var seen = Set<String>()
        return ((detail?.tags ?? []) + parts.map(String.init))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    @ViewBuilder
    private func episodePicker(_ detail: CatalogDetail) -> some View {
        if let line = detail.lines.first(where: { $0.id == activeLine }) ?? detail.lines.first {
            if detail.lines.count > 1 {
                linePicker(detail)
            }
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text("选集").font(TVTheme.sectionTitle).accessibilityAddTraits(.isHeader)
                Text("\(line.episodes.count) 集可选")
                    .font(.caption.monospacedDigit()).foregroundStyle(TVTheme.secondaryText)
            }
            let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 6)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(line.episodes) { episode in
                    Button {
                        playing = detail.playbackRequest(for: episode, manualLineID: activeLine)
                    } label: {
                        Text(episode.name)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(TVControlStyle(primary: true))
                    .focusEffectDisabled()
                    .accessibilityHint("播放这一集")
                    .accessibilityIdentifier("episode-\(episode.id.lastPathComponent)")
                }
            }
            .focusSection()
        } else {
            ScreenMessage(symbol: "film", message: "片源暂未提供可选剧集")
        }
    }

    /// 线路按固定列数排列，最多占两行，较长列表仍可用遥控器上下浏览。
    private func linePicker(_ detail: CatalogDetail) -> some View {
        let columnCount = 6
        let spacing: CGFloat = 12
        let columns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: columnCount)
        let visibleRows = detail.lines.count + 1 > columnCount ? 2 : 1
        let height = CGFloat(visibleRows) * TVTheme.controlHeight + CGFloat(visibleRows - 1) * spacing
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text("播放线路").font(TVTheme.sectionTitle).accessibilityAddTraits(.isHeader)
                if detail.lines.count + 1 > 2 * columnCount {
                    Text("共 \(detail.lines.count) 条线路")
                        .font(.caption.monospacedDigit()).foregroundStyle(TVTheme.secondaryText)
                }
            }
            ScrollView {
                LazyVGrid(columns: columns, spacing: spacing) {
                    lineButton("自动选线", id: nil)
                    ForEach(detail.lines) { choice in
                        lineButton(choice.name, id: choice.id)
                    }
                }
            }
            .scrollDisabled(detail.lines.count + 1 <= 2 * columnCount)
            .frame(height: height)
            .focusSection()
        }
    }

    /// 单独显示焦点和正在使用的线路，按钮位置与大小保持一致。
    private func lineButton(_ name: String, id: Int?) -> some View {
        let selected = id == activeLine
        return Button {
            activeLine = id
        } label: {
            HStack(spacing: 8) {
                if selected {
                    Image(systemName: "checkmark").accessibilityHidden(true)
                }
                Text(name).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(TVControlStyle(selected: selected))
        .focusEffectDisabled()
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id.map { "line-\($0)" } ?? "line-automatic")
    }

    private func load() async {
        failure = nil
        do {
            let loaded = try await KekeCatalog.shared.detail(title)
            guard !Task.isCancelled else { return }
            detail = loaded
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
    }
}
