import SwiftUI

private struct BrowseRequest: Equatable {
    let selection: CatalogSelection
    let attempt: Int
}

private enum BrowsePicker: Identifiable {
    case facet(CatalogFacet)
    case order

    var id: String {
        switch self {
        case .facet(let facet): facet.rawValue
        case .order: "order"
        }
    }
}

@MainActor
private final class OnlineBrowseMemoryCache {
    static let shared = OnlineBrowseMemoryCache()
    struct Snapshot {
        let titles: [CatalogTitle]
        let options: [CatalogFacet: [FilterOption]]
        let hasNextPage: Bool
    }
    private var pages: [Channel: Snapshot] = [:]

    func snapshot(for channel: Channel) -> Snapshot? { pages[channel] }
    func store(_ snapshot: Snapshot, for channel: Channel) { pages[channel] = snapshot }
}

struct BrowseScreen: View {
    let channel: Channel
    private let catalog = KekeCatalog.shared

    @State private var selection = CatalogSelection()
    @State private var titles: [CatalogTitle]
    @State private var options: [CatalogFacet: [FilterOption]]
    @State private var chooser: BrowsePicker?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var loadedPage: Int
    @State private var hasNextPage: Bool

    init(channel: Channel) {
        self.channel = channel
        if let cached = OnlineBrowseMemoryCache.shared.snapshot(for: channel) {
            _titles = State(initialValue: cached.titles)
            _options = State(initialValue: cached.options)
            _loadedPage = State(initialValue: 1)
            _hasNextPage = State(initialValue: cached.hasNextPage)
        } else {
            _titles = State(initialValue: [])
            _options = State(initialValue: [:])
            _loadedPage = State(initialValue: 0)
            _hasNextPage = State(initialValue: false)
        }
    }

    private var request: BrowseRequest { BrowseRequest(selection: selection, attempt: attempt) }
    private var isLoading: Bool { loadedPage < selection.page && failure == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                ForEach(CatalogFacet.allCases) { facet in
                    let choices = options[facet] ?? []
                    let selected = choices.first { $0.value == selection.filters[facet] }?.label
                    if !choices.isEmpty || loadedPage == 0 {
                        Button {
                            chooser = .facet(facet)
                        } label: {
                            HStack(spacing: 8) {
                                Text(facet.title)
                                    .opacity(selected == nil ? 0.72 : 0.85)
                                Text(selected ?? "全部")
                                    .fontWeight(.semibold)
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.bold))
                            }
                        }
                        .buttonStyle(TVPillStyle(selected: selected != nil, compact: true))
                        .disabled(choices.isEmpty)
                        .accessibilityIdentifier("filter-\(facet.rawValue)")
                    }
                }
                if !selection.filters.isEmpty {
                    Button {
                        updateCatalog(filters: [:], order: selection.order)
                    } label: {
                        Label("清空", systemImage: "xmark")
                    }
                    .buttonStyle(TVPillStyle(compact: true))
                }
                Spacer(minLength: 20)
                Button {
                    chooser = .order
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.caption.weight(.semibold))
                        Text(selection.order.title)
                            .fontWeight(.semibold)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                    }
                }
                .buttonStyle(TVPillStyle(selected: selection.order != .popular, compact: true))
                .accessibilityIdentifier("catalog-sort")
            }
            .padding(.horizontal, 14)
            .frame(height: 66)
            .focusEffectDisabled()
            .padding(.top, 4)
            .zIndex(1)

            Group {
                if !titles.isEmpty {
                    PosterGrid(titles: titles, titleLines: 2, loadMore: requestNextPage, loadedPage: loadedPage,
                               isLoading: isLoading, retry: failure == nil ? nil : retryPage)
                        .id(CatalogSelection(filters: selection.filters, order: selection.order))
                } else if let failure {
                    ScreenMessage(symbol: "exclamationmark.circle", message: failure, retry: retryPage)
                } else if !isLoading {
                    ScreenMessage(symbol: "film", message: "没有符合条件的影片，可尝试调整上方筛选")
                } else {
                    PosterSkeletonGrid(columnCount: 6)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }
        .padding(.horizontal, TVTheme.pageInset)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .fullScreenCover(item: $chooser) { picker in
            switch picker {
            case .facet(let facet):
                FilterScreen(title: facet.title, options: [.all] + (options[facet] ?? []),
                             current: selection.filters[facet] ?? "") { value in
                    var filters = selection.filters
                    filters[facet] = value.isEmpty ? nil : value
                    updateCatalog(filters: filters, order: selection.order)
                }
            case .order:
                FilterScreen(title: "排序方式", options: channel.catalogOrders.map { FilterOption(value: $0.rawValue, label: $0.title) },
                             current: selection.order.rawValue) { value in
                    if let order = CatalogOrder(rawValue: value) {
                        updateCatalog(filters: selection.filters, order: order)
                    }
                }
            }
        }
        .task(id: request) { [request] in
            await load(request)
        }
    }

    /// 筛选或排序变化后，按新条件从第一批开始。
    private func updateCatalog(filters: [CatalogFacet: String], order: CatalogOrder) {
        guard filters != selection.filters || order != selection.order else { return }
        selection = CatalogSelection(filters: filters, order: order)
        titles = []
        loadedPage = 0
        hasNextPage = false
        failure = nil
        attempt += 1
    }

    /// 当前一批尚未加载或等待用户重试时，不再请求下一批。
    private func requestNextPage() {
        guard hasNextPage, loadedPage == selection.page, failure == nil else { return }
        selection.page += 1
    }

    private func retryPage() {
        failure = nil
        attempt += 1
    }

    /// 把新影片接在原列表后面，过期响应不能改写新的筛选结果。
    private func load(_ pending: BrowseRequest) async {
        guard isLoading, pending == request else { return }
        do {
            let page = try await catalog.browse(channel, selection: pending.selection)
            guard !Task.isCancelled, pending == request else { return }
            if pending.selection.page == 1 {
                options = page.filters
            }
            var seen = Set(titles.map(\.id))
            titles.append(contentsOf: page.titles.filter { seen.insert($0.id).inserted })
            hasNextPage = page.hasNext
            loadedPage = pending.selection.page
            if pending.selection.page == 1 && pending.selection.filters.isEmpty && pending.selection.order == .popular && !titles.isEmpty {
                OnlineBrowseMemoryCache.shared.store(
                    OnlineBrowseMemoryCache.Snapshot(titles: titles, options: options, hasNextPage: hasNextPage),
                    for: channel
                )
            }
            if titles.isEmpty { requestNextPage() }
        } catch {
            guard !Task.isCancelled, pending == request else { return }
            failure = error.localizedDescription
        }
    }
}

