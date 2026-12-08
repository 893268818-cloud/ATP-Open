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

struct BrowseScreen: View {
    let channel: Channel
    private let catalog = KekeCatalog.shared

    @State private var selection = CatalogSelection()
    @State private var titles: [CatalogTitle] = []
    @State private var options: [CatalogFacet: [FilterOption]] = [:]
    @State private var chooser: BrowsePicker?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var loadedPage = 0
    @State private var hasNextPage = false

    private var request: BrowseRequest { BrowseRequest(selection: selection, attempt: attempt) }
    private var isLoading: Bool { loadedPage < selection.page && failure == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(channel.title).font(TVTheme.pageTitle).accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                ForEach(CatalogFacet.allCases) { facet in
                    let choices = options[facet] ?? []
                    let selected = choices.first { $0.value == selection.filters[facet] }?.label
                    Button {
                        chooser = .facet(facet)
                    } label: {
                        HStack(spacing: 9) {
                            Text(facet.title)
                                .foregroundStyle(TVTheme.secondaryText)
                                .fixedSize(horizontal: true, vertical: false)
                            Text(selected ?? (loadedPage > 0 && choices.isEmpty ? "不可用" : "全部"))
                                .fontWeight(.semibold)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.bold))
                                .fixedSize()
                        }
                        .frame(width: facet == .region ? 294 : 202, alignment: .leading)
                    }
                    .buttonStyle(TVControlStyle(selected: selected != nil))
                    .disabled(choices.isEmpty)
                    .accessibilityIdentifier("filter-\(facet.rawValue)")
                }
                Button("清空筛选") { updateCatalog(filters: [:], order: selection.order) }
                    .buttonStyle(TVControlStyle())
                    .disabled(selection.filters.isEmpty)
                Spacer(minLength: 20)
                Button {
                    chooser = .order
                } label: {
                    HStack(spacing: 9) {
                        Text("排序").foregroundStyle(TVTheme.secondaryText)
                        Text(selection.order.title).fontWeight(.semibold)
                        Image(systemName: "chevron.down").font(.caption.weight(.bold))
                    }
                    .frame(minWidth: 168)
                }
                .buttonStyle(TVControlStyle())
                .accessibilityIdentifier("catalog-sort")
            }
            .focusEffectDisabled()
            .focusSection()

            if !titles.isEmpty {
                PosterGrid(titles: titles, titleLines: 2, loadMore: requestNextPage, loadedPage: loadedPage,
                           isLoading: isLoading, retry: failure == nil ? nil : retryPage)
                    .id(CatalogSelection(filters: selection.filters, order: selection.order))
            } else if let failure {
                ScreenMessage(symbol: "exclamationmark.circle", message: failure, retry: retryPage)
            } else if !isLoading {
                ScreenMessage(symbol: "film", message: "没有符合条件的影片")
            } else {
                ProgressView("正在载入影片")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, TVTheme.pageInset)
        .padding(.top, 20)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(TVTheme.background.ignoresSafeArea())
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
                FilterScreen(title: "排序", options: channel.catalogOrders.map { FilterOption(value: $0.rawValue, label: $0.title) },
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
            if titles.isEmpty { requestNextPage() }
        } catch {
            guard !Task.isCancelled, pending == request else { return }
            failure = error.localizedDescription
        }
    }
}

private struct FilterScreen: View {
    let title: String
    let options: [FilterOption]
    let current: String
    let select: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedOption: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack {
                Text(title).font(TVTheme.pageTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("返回") { dismiss() }
                    .buttonStyle(TVControlStyle())
                    .focusEffectDisabled()
            }
            ScrollView {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 18), count: 5)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                    ForEach(options) { option in
                        Button {
                            select(option.value)
                            dismiss()
                        } label: {
                            Text(option.label).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(TVControlStyle(selected: option.value == current))
                        .focusEffectDisabled()
                        .focused($focusedOption, equals: option.value)
                        .accessibilityAddTraits(option.value == current ? .isSelected : [])
                    }
                }
                .padding(12)
            }
        }
        .padding(64)
        .background(TVTheme.background.ignoresSafeArea())
        .defaultFocus($focusedOption, current)
    }
}

struct SearchScreen: View {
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
    @State private var suggestions: [String] = []
    @State private var failure: String?
    @State private var showsSystemKeyboard = false
    @FocusState private var focusedLetter: String?
    @FocusState private var focusedCandidate: Int?

    private let letterRows = ["ABCDEFGHI", "JKLMNOPQR", "STUVWXYZ"]

