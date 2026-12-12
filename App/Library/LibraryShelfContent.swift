import ReaderDomain
import SwiftUI

/// Real books in their existing order. No service, tasks, sorting or generated book data.
@MainActor
struct LibraryShelfContent: View {
    private enum ShelfLayoutMode: String {
        case gallery
        case list
    }

    let books: [LibraryBook]
    let notice: LibraryNotice?
    let importing: Bool
    let importPresentation: LibraryImportPresentation
    let serviceUnavailable: Bool
    let appearance: LibraryAppearance
    var coverLoader: (@Sendable (String) async -> Data?)? = nil
    var heroShelfFraction: ((LibraryBook) -> Double?)? = nil
    var canImport: Bool = true
    @Binding var query: LibraryShelfQuery
    let canManageBooks: Bool
    let onDeleteBook: (LibraryBook) -> Void
    let onOpenBook: (LibraryBook) -> Void
    let onStartStory: (LibraryBook) -> Void
    let onDismissNotice: () -> Void
    let onCancelImport: () -> Void
    let onRetry: () -> Void
    var onImport: (() -> Void)? = nil
    @AppStorage("dev.yuejing.ui.shelfLayout.v1") private var layoutRawValue: String = ShelfLayoutMode.gallery.rawValue
    @State private var pendingDeletion: LibraryBook?
    @FocusState private var searching: Bool
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var layoutNamespace

    private var layoutMode: ShelfLayoutMode {
        if dynamicType.isAccessibilitySize { return .list }
        return ShelfLayoutMode(rawValue: layoutRawValue) ?? .gallery
    }