/// 轻量化暗室选单弹层：按选项数量自适应高度，遥控器焦点默认落于当前选中项。
private struct FilterScreen: View {
    let title: String
    let options: [FilterOption]
    let current: String
    let select: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedOption: String?

    var body: some View {
        let columnCount = min(5, max(1, options.count))
        let rows = max(1, (options.count + columnCount - 1) / columnCount)
        let visibleRows = min(rows, 7)
        let scrollHeight = CGFloat(visibleRows) * 68 + CGFloat(max(0, visibleRows - 1)) * 18 + 36
        ZStack {
            TVCanvasBackground()
            VStack(alignment: .leading, spacing: 26) {
                Text(title)
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(TVTheme.primaryText)
                    .accessibilityAddTraits(.isHeader)

                ScrollView {
                    let columns = Array(repeating: GridItem(.flexible(), spacing: 18), count: columnCount)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                        ForEach(options) { option in
                            let isCurrent = option.value == current
                            Button {
                                select(option.value)
                                dismiss()
                            } label: {
                                HStack(spacing: 8) {
                                    if isCurrent {
                                        Image(systemName: "checkmark").font(.system(size: 19, weight: .bold))
                                    }
                                    Text(option.label).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(TVPillStyle(selected: isCurrent))
                            .focusEffectDisabled()
                            .focused($focusedOption, equals: option.value)
                            .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        }
                    }
                    .padding(16)
                }
                .scrollDisabled(rows <= 7)
                .frame(height: scrollHeight)
                .focusSection()
            }
            .padding(42)
            .frame(maxWidth: 1360)
            .background(TVTheme.panel, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 32, style: .continuous)
                    .strokeBorder(TVTheme.outline, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.6), radius: 40, y: 20)
        }
        .defaultFocus($focusedOption, current)
    }
}

/// 专为 Siri Remote 优化的 6×6 极简暗室搜索页：
/// 左侧无多余外框的悬浮键盘（最大横向仅 5 步，单手拇指极速打字与跨栏）；
/// 右侧默认展示「大家常看」与热播海报，输入时切为轻盈无框联想列表，避免黑屏空洞。
struct SearchScreen: View {
    let recentHistory: [PlaybackHistoryEntry]

    private enum Keyboard {
        case letters, chinese
    }

    private struct Request: Equatable {
        let query: String
        let attempt: Int
    }