    private var query: String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }

    private var draft: SearchDraft { SearchDraft(text: query, syllable: syllable) }

    var body: some View {
        HStack(alignment: .top, spacing: 32) {
            VStack(alignment: .leading, spacing: 16) {
                Text("搜索").font(TVTheme.pageTitle).accessibilityAddTraits(.isHeader)
                HStack(spacing: 10) {
                    keyboardButton("字母 / 首字母", for: .letters)
                    keyboardButton("中文拼音", for: .chinese)
                }
                .font(.callout)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.callout)
                        .foregroundStyle(TVTheme.secondaryText)
                        .accessibilityHidden(true)
                    Text(text.isEmpty && syllable.isEmpty ? "输入片名、演员或首字母" : text)
                        .foregroundStyle(text.isEmpty ? TVTheme.secondaryText : .white)
                        .lineLimit(1).truncationMode(.head)
                    if !syllable.isEmpty {
                        Text(syllable).foregroundStyle(TVTheme.accent)
                    }
                    Spacer(minLength: 0)
                }
                .font(.title3)
                .padding(.horizontal, 15)
                .frame(height: 62)
                .background(TVTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(TVTheme.outline) }
                .accessibilityIdentifier("search-input")
                candidateRow
                letterGrid
                HStack(spacing: 10) {
                    Button("系统键盘") { showsSystemKeyboard = true }
                    Button("清空") {
                        text = ""
                        syllable = ""
                        request = nil
                    }
                    .disabled(text.isEmpty && syllable.isEmpty)
                    Button("搜索") { submit(query) }
                        .buttonStyle(TVControlStyle(primary: true))
                        .disabled(query.isEmpty || !syllable.isEmpty)
                        .accessibilityIdentifier("search-submit")
                }
                .buttonStyle(TVControlStyle())
                .focusEffectDisabled()
            }
            .frame(width: 650, alignment: .topLeading)
            .focusSection()
            .defaultFocus($focusedLetter, "A")
            .overlay(alignment: .trailing) {
                Rectangle().fill(TVTheme.outline).frame(width: 1).offset(x: 16)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 16) {
                Text("搜索结果").font(TVTheme.pageTitle).accessibilityAddTraits(.isHeader)
                quickSearch
                results
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .focusSection()
        }
        .padding(.horizontal, TVTheme.pageInset)
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TVTheme.background.ignoresSafeArea())
        .sheet(isPresented: $showsSystemKeyboard) {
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
            await KekeCatalog.shared.prepareSearchIndex()
            if !Task.isCancelled { await updateSuggestions(draft, online: false) }
        }
        .onChange(of: draft) { _, updated in
            if updated.text != request?.query || !updated.syllable.isEmpty { request = nil }
        }
    }

    private var quickSearch: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("常用搜索").font(.callout).foregroundStyle(TVTheme.secondaryText).accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                ForEach(SearchShortcut.favorites) { favorite in
                    Button(favorite.label) { choose(favorite.title) }
                        .accessibilityIdentifier("quick-search-\(favorite.label)")
                }
            }
            .buttonStyle(TVControlStyle())
            .focusEffectDisabled()
        }
        .focusSection()
    }

    private var letterGrid: some View {
        VStack(spacing: 8) {
            ForEach(letterRows, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(Array(row), id: \.self) { letter in
                        let key = String(letter)
                        keyButton(key) { add(key.lowercased()) }
                            .focused($focusedLetter, equals: key)
                            .accessibilityIdentifier("search-key-\(key)")
                    }
                    if row.count == 8 {
                        keyButton("删除", symbol: "delete.left") { deleteCharacter() }
                            .accessibilityIdentifier("search-delete")
                    }
                }
            }
            HStack(spacing: 8) {
                ForEach(Array("0123456789"), id: \.self) { number in
                    keyButton(String(number)) {
                        if syllable.isEmpty { add(String(number), asText: true) }
                    }
                }
                keyButton("空格", symbol: "space") {
                    if syllable.isEmpty { add(" ", asText: true) }
                }
            }
        }
    }

    private var candidateRow: some View {
        let all = PinyinCharacters.candidates(for: syllable)
        let start = min(candidatePage * 7, max(0, all.count - 1))
        let visible = Array(all.dropFirst(start).prefix(7))
        return HStack(spacing: 8) {
            if keyboard == .chinese {
                if all.isEmpty {
                    Text(syllable.isEmpty ? "输入拼音，再选择汉字" : "没有对应汉字")
                        .font(.callout).foregroundStyle(TVTheme.secondaryText)
                } else {
                    ForEach(visible.indices, id: \.self) { index in
                        keyButton(String(visible[index])) {
                            if text.count < 80 { text.append(visible[index]) }
                            syllable = ""
                            focusedLetter = "A"
                        }
                        .focused($focusedCandidate, equals: index)
                    }
                    keyButton("上一组", symbol: "chevron.left") {
                        candidatePage -= 1
                        focusedCandidate = 0
                    }
                    .disabled(candidatePage == 0)
                    keyButton("下一组", symbol: "chevron.right") {
                        candidatePage += 1
                        focusedCandidate = 0
                    }
                    .disabled(start + 7 >= all.count)
                }
            } else {
                Text("可输入片名的拼音首字母").font(.callout).foregroundStyle(TVTheme.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 60, alignment: .leading)
    }

    @ViewBuilder
    private var results: some View {
        if request == nil {
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("片名联想").font(.callout).foregroundStyle(TVTheme.secondaryText).accessibilityAddTraits(.isHeader)
                    ForEach(suggestions, id: \.self) { name in
                        Button {
                            choose(name)
                        } label: {
                            HStack(spacing: 15) {
                                Image(systemName: "magnifyingglass")
                                Text(name).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(TVControlStyle())
                        .focusEffectDisabled()
                        .accessibilityIdentifier("search-suggestion-\(name)")
                    }
                }
                .focusSection()
            }
        } else if let failure {
            ScreenMessage(symbol: "exclamationmark.circle", message: failure) { submit(request?.query ?? "") }
        } else if let titles {
            if titles.isEmpty {
                let message = TitleSearchIndex.isRomanized(request?.query ?? "")
                    ? "没有找到匹配项，可试试用中文片名搜索"
                    : "没有找到匹配项，试试其他关键词"
                ScreenMessage(symbol: "magnifyingglass", message: message)
            } else {
                PosterGrid(titles: titles, columnCount: 3, titleLines: 2)
            }
        } else {
            ProgressView("正在搜索")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func keyButton(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SearchKey(title: title, symbol: symbol)
        }
        .buttonStyle(UnstyledButtonStyle())
        .focusEffectDisabled()
        .accessibilityLabel(title)
    }

    private func keyboardButton(_ title: String, for mode: Keyboard) -> some View {
        Button {
            selectKeyboard(mode)
        } label: {
            Label(title, systemImage: keyboard == mode ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(TVControlStyle(selected: keyboard == mode))
        .focusEffectDisabled()
        .accessibilityAddTraits(keyboard == mode ? .isSelected : [])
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

/// 由标签自行绘制焦点，避免 tvOS 给控件额外加上底板。
private struct UnstyledButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

private struct SearchKey: View {
    let title: String
    let symbol: String?
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol)
            } else {
                Text(title)
            }
        }
        .font(.title3.weight(.semibold))
        .foregroundStyle(focused ? .black : .white)
        .frame(maxWidth: .infinity)
        .frame(height: 56)
        .background(focused ? TVTheme.accent : TVTheme.surface, in: RoundedRectangle(cornerRadius: 10))
        .opacity(enabled ? 1 : 0.45)
    }
}

private struct SystemSearchInput: View {
    @Environment(\.dismiss) private var dismiss
    @State var initialText: String
    let search: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("系统键盘").font(.title.weight(.bold))
            TextField("片名、演员或题材", text: $initialText)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .onSubmit(performSearch)
            Button("搜索", action: performSearch)
        }
        .padding(60)
    }

    private func performSearch() {
        search(initialText)
        dismiss()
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
                VStack(spacing: 18) {
                    let columns = Array(repeating: GridItem(.flexible(minimum: 150), spacing: 24, alignment: .top), count: columnCount)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
                        ForEach(titles) { title in
                            NavigationLink(value: title) {
                                PosterCard(title: title, titleLines: titleLines)
                            }
                            .buttonStyle(UnstyledButtonStyle())
                            .focusEffectDisabled()
                            .focused($focusedPoster, equals: title.id)
                            .accessibilityIdentifier("title-\(title.id)")
                        }
                    }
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
                        Button("加载失败，重试", action: retry)
                            .buttonStyle(TVControlStyle())
                            .focusEffectDisabled()
                    } else if isLoading {
                        ProgressView("正在加载更多影片")
                    }
                }
                .padding(.bottom, 12)
            }
            .coordinateSpace(name: "poster-scroll")
            .onExitCommand(perform: isCatalog && viewport.scrolled ? { returnToTop(scroll) } : nil)
        }
        .task(id: viewport.nearEnd ? loadedPage : nil) {
            if !Task.isCancelled && viewport.nearEnd { loadMore?() }
        }
        .focusSection()
        .defaultFocus($focusedPoster, lastPoster ?? titles.first?.id)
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
    @Environment(\.isFocused) private var focused

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PosterImage(url: title.poster)
                .overlay(alignment: .topTrailing) {
                    if let rating = title.rating {
                        Text(rating, format: .number.precision(.fractionLength(1)))
                            .font(.caption.monospacedDigit().weight(.bold))
                            .foregroundStyle(TVTheme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black, in: RoundedRectangle(cornerRadius: 7))
                            .padding(10)
                            .accessibilityLabel("豆瓣评分 \(rating, specifier: "%.1f") 分，片源提供")
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(focused ? TVTheme.accent : .white.opacity(0.14), lineWidth: focused ? 4 : 1)
                }
            Text(title.name)
                .font(.headline)
                .lineLimit(titleLines, reservesSpace: true)
                .foregroundStyle(focused ? TVTheme.accent : .white)
            if !title.subtitle.isEmpty {
                Text(title.subtitle).font(.caption).foregroundStyle(TVTheme.secondaryText).lineLimit(1)
            }
        }
    }
}

struct PosterImage: View {
    let url: URL?

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3, contentMode: .fit)
            .overlay {
                GeometryReader { size in
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.renderingMode(.original).resizable().scaledToFill()
                        } else {
                            TVTheme.surface.overlay {
                                Image(systemName: "film").font(.title).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(width: size.size.width, height: size.size.height)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .accessibilityHidden(true)
    }
}

struct ScreenMessage: View {
    let symbol: String
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(TVTheme.accent)
                .accessibilityHidden(true)
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let retry { Button("重试", action: retry) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