    var body: some View {
        let visibleBooks = query.results(in: books)
        let txtCount = books.lazy.filter { $0.format == .txt }.count
        let titleCounts = books.reduce(into: [String: Int]()) { counts, book in
            counts[book.title, default: 0] += 1
        }
        let showsLead = !query.isFiltering && query.order == .library
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                LibraryHeaderView(
                    bookCount: books.count,
                    appearance: appearance,
                    txtCount: txtCount,
                    epubCount: books.count - txtCount,
                    selectedFilter: query.format,
                    onSelectFilter: { chosen in
                        if reduceMotion {
                            query.format = chosen
                        } else {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.80)) {
                                query.format = chosen
                            }
                        }
                    },
                    canImport: canImport,
                    onImport: onImport
                )
                .id(LibrarySection.shelf.topAnchor)

                if let notice {
                    LibraryNoticeBanner(notice: notice, appearance: appearance, dismiss: onDismissNotice)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                if importing {
                    importingCard
                }

                if !serviceUnavailable && (!books.isEmpty || query.isFiltering) {
                    HStack(spacing: 8) {
                        titleSearch
                        if books.count > 1 { orderMenu }
                    }

                    if showsLead, let leadBook = visibleBooks.first {
                        VStack(alignment: .leading, spacing: 6) {
                            bookButton(leadBook) {
                                LibraryHeroBookCard(
                                    book: leadBook,
                                    appearance: appearance,
                                    coverLoader: coverLoader,
                                    showsEditionDetails: (titleCounts[leadBook.title] ?? 0) > 1,
                                    heroFraction: heroShelfFraction?(leadBook)
                                )
                            }
                            startStoryButton(leadBook)
                        }
                        .id(leadBook.id + ":" + leadBook.versionID)
                        .yueRevealTransition()
                    }
                }

                if serviceUnavailable {
                    serviceUnavailableCard
                } else if visibleBooks.isEmpty && query.isFiltering {
                    noMatchesCard
                } else if books.isEmpty {
                    emptyStudyCard
                } else if query.isFiltering {
                    searchResultsHeader(count: visibleBooks.count)
                    shelfCollection(visibleBooks, titleCounts: titleCounts)
                } else {
                    let restBooks = showsLead ? Array(visibleBooks.dropFirst()) : visibleBooks
                    if !restBooks.isEmpty {
                        collectionHeader(count: restBooks.count)
                        shelfCollection(restBooks, titleCounts: titleCounts)
                    }
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 6)
            .padding(.bottom, LibraryAppearance.contentBottomSpacing + 28)
        }
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(appearance.foreground)
        .tint(appearance.accent)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: notice != nil)
        .alert(item: $pendingDeletion) { book in
            Alert(title: Text("删除《\(book.title)》？"),
                  message: Text(deletionMessage(for: book, duplicateCount: titleCounts[book.title] ?? 1)),
                  primaryButton: .destructive(Text("删除")) { if canManageBooks { onDeleteBook(book) } },
                  secondaryButton: .cancel(Text("取消")))
        }
    }

    @ViewBuilder
    private func shelfCollection(
        _ items: [LibraryBook],
        titleCounts: [String: Int]
    ) -> some View {
        if layoutMode == .gallery {
            let columns = [
                GridItem(.flexible(), spacing: 14, alignment: .top),
                GridItem(.flexible(), spacing: 14, alignment: .top)
            ]
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(items) { book in
                    bookButton(book) {
                        LibraryBookGridCard(
                            book: book,
                            appearance: appearance,
                            coverLoader: coverLoader,
                            showsEditionDetails: (titleCounts[book.title] ?? 0) > 1
                        )
                    }
                }
            }
        } else {
            LazyVStack(spacing: 12) {
                ForEach(items) { book in
                    bookButton(book) {
                        LibraryBookRow(
                            book: book,
                            appearance: appearance,
                            coverLoader: coverLoader,
                            showsEditionDetails: (titleCounts[book.title] ?? 0) > 1
                        )
                    }
                }
            }
        }
    }

    private var orderMenu: some View {
        let active = query.order != .library
        return Menu {
            Picker("书架排序", selection: $query.order) {
                ForEach(LibraryShelfQuery.Order.allCases, id: \.self) { order in
                    Text(order.title).tag(order)
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(active ? appearance.accent : appearance.secondary)
                .frame(width: 46, height: 46)
                .yuePaper(appearance, selected: active, radius: 14)
                .contentShape(Rectangle())
        }
        .onChange(of: query.order) { _ in
            searching = false
            StoryHaptics.selection()
        }
        .accessibilityLabel("书架排序")
        .accessibilityValue(query.order.title)
        .accessibilityIdentifier("library.shelf.order")
    }

    private func startStoryButton(_ book: LibraryBook) -> some View {
        Button {
            startStory(from: book)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                Text("从这本书开局")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(appearance.foreground)
                Spacer(minLength: 0)
                if !dynamicType.isAccessibilitySize {
                    Text("故事剧场").font(.footnote).foregroundStyle(appearance.secondary)
                }
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight)
            .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(YuePressStyle())
        .disabled(!canManageBooks)
        .accessibilityLabel("从这本书开局")
        .accessibilityHint("用《\(book.title)》打开故事设置，保留阅读进度")
        .accessibilityIdentifier("library.shelf.startStory")
    }

    private func startStory(from book: LibraryBook) {
        guard canManageBooks, pendingDeletion == nil else { return }
        searching = false
        StoryHaptics.selection()
        onStartStory(book)
    }

    private var titleSearch: some View {
        let active = searching || !query.title.isEmpty
        return HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(active ? appearance.accent : appearance.secondary)
                .accessibilityHidden(true)
            TextField("搜索书名", text: $query.title, prompt: Text("搜索书名").foregroundColor(appearance.secondary))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($searching)
                .submitLabel(.search)
                .onSubmit { searching = false }
                .accessibilityIdentifier("library.shelf.search")
            if !query.title.isEmpty {
                Button { query.title = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(appearance.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空书名搜索")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, query.title.isEmpty ? 12 : 4)
        .frame(minHeight: 46)
        .background(appearance.surface.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    active ? appearance.accent.opacity(0.65) : appearance.edge.opacity(0.75),
                    lineWidth: active ? 1.1 : 0.7
                )
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: active)
    }

    private var noMatchesCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    Circle()
                        .fill(appearance.accentSoft)
                        .frame(width: 44, height: 44)
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("没有匹配的书")
                        .font(.system(.headline, design: .serif).weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                        .accessibilityAddTraits(.isHeader)
                    Text(noMatchesDescription)
                        .font(.subheadline)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button {
                query.clearFilters()
                searching = false
            } label: {
                Label("查看全部藏书", systemImage: "arrow.counterclockwise")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.accent,
                surface: appearance.accentSoft,
                border: appearance.accent.opacity(0.32),
                cornerRadius: 14
            ))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            YueJingSpecularCardBorder(cornerRadius: LibraryAppearance.cardCornerRadius, appearance: appearance)
        }
        .shadow(color: appearance.cardShadow, radius: 8, x: 0, y: 3)
        .accessibilityIdentifier("library.shelf.noMatches")
    }

    private var noMatchesDescription: String {
        let trimmed = query.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && query.format != .all {
            return "在 \(query.format.title) 中未找到包含“\(trimmed)”的书名，可切换筛选或查看全部藏书。"
        }
        if !trimmed.isEmpty {
            return "未找到包含“\(trimmed)”的书名，试试其他关键词，或查看全部藏书。"
        }
        if query.format != .all {
            return "当前书架暂无 \(query.format.title) 书籍，可查看全部藏书。"
        }
        return "试试其他书名，或查看全部藏书。"
    }

    private func searchResultsHeader(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(appearance.accent)
                        .frame(width: 3.5, height: 16)
                        .accessibilityHidden(true)
                    Text("匹配结果")
                        .font(LibraryAppearance.sectionTitleFont)
                        .foregroundStyle(appearance.foreground)
                        .accessibilityAddTraits(.isHeader)
                    Text("\(count) / \(books.count)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(appearance.accentSoft, in: Capsule())
                }
                Spacer(minLength: 8)
                if !dynamicType.isAccessibilitySize {
                    layoutToggleStrip
                }
            }

            HStack(spacing: 8) {
                Text(activeFilterSummary)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button {
                    query.clearFilters()
                    searching = false
                } label: {
                    Text("清除筛选")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AppControlButtonStyle(foreground: appearance.accent, cornerRadius: 12))
                .accessibilityIdentifier("library.shelf.clearFilter")
            }
        }
        .padding(.top, 2)
    }

    private var activeFilterSummary: String {
        let trimmed = query.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        if query.format != .all { parts.append("格式：\(query.format.title)") }
        if !trimmed.isEmpty { parts.append("书名含“\(trimmed)”") }
        return parts.isEmpty ? "正在筛选书架" : parts.joined(separator: " · ")
    }

    private func deletionMessage(for book: LibraryBook, duplicateCount: Int) -> String {
        var facts: [String] = [book.format.rawValue.uppercased()]
        if let encoding = LibraryBookMetrics.encodingLabel(for: book) {
            facts.append(encoding)
        }
        facts.append("入架 " + LibraryBookMetrics.shortTimestamp(book.addedAt))
        if let lastReadAt = book.lastReadAt {
            facts.append("最近阅读 " + LibraryBookMetrics.shortDate(lastReadAt))
        } else {
            facts.append("尚未阅读")
        }
        let identity = facts.joined(separator: " · ")
        let duplicateWarning = duplicateCount > 1
            ? "书架上共有 \(duplicateCount) 本同名书籍，本次仅删除此副本。\n"
            : ""
        return "\(duplicateWarning)当前副本：\(identity)。\n将删除这本 \(book.format.rawValue.uppercased()) 在阅境中的副本、阅读进度、书签及关联本地故事存档。不会删除“文件”中的原件或共享字体。"
    }

    private func bookButton<Label: View>(
        _ book: LibraryBook,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button {
            searching = false
            StoryHaptics.selection()
            onOpenBook(book)
        } label: {
            label()
        }
        .buttonStyle(YuePressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("打开正文，恢复已保存的阅读位置")
        .contextMenu {
            Button { startStory(from: book) } label: {
                SwiftUI.Label("从这本书开局", systemImage: "sparkles")
            }
            Button(role: .destructive) { requestDeletion(book) } label: {
                SwiftUI.Label("删除书籍", systemImage: "trash")
            }
        }
        .accessibilityAction(named: Text("从这本书开局")) { startStory(from: book) }
        .accessibilityAction(named: Text("删除书籍")) { requestDeletion(book) }
        .disabled(!canManageBooks)
    }

    private func requestDeletion(_ book: LibraryBook) {
        guard canManageBooks, pendingDeletion == nil else { return }
        searching = false
        pendingDeletion = book
    }

    private func collectionHeader(count: Int) -> some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(appearance.accent)
                    .frame(width: 3.5, height: 16)
                    .accessibilityHidden(true)
                Text(query.order == .library ? "其余藏书" : query.order.title)
                    .font(LibraryAppearance.sectionTitleFont)
                    .foregroundStyle(appearance.foreground)
                    .accessibilityAddTraits(.isHeader)
                Text("\(count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(appearance.secondary)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2.5)
                    .background(appearance.subtleSurface, in: Capsule())
            }
            Spacer(minLength: 8)
            if !dynamicType.isAccessibilitySize {
                layoutToggleStrip
            }
        }
        .padding(.top, 6)
    }

    private var layoutToggleStrip: some View {
        HStack(spacing: 2) {
            layoutToggleButton(mode: .gallery, label: "画廊视图", symbol: "square.grid.2x2")
            layoutToggleButton(mode: .list, label: "编目视图", symbol: "list.bullet")
        }
        .padding(3)
        .background(appearance.subtleSurface.opacity(0.85), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.6)
                .allowsHitTesting(false)
        }
    }

    private func layoutToggleButton(mode: ShelfLayoutMode, label: String, symbol: String) -> some View {
        let selected = layoutMode == mode
        return Button {
            if layoutRawValue != mode.rawValue {
                StoryHaptics.selection()
            }
            if reduceMotion {
                layoutRawValue = mode.rawValue
            } else {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                    layoutRawValue = mode.rawValue
                }
            }
        } label: {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? appearance.accent : appearance.secondary)
                .frame(minWidth: 44, minHeight: 34)
                .background {
                    if selected {
                        if reduceMotion {
                            Capsule().fill(appearance.elevatedSurface)
                                .shadow(color: appearance.cardShadow, radius: 3, x: 0, y: 1)
                        } else {
                            Capsule().fill(appearance.elevatedSurface)
                                .shadow(color: appearance.cardShadow, radius: 3, x: 0, y: 1)
                                .matchedGeometryEffect(id: "shelf.layout.toggle", in: layoutNamespace)
                        }
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityLabel(label)
        .accessibilityValue(selected ? "当前" : "未选中")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("library.shelf.layout.\(mode.rawValue)")
    }

    private var importingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                ProgressView()
                    .tint(appearance.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("装帧入阁中")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                    Text(importPresentation.title)
                        .font(.headline)
                        .foregroundStyle(appearance.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            importPhaseStrip

            Text(importPresentation.detail)
                .font(.footnote)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button(action: onCancelImport) {
                Text(importPresentation.stopRequested ? "正在停止…" : "停止准备")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.sealAccent,
                surface: appearance.sealSoft,
                border: appearance.sealAccent.opacity(0.32),
                cornerRadius: 14
            ))
            .disabled(importPresentation.stopRequested)
            .accessibilityHint("请求停止并等待最终结果，已完成的入架不会被撤销")
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.elevatedSurface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            StoryShimmerBorder(cornerRadius: LibraryAppearance.cardCornerRadius, appearance: appearance)
        }
        .shadow(color: appearance.cardShadow, radius: 10, x: 0, y: 4)
    }

    private var activeImportStep: Int {
        switch importPresentation.phase {
        case .waiting, .copying: 0
        case .reading, .decoding, .choosing, .epubArchive: 1
        case .epubChapters, .epubNavigation: 2
        case .registering, .committed, .epubReady: 3
        }
    }

    private var importPhaseStrip: some View {
        let steps = ["读取原件", "解析内容", "编排结构", "写入书架"]
        let activeIndex = activeImportStep
        let tint = importPresentation.stopRequested ? appearance.sealAccent : appearance.accent
        return HStack(spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, label in
                let reached = index <= activeIndex
                VStack(alignment: .leading, spacing: 4) {
                    Capsule()
                        .fill(reached ? tint : appearance.edge.opacity(0.45))
                        .frame(height: 3.5)
                    if !dynamicType.isAccessibilitySize {
                        Text(label)
                            .font(.caption2.weight(index == activeIndex ? .semibold : .regular))
                            .foregroundStyle(index == activeIndex ? tint : appearance.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 2)
        .accessibilityHidden(true)
    }

    private var emptyStudyCard: some View {
        VStack(alignment: .center, spacing: 20) {
            EmptyStudyArtwork(appearance: appearance)
                .padding(.top, 8)

            VStack(spacing: 8) {
                Text("把第一卷书放入浑仪书阁")
                    .font(.system(.title3, design: .serif).weight(.bold))
                    .foregroundStyle(appearance.foreground)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text("从「文件」选取 TXT 或本地非 DRM 可重排 EPUB。应用仅管理私有副本，你的原文件始终完整保留。")
                    .font(.subheadline)
                    .foregroundStyle(appearance.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let onImport {
                Button {
                    StoryHaptics.selection()
                    onImport()
                } label: {
                    Label("从文件导入书籍", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 24)
                        .frame(minHeight: 50)
                }
                .buttonStyle(AppControlButtonStyle(
                    foreground: appearance.isDarkSurface ? Color.black.opacity(0.92) : Color.white,
                    surface: appearance.accent,
                    cornerRadius: 25
                ))
                .shadow(color: appearance.accent.opacity(appearance.isDarkSurface ? 0.34 : 0.20), radius: 12, x: 0, y: 5)
                .disabled(!canImport)
                .accessibilityHint("打开系统文件选择器，支持 TXT 与非 DRM 可重排 EPUB")
                .accessibilityIdentifier("library.empty.import")
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    capabilityPill("TXT 严格解码", symbol: "doc.plaintext")
                    capabilityPill("EPUB 原版重排", symbol: "book")
                    capabilityPill("AI 活页剧场", symbol: "sparkles")
                }
                VStack(spacing: 6) {
                    capabilityPill("TXT 严格解码", symbol: "doc.plaintext")
                    capabilityPill("EPUB 原版重排", symbol: "book")
                    capabilityPill("AI 活页剧场", symbol: "sparkles")
                }
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(
                colors: [appearance.elevatedSurface, appearance.surface.opacity(0.95)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .overlay {
            StoryShimmerBorder(cornerRadius: 26, appearance: appearance)
        }
        .shadow(color: appearance.shadow, radius: 16, x: 0, y: 6)
    }

    private func capabilityPill(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption2.weight(.medium))
            .foregroundStyle(appearance.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(appearance.subtleSurface.opacity(0.85), in: Capsule())
    }

    private var serviceUnavailableCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("书架暂时无法打开", systemImage: "exclamationmark.triangle")
                .font(.headline)
                .foregroundStyle(appearance.foreground)
            Text("本地书库尚未就绪，可尝试重新连接。你的书籍与已保存进度不会被清除。")
                .font(.footnote)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onRetry) {
                Text("重新打开书架")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.accent,
                surface: appearance.accentSoft,
                border: appearance.accent.opacity(0.32),
                cornerRadius: 14
            ))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            YueJingSpecularCardBorder(cornerRadius: LibraryAppearance.cardCornerRadius, appearance: appearance)
        }
    }
}

/// Celestial astrolabe & illuminated folio artwork for the empty bookshelf.
@MainActor
private struct EmptyStudyArtwork: View {
    let appearance: LibraryAppearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    var body: some View {
        ZStack {
            // Outer orbital ring
            Circle()
                .strokeBorder(
                    appearance.accent.opacity(0.24),
                    style: StrokeStyle(lineWidth: 0.9, lineCap: .round, dash: [5, 7])
                )
                .frame(width: 116, height: 116)
                .rotationEffect(.degrees(spinning && !reduceMotion ? 360 : 0))

            // Arch backdrop
            RoundedRectangle(cornerRadius: 44, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [appearance.accentSoft, appearance.sealSoft.opacity(0.55)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 88, height: 102)
            RoundedRectangle(cornerRadius: 44, style: .continuous)
                .strokeBorder(appearance.accent.opacity(0.32), lineWidth: 0.9)
                .frame(width: 88, height: 102)

            // Open folio pages
            Path { path in
                path.move(to: CGPoint(x: 18, y: 42))
                path.addQuadCurve(to: CGPoint(x: 44, y: 48), control: CGPoint(x: 32, y: 40))
                path.addLine(to: CGPoint(x: 44, y: 76))
                path.addQuadCurve(to: CGPoint(x: 18, y: 70), control: CGPoint(x: 32, y: 68))
                path.closeSubpath()

                path.move(to: CGPoint(x: 44, y: 48))
                path.addQuadCurve(to: CGPoint(x: 70, y: 42), control: CGPoint(x: 56, y: 40))
                path.addLine(to: CGPoint(x: 70, y: 70))
                path.addQuadCurve(to: CGPoint(x: 44, y: 76), control: CGPoint(x: 56, y: 68))
                path.closeSubpath()
            }
            .fill(appearance.elevatedSurface)
            .frame(width: 88, height: 102)

            Path { path in
                path.move(to: CGPoint(x: 18, y: 42))
                path.addQuadCurve(to: CGPoint(x: 44, y: 48), control: CGPoint(x: 32, y: 40))
                path.addQuadCurve(to: CGPoint(x: 70, y: 42), control: CGPoint(x: 56, y: 40))
                path.addLine(to: CGPoint(x: 70, y: 70))
                path.addQuadCurve(to: CGPoint(x: 44, y: 76), control: CGPoint(x: 56, y: 68))
                path.addQuadCurve(to: CGPoint(x: 18, y: 70), control: CGPoint(x: 32, y: 68))
                path.closeSubpath()
                path.move(to: CGPoint(x: 44, y: 48))
                path.addLine(to: CGPoint(x: 44, y: 76))
            }
            .stroke(appearance.accent, style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
            .frame(width: 88, height: 102)

            // Zenith seal star
            Circle()
                .fill(appearance.sealAccent)
                .frame(width: 9, height: 9)
                .shadow(color: appearance.sealAccent.opacity(0.55), radius: 4, x: 0, y: 0)
                .offset(y: -25)
        }
        .accessibilityHidden(true)
    }
}