    @State private var keyboard = Keyboard.letters
    @State private var text = ""
    @State private var syllable = ""
    @State private var candidatePage = 0
    @State private var request: Request?
    @State private var titles: [CatalogTitle]?
    @State private var englishOnly = false
    @State private var trending: [CatalogTitle] = []
    @State private var suggestions: [String] = []
    @State private var failure: String?
    @State private var showsSystemKeyboard = false
    @FocusState private var focusedLetter: String?
    @FocusState private var focusedCandidate: Int?

    /// 6×6 经典电视遥控器紧凑矩阵：减少方向键左右往返步数，也便于快速向右进入联想与结果区。
    private let keyRows = ["ABCDEF", "GHIJKL", "MNOPQR", "STUVWX", "YZ1234", "567890"]

    private var query: String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }

    private var draft: SearchDraft { SearchDraft(text: query, syllable: syllable) }
    private var hasDraft: Bool { !text.isEmpty || !syllable.isEmpty }
    private var englishResultCount: Int { (titles ?? []).filter(\.isEnglishEdition).count }
    private var visibleTitles: [CatalogTitle] {
        let all = titles ?? []
        return englishOnly ? all.filter(\.isEnglishEdition) : all
    }

    var body: some View {
        HStack(alignment: .top, spacing: 48) {
            // 左侧：大屏易读的悬浮遥控器输入台
            VStack(alignment: .leading, spacing: 18) {
                searchDisplayField
                modeStrip
                candidateStrip
                keypadGrid
                actionStrip
            }
            .frame(width: 620, alignment: .topLeading)
            .focusSection()
            .defaultFocus($focusedLetter, "A")

            // 右侧：开阔的发现与结果舞台
            VStack(alignment: .leading, spacing: 28) {
                rightStageHeader
                    .zIndex(1)
                rightStageBody
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .focusSection()
        }
        .padding(.horizontal, TVTheme.pageInset)
        .padding(.top, 14)
        .padding(.bottom, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onExitCommand(perform: request != nil ? { request = nil; titles = nil; englishOnly = false; failure = nil } : nil)
        .fullScreenCover(isPresented: $showsSystemKeyboard) {
            SystemSearchInput(initialText: text) { entered in
                text = entered
                syllable = ""
                submit(query)
            }
        }
        .task(id: request) {
            if let request { await search(request) }
        }
        .task(id: draft) {
            await updateSuggestions(draft, online: true)
        }
        .task {
            async let indexPrep: Void = KekeCatalog.shared.prepareSearchIndex()
            async let hot = KekeCatalog.shared.hotTitlesForSearch()
            let (_, loadedHot) = await (indexPrep, hot)
            if !Task.isCancelled {
                if !loadedHot.isEmpty { trending = loadedHot }
                await updateSuggestions(draft, online: false)
            }
        }
        .onChange(of: draft) { _, updated in
            if updated.text != request?.query || !updated.syllable.isEmpty { request = nil }
        }
    }

    private var searchDisplayField: some View {
        HStack(spacing: 16) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(hasDraft ? TVTheme.accent : TVTheme.secondaryText)
                .accessibilityHidden(true)

            if !hasDraft {
                Text(keyboard == .chinese ? "拼出拼音选汉字找片" : "输入片名首字母或关键词")
                    .font(.system(size: 27, weight: .regular))
                    .foregroundStyle(TVTheme.secondaryText)
                    .lineLimit(1)
            } else {
                HStack(spacing: 12) {
                    if !text.isEmpty {
                        Text(text)
                            .font(.system(size: 31, weight: .semibold))
                            .foregroundStyle(TVTheme.primaryText)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    if !syllable.isEmpty {
                        Text(syllable)
                            .font(.system(size: 24, weight: .bold, design: .monospaced))
                            .foregroundStyle(TVTheme.accentInk)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                            .background(TVTheme.accent, in: Capsule(style: .continuous))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
        .frame(height: 70)
        .background(TVTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(hasDraft ? TVTheme.accent.opacity(0.75) : TVTheme.outlineStrong,
                              lineWidth: hasDraft ? 2 : 1)
        }
        .accessibilityIdentifier("search-input")
    }

    private var modeStrip: some View {
        HStack(spacing: 14) {
            modePill("首字母", mode: .letters)
            modePill("中文拼音", mode: .chinese)
            Spacer(minLength: 8)
            Button {
                showsSystemKeyboard = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 22, weight: .medium))
                    Text("系统输入")
                }
            }
            .buttonStyle(TVPillStyle(compact: true))
            .focusEffectDisabled()
        }
        .focusSection()
    }

    private func modePill(_ title: String, mode: Keyboard) -> some View {
        Button {
            selectKeyboard(mode)
        } label: {
            Text(title)
        }
        .buttonStyle(TVPillStyle(selected: keyboard == mode, compact: true))
        .focusEffectDisabled()
        .accessibilityAddTraits(keyboard == mode ? .isSelected : [])
    }

    private var candidateStrip: some View {
        let all = PinyinCharacters.candidates(for: syllable)
        let start = min(candidatePage * 6, max(0, all.count - 1))
        let visible = Array(all.dropFirst(start).prefix(6))
        return HStack(spacing: 10) {
            if keyboard == .chinese {
                if all.isEmpty {
                    Text(syllable.isEmpty ? "点下方字母拼出拼音，选字前也会自动联想片名" : "未找到匹配汉字，可退格修改拼音")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(TVTheme.secondaryText)
                        .lineLimit(1)
                } else {
                    ForEach(visible.indices, id: \.self) { index in
                        keyButton(String(visible[index]), accentRest: true, fixedWidth: 70) {
                            if text.count < 80 { text.append(visible[index]) }
                            syllable = ""
                            focusedLetter = "A"
                        }
                        .focused($focusedCandidate, equals: index)
                    }
                    Spacer(minLength: 4)
                    keyButton("上一组", symbol: "chevron.left", fixedWidth: 62) {
                        candidatePage -= 1
                        focusedCandidate = 0
                    }
                    .disabled(candidatePage == 0)
                    keyButton("下一组", symbol: "chevron.right", fixedWidth: 62) {
                        candidatePage += 1
                        focusedCandidate = 0
                    }
                    .disabled(start + 6 >= all.count)
                }
            } else {
                Text("例：输入 cjfx 联想《超级飞侠》，按右直达片名")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(TVTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(height: keyboard == .chinese ? 60 : 36, alignment: .leading)
        .focusSection()
    }

    private var keypadGrid: some View {
        VStack(spacing: 11) {
            ForEach(keyRows, id: \.self) { row in
                HStack(spacing: 11) {
                    ForEach(Array(row), id: \.self) { ch in
                        let key = String(ch)
                        let isDigit = ch.isNumber
                        keyButton(key) {
                            if isDigit {
                                if syllable.isEmpty { add(key, asText: true) }
                            } else {
                                add(key.lowercased())
                            }
                        }
                        .focused($focusedLetter, equals: key)
                        .accessibilityIdentifier("search-key-\(key)")
                    }
                }
            }
        }
        .focusSection()
    }

    private var actionStrip: some View {
        HStack(spacing: 11) {
            Button {
                if syllable.isEmpty { add(" ", asText: true) }
            } label: {
                SearchActionKey(title: "空格", symbol: "space", width: 132)
            }
            .buttonStyle(UnstyledButtonStyle())
            .focusEffectDisabled()
            .disabled(!syllable.isEmpty)
            .accessibilityLabel("空格")

            Button {
                deleteCharacter()
            } label: {
                SearchActionKey(title: "退格", symbol: "delete.left", width: 132)
            }
            .buttonStyle(UnstyledButtonStyle())
            .focusEffectDisabled()
            .disabled(!hasDraft)
            .accessibilityIdentifier("search-delete")

            Button {
                text = ""
                syllable = ""
                request = nil
                titles = nil
                englishOnly = false
                failure = nil
            } label: {
                SearchActionKey(title: "清空", symbol: "xmark", width: 126)
            }
            .buttonStyle(UnstyledButtonStyle())
            .focusEffectDisabled()
            .disabled(!hasDraft)

            Button {
                submit(query)
            } label: {
                SearchActionKey(
                    title: "搜索",
                    symbol: "magnifyingglass",
                    primary: !query.isEmpty && syllable.isEmpty
                )
            }
            .buttonStyle(UnstyledButtonStyle())
            .focusEffectDisabled()
            .disabled(query.isEmpty || !syllable.isEmpty)
            .accessibilityIdentifier("search-submit")
        }
        .focusSection()
    }

    @ViewBuilder
    private var rightStageHeader: some View {
        if let activeRequest = request {
            HStack(alignment: .center, spacing: 16) {
                Text("「\(activeRequest.query)」")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(TVTheme.primaryText)
                    .lineLimit(1)
                if let titles {
                    Text("共 \(visibleTitles.count) 部")
                        .font(.system(size: 22, weight: .medium).monospacedDigit())
                        .foregroundStyle(TVTheme.secondaryText)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(TVTheme.surface, in: Capsule(style: .continuous))
                    if englishResultCount > 0 && englishResultCount < titles.count {
                        Button {
                            englishOnly.toggle()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: englishOnly ? "checkmark.circle.fill" : "globe")
                                    .font(.system(size: 21, weight: .semibold))
                                Text("仅看英文 \(englishResultCount)")
                            }
                        }
                        .buttonStyle(TVPillStyle(selected: englishOnly, compact: true))
                        .focusEffectDisabled()
                        .accessibilityIdentifier("search-english-only")
                    }
                }
                Spacer()
                Button {
                    request = nil
                    titles = nil
                    englishOnly = false
                    failure = nil
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 21, weight: .semibold))
                        Text("返回推荐")
                    }
                }
                .buttonStyle(TVPillStyle(compact: true))
                .focusEffectDisabled()
            }
            .padding(.horizontal, 14)
            .focusSection()
        } else {
            VStack(alignment: .leading, spacing: 14) {
                Text("大家常看")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(TVTheme.primaryText.opacity(0.92))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 14) {
                    ForEach(SearchShortcut.favorites) { favorite in
                        Button(favorite.label) { choose(favorite.title) }
                            .accessibilityIdentifier("quick-search-\(favorite.label)")
                    }
                    Spacer(minLength: 0)
                }
                .buttonStyle(TVPillStyle(compact: true))
                .focusEffectDisabled()
            }
            .padding(.horizontal, 14)
            .focusSection()
        }
    }

    @ViewBuilder
    private var rightStageBody: some View {
        if request == nil {
            if hasDraft && !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text("片名联想")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(TVTheme.primaryText.opacity(0.92))
                        .padding(.horizontal, 14)
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 8) {
                        ForEach(suggestions, id: \.self) { name in
                            Button {
                                choose(name)
                            } label: {
                                SearchSuggestionRow(title: name)
                            }
                            .buttonStyle(UnstyledButtonStyle())
                            .focusEffectDisabled()
                            .accessibilityIdentifier("search-suggestion-\(name)")
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .focusSection()
            } else if hasDraft && !query.isEmpty && syllable.isEmpty {
                VStack(alignment: .leading, spacing: 20) {
                    Text("直接在线搜索")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(TVTheme.primaryText.opacity(0.92))
                    Button {
                        submit(query)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 24, weight: .bold))
                            Text("搜索「\(query)」")
                        }
                    }
                    .buttonStyle(TVPillStyle(primary: true))
                    .focusEffectDisabled()
                    Text("未在本地片名库找到联想词，可直接发起在线检索。")
                        .font(.system(size: 23))
                        .foregroundStyle(TVTheme.secondaryText)
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .focusSection()
            } else {
                let discoveryTitles = !recentHistory.isEmpty && trending.isEmpty
                    ? recentHistory.map(\.title)
                    : trending
                if !discoveryTitles.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(trending.isEmpty ? "最近观看" : "热门发现")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(TVTheme.primaryText.opacity(0.92))
                            .padding(.horizontal, 14)
                            .accessibilityAddTraits(.isHeader)
                        PosterGrid(titles: discoveryTitles, columnCount: 4, titleLines: 2)
                    }
                } else if !suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("热门联想")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(TVTheme.primaryText.opacity(0.92))
                            .padding(.horizontal, 14)
                        VStack(spacing: 8) {
                            ForEach(suggestions, id: \.self) { name in
                                Button {
                                    choose(name)
                                } label: {
                                    SearchSuggestionRow(title: name)
                                }
                                .buttonStyle(UnstyledButtonStyle())
                                .focusEffectDisabled()
                                .accessibilityIdentifier("search-suggestion-\(name)")
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                    .focusSection()
                }
            }
        } else if let failure {
            ScreenMessage(symbol: "exclamationmark.circle", message: failure) { submit(request?.query ?? "") }
        } else if let titles {
            if titles.isEmpty {
                let message = TitleSearchIndex.isRomanized(request?.query ?? "")
                    ? "没有找到匹配项，可切换到「中文拼音」或「系统输入」再试"
                    : "没有找到匹配项，试试其他关键词"
                ScreenMessage(symbol: "magnifyingglass", message: message)
            } else {
                PosterGrid(titles: visibleTitles, columnCount: 4, titleLines: 2)
                    .id(englishOnly)
            }
        } else {
            PosterSkeletonGrid(columnCount: 4)
        }
    }

    private func keyButton(_ title: String, symbol: String? = nil, accentRest: Bool = false, fixedWidth: CGFloat? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SearchKey(title: title, symbol: symbol, accentRest: accentRest, fixedWidth: fixedWidth)
        }
        .buttonStyle(UnstyledButtonStyle())
        .focusEffectDisabled()
        .accessibilityLabel(title)
    }

    private func selectKeyboard(_ next: Keyboard) {
        keyboard = next
        syllable = ""
        candidatePage = 0
        focusedLetter = "A"
    }

    private func add(_ character: String, asText: Bool = false) {
        if keyboard == .chinese && !asText {
            guard syllable.count < 6 else { return }
            syllable += character
            candidatePage = 0
        } else if text.count < 80 {
            text += character
        }
    }

    private func deleteCharacter() {
        if !syllable.isEmpty {
            syllable.removeLast()
            candidatePage = 0
        } else if !text.isEmpty {
            text.removeLast()
        }
    }

    private func submit(_ query: String) {
        guard !query.isEmpty else { return }
        titles = nil
        englishOnly = false
        failure = nil
        request = Request(query: query, attempt: (request?.attempt ?? 0) + 1)
    }

    private func choose(_ name: String) {
        text = name
        syllable = ""
        submit(query)
    }

    private func updateSuggestions(_ input: SearchDraft, online: Bool) async {
        let catalog = KekeCatalog.shared
        let local = await catalog.suggestions(input)
        guard !Task.isCancelled, draft == input, request == nil else { return }
        suggestions = online ? local : TitleSearchIndex.mergeSuggestions(suggestions, local)
        guard online, input.remoteQuery != nil, local.count < 6 else { return }
        do {
            try await Task.sleep(for: .milliseconds(450))
            guard draft == input, request == nil else { return }
            let remote = await catalog.onlineSuggestions(input)
            guard !Task.isCancelled, draft == input, request == nil else { return }
            suggestions = TitleSearchIndex.mergeSuggestions(suggestions, remote)
        } catch {
            return
        }
    }

    private func search(_ current: Request) async {
        let catalog = KekeCatalog.shared
        let known = await catalog.indexedMatches(current.query)
        guard !Task.isCancelled, request == current else { return }
        if !known.isEmpty { titles = known }
        do {
            let matches = try await catalog.search(current.query)
            guard !Task.isCancelled, request == current else { return }
            titles = matches
        } catch {
            guard !Task.isCancelled, request == current else { return }
            failure = error.localizedDescription
        }
    }
}

