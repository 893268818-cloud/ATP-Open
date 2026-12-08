import SwiftUI

@main
struct ATPTVApp: App {
    var body: some Scene {
        WindowGroup {
            ATPTVHome()
                .preferredColorScheme(.dark)
                .tint(TVTheme.accent)
        }
    }
}

enum TVTheme {
    static let background = Color(red: 0.055, green: 0.059, blue: 0.075)
    static let surface = Color(red: 0.102, green: 0.111, blue: 0.14)
    static let accent = Color(red: 0.99, green: 0.72, blue: 0.33)
    static let secondaryText = Color(red: 0.74, green: 0.75, blue: 0.79)
    static let outline = Color.white.opacity(0.13)
    static let pageInset: CGFloat = 32
    static let controlHeight: CGFloat = 54
    static let pageTitle = Font.system(size: 54, weight: .semibold)
    static let sectionTitle = Font.system(size: 34, weight: .semibold)
}

/// 固定控件尺寸，用描边和字色区分遥控器焦点与当前选项。
struct TVControlStyle: ButtonStyle {
    var selected = false
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        TVControlFace(selected: selected, primary: primary, label: configuration.label)
    }
}

private struct TVControlFace<Content: View>: View {
    let selected: Bool
    let primary: Bool
    let label: Content
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let filled = focused && primary
        label
            .font(.callout.weight(.medium))
            .foregroundStyle(filled ? .black : (focused || selected ? TVTheme.accent : .white))
            .padding(.horizontal, 18)
            .frame(minHeight: TVTheme.controlHeight)
            .background(filled ? TVTheme.accent : TVTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(focused ? TVTheme.accent : (selected ? TVTheme.accent.opacity(0.55) : TVTheme.outline),
                                  lineWidth: focused ? 3 : 1)
            }
            .opacity(enabled ? 1 : 0.42)
    }
}

private struct ATPTVHome: View {
    private enum Tab: Hashable {
        case channel(Channel)
        case search
        case history
    }

    @State private var tab = Tab.channel(.movies)
    @AppStorage("atp.tv.playbackHistory") private var historyData = Data()

    private var history: [PlaybackHistoryEntry] {
        (try? JSONDecoder().decode([PlaybackHistoryEntry].self, from: historyData)) ?? []
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $tab) {
                ForEach(Channel.allCases) { channel in
                    BrowseScreen(channel: channel)
                        .tag(Tab.channel(channel))
                        .tabItem { Text(channel.title) }
                }
                SearchScreen()
                    .tag(Tab.search)
                    .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                PlaybackHistoryScreen(entries: history)
                    .tag(Tab.history)
                    .tabItem { Label("记录", systemImage: "clock.arrow.circlepath") }
            }
            .navigationDestination(for: CatalogTitle.self) { title in
                DetailScreen(title: title, recordPlayback: recordPlayback)
            }
            .navigationDestination(for: PlaybackHistoryEntry.self) { entry in
                DetailScreen(title: entry.title, historyEpisode: entry.episode, recordPlayback: recordPlayback)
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
}

private struct PlaybackHistoryScreen: View {
    let entries: [PlaybackHistoryEntry]
    @FocusState private var highlightedEntry: String?
    @State private var lastEntry: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("播放记录").font(TVTheme.pageTitle).accessibilityAddTraits(.isHeader)
            if entries.isEmpty {
                ScreenMessage(symbol: "clock.arrow.circlepath", message: "开始播放后，剧集会出现在这里")
            } else {
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(entries) { entry in
                            NavigationLink(value: entry) {
                                HStack(spacing: 24) {
                                    PosterImage(url: entry.title.poster).frame(width: 70)
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(entry.title.name).font(.headline).lineLimit(1)
                                        Text(entry.episode.name).font(.callout).foregroundStyle(TVTheme.secondaryText)
                                    }
                                    Spacer()
                                    Text(entry.playedAt, format: .dateTime.month().day().hour().minute()
                                        .locale(Locale(identifier: "zh_Hans_CN")))
                                        .font(.caption).foregroundStyle(TVTheme.secondaryText)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(TVTheme.secondaryText)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 11)
                            }
                            .buttonStyle(TVControlStyle())
                            .focusEffectDisabled()
                            .focused($highlightedEntry, equals: entry.id)
                        }
                    }
                    .padding(12)
                }
                .focusSection()
                .defaultFocus($highlightedEntry, lastEntry ?? entries.first?.id)
            }
        }
        .padding(.horizontal, TVTheme.pageInset)
        .padding(.top, 20)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(TVTheme.background.ignoresSafeArea())
        .onChange(of: highlightedEntry) { _, entry in
            if let entry { lastEntry = entry }
        }
    }
}