/// 轻盈无框联想行：未聚焦时干净无杂框，遥控器落焦时柔和亮起琥珀金胶囊。
private struct SearchSuggestionRow: View {
    let title: String
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 23, weight: .semibold))
                .foregroundStyle(focused ? TVTheme.accentInk : TVTheme.mutedText)
            Text(title)
                .font(.system(size: 28, weight: focused ? .bold : .medium))
                .foregroundStyle(focused ? TVTheme.accentInk : TVTheme.primaryText)
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.left")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(focused ? TVTheme.accentInk.opacity(0.75) : TVTheme.mutedText.opacity(0.5))
        }
        .padding(.horizontal, 24)
        .frame(height: 64)
        .background(focused ? TVTheme.accent : Color.white.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: focused ? TVTheme.accent.opacity(0.28) : .clear, radius: 14, y: 5)
        .scaleEffect(focused && !reduceMotion ? 1.015 : 1.0)
        .animation(.spring(response: 0.2, dampingFraction: 0.84), value: focused)
    }
}

/// 与 6×6 键盘视觉统一的圆角功能键（空格 / 退格 / 清空 / 搜索）。
private struct SearchActionKey: View {
    let title: String
    let symbol: String
    var width: CGFloat? = nil
    var primary = false
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let filled = focused || primary
        let bg: Color = focused
            ? TVTheme.accent
            : (primary ? TVTheme.accent.opacity(0.92) : Color.white.opacity(0.065))
        let fg: Color = filled ? TVTheme.accentInk : TVTheme.primaryText

        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
            Text(title)
                .font(.system(size: 25, weight: filled ? .bold : .medium))
                .lineLimit(1)
        }
        .foregroundStyle(fg)
        .frame(width: width, height: 62)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .background(bg, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .shadow(color: focused ? TVTheme.accent.opacity(0.36) : .clear, radius: 14, y: 5)
        .scaleEffect(focused && !reduceMotion ? 1.04 : 1.0)
        .zIndex(focused ? 1 : 0)
        .animation(.spring(response: 0.18, dampingFraction: 0.8), value: focused)
        .opacity(enabled ? 1 : 0.32)
    }
}

/// 由标签自行绘制焦点，避免 tvOS 给控件额外加上底板。
struct UnstyledButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// 极简无边框键帽：常规态轻透悬浮，遥控器落焦时醒目亮起暖琥珀金 + 微弹手感。
private struct SearchKey: View {
    let title: String
    let symbol: String?
    var accentRest = false
    var fixedWidth: CGFloat? = nil
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol)
            } else {
                Text(title)
            }
        }
        .font(.system(size: 27, weight: focused ? .bold : .medium))
        .foregroundStyle(focused ? TVTheme.accentInk : (accentRest ? TVTheme.accent : TVTheme.primaryText))
        .frame(width: fixedWidth, height: fixedWidth != nil ? 56 : 60)
        .frame(maxWidth: fixedWidth == nil ? .infinity : nil)
        .background(
            focused ? TVTheme.accent : (accentRest ? TVTheme.accentSoft : Color.white.opacity(0.052)),
            in: RoundedRectangle(cornerRadius: 15, style: .continuous)
        )
        .shadow(color: focused ? TVTheme.accent.opacity(0.36) : .clear, radius: 14, y: 5)
        .scaleEffect(focused && !reduceMotion ? 1.07 : 1.0)
        .zIndex(focused ? 1 : 0)
        .animation(.spring(response: 0.18, dampingFraction: 0.8), value: focused)
        .opacity(enabled ? 1 : 0.3)
    }
}

private struct SystemSearchInput: View {
    @Environment(\.dismiss) private var dismiss
    @State var initialText: String
    let search: (String) -> Void

    var body: some View {
        ZStack {
            TVCanvasBackground()
            VStack(alignment: .leading, spacing: 28) {
                Text("系统键盘搜索")
                    .font(TVTheme.pageTitle)
                    .foregroundStyle(TVTheme.primaryText)
                TextField("输入片名、演员或题材", text: $initialText)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .onSubmit(performSearch)
                HStack(spacing: 18) {
                    Button("搜索", action: performSearch)
                        .buttonStyle(TVPillStyle(primary: true))
                        .focusEffectDisabled()
                    Button("取消") { dismiss() }
                        .buttonStyle(TVPillStyle())
                        .focusEffectDisabled()
                }
            }
            .padding(56)
            .frame(maxWidth: 960, alignment: .leading)
            .background(TVTheme.panel, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 32, style: .continuous)
                    .strokeBorder(TVTheme.outline, lineWidth: 1)
            }
        }
        .onExitCommand { dismiss() }
    }

    private func performSearch() {
        search(initialText)
        dismiss()
    }
}

private struct PosterSkeletonGrid: View {
    let columnCount: Int

    var body: some View {
        ScrollView {
            let columns = Array(repeating: GridItem(.flexible(minimum: 150), spacing: 26, alignment: .top), count: columnCount)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 32) {
                ForEach(0..<(columnCount * 2), id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 11) {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(TVTheme.surface)
                            .aspectRatio(2.0 / 3, contentMode: .fit)
                            .overlay {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(TVTheme.outline, lineWidth: 1)
                            }
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(TVTheme.surface)
                            .frame(width: 120, height: 18)
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(TVTheme.surface.opacity(0.65))
                            .frame(width: 72, height: 14)
                    }
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 14)
        }
        .scrollDisabled(true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityLabel("正在载入影片")
    }
}

private struct PosterGrid: View {
    let titles: [CatalogTitle]
    var columnCount = 6
    var titleLines = 1
    var loadMore: (() -> Void)?
    var loadedPage: Int?
    var isLoading = false
    var retry: (() -> Void)?
    @FocusState private var focusedPoster: Int?
    @State private var lastPoster: Int?
    @State private var viewport = Viewport()

    private struct Viewport: Equatable {
        var scrolled = false
        var nearEnd = false
    }

    var body: some View {
        let isCatalog = loadMore != nil
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 22) {
                    let cardSpacing: CGFloat = columnCount <= 4 ? 22 : 26
                    let columns = Array(repeating: GridItem(.flexible(minimum: 150), spacing: cardSpacing, alignment: .top), count: columnCount)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 32) {
                        ForEach(titles) { title in
                            NavigationLink(value: title) {
                                PosterCard(title: title, titleLines: titleLines, titleSize: columnCount <= 4 ? 24 : 26)
                            }
                            .buttonStyle(UnstyledButtonStyle())
                            .focusEffectDisabled()
                            .focused($focusedPoster, equals: title.id)
                            .accessibilityIdentifier("title-\(title.id)")
                        }
                    }
                    .padding(.top, 14)
                    .padding(.bottom, 44)
                    .padding(.horizontal, 14)
                    .onGeometryChange(for: Viewport.self) { geometry in
                        guard isCatalog, let viewport = geometry.bounds(of: .named("poster-scroll")) else {
                            return Viewport()
                        }
                        return Viewport(scrolled: viewport.minY > 24,
                                        nearEnd: geometry.size.height - viewport.maxY < viewport.height)
                    } action: { position in
                        viewport = position
                    }
                    if let retry {
                        Button("加载失败，点击重试", action: retry)
                            .buttonStyle(TVPillStyle())
                            .focusEffectDisabled()
                    } else if isLoading {
                        ProgressView("正在加载更多影片")
                            .tint(TVTheme.accent)
                            .padding(.vertical, 12)
                    }
                }
                .padding(.bottom, 20)
            }
            .coordinateSpace(name: "poster-scroll")
            .onExitCommand(perform: isCatalog && viewport.scrolled ? { returnToTop(scroll) } : nil)
        }
        .task(id: viewport.nearEnd ? loadedPage : nil) {
            if !Task.isCancelled && viewport.nearEnd { loadMore?() }
        }
        .onChange(of: focusedPoster) { _, id in
            if let id { lastPoster = id }
        }
    }

    /// 返回到本频道的第一张海报，已加载的影片与筛选条件仍可继续浏览。
    private func returnToTop(_ scroll: ScrollViewProxy) {
        guard let first = titles.first?.id else { return }
        lastPoster = first
        scroll.scrollTo(first, anchor: .top)
        focusedPoster = first
    }
}

private struct PosterCard: View {
    let title: CatalogTitle
    let titleLines: Int
    var titleSize: CGFloat = 26
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            PosterImage(url: title.poster)
                .overlay(alignment: .topLeading) {
                    if title.isEnglishEdition {
                        Text("英文")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(TVTheme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(TVTheme.accent.opacity(0.45), lineWidth: 1)
                            }
                            .padding(10)
                            .accessibilityLabel("英文版")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let rating = title.rating {
                        HStack(spacing: 4) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(TVTheme.accent)
                            Text(rating, format: .number.precision(.fractionLength(1)))
                                .font(.caption.monospacedDigit().weight(.bold))
                                .foregroundStyle(TVTheme.primaryText)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        }
                        .padding(10)
                        .accessibilityLabel("豆瓣评分 \(rating, specifier: "%.1f") 分，片源提供")
                    }
                }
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
                if titleLines == 1 {
                    TVMarqueeText(
                        text: title.name,
                        fontSize: titleSize,
                        weight: .semibold,
                        color: focused ? .white : UIColor(white: 0.92, alpha: 1),
                        isActive: focused
                    )
                    .frame(height: ceil(titleSize * 1.28))
                } else {
                    Text(title.name)
                        .font(.system(size: titleSize, weight: .semibold))
                        .lineLimit(titleLines, reservesSpace: true)
                        .foregroundStyle(focused ? Color.white : TVTheme.primaryText.opacity(0.92))
                }
                if !title.subtitle.isEmpty {
                    Text(title.subtitle)
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(TVTheme.secondaryText)
                        .lineLimit(1)
                }
            }
        }
        .scaleEffect(focused && !reduceMotion ? 1.055 : 1.0)
        .zIndex(focused ? 1 : 0)
        .animation(.spring(response: 0.16, dampingFraction: 0.86), value: focused)
    }
}

struct PosterImage: View {
    let url: URL?
    var fallbackTitle: String? = nil
    var fallbackYear: String? = nil

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3, contentMode: .fit)
            .overlay {
                TVArtworkImage(url: url, maxPixelSize: 440) {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color(red: 0.115, green: 0.118, blue: 0.132),
                                Color(red: 0.062, green: 0.064, blue: 0.074)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        if let fallbackTitle, !fallbackTitle.isEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: "film")
                                    .font(.system(size: 28, weight: .light))
                                    .foregroundStyle(Color.white.opacity(0.28))
                                Text(fallbackTitle)
                                    .font(.system(size: 21, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.82))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(3)
                                    .padding(.horizontal, 16)
                                if let fallbackYear, !fallbackYear.isEmpty {
                                    Text(fallbackYear)
                                        .font(.system(size: 16, weight: .medium).monospacedDigit())
                                        .foregroundStyle(Color.white.opacity(0.45))
                                }
                            }
                        } else {
                            Image(systemName: "film")
                                .font(.title2.weight(.light))
                                .foregroundStyle(Color.white.opacity(0.26))
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct ScreenMessage: View {
    let symbol: String
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: symbol)
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(TVTheme.accent.opacity(0.88))
                .accessibilityHidden(true)
            Text(message)
                .font(.callout)
                .foregroundStyle(TVTheme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 680)
            if let retry {
                Button("重试", action: retry)
                    .buttonStyle(TVPillStyle(primary: true))
                    .focusEffectDisabled()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
