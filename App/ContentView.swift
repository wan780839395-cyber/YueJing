import ReaderDomain
import SwiftUI
import UIKit

@MainActor
struct ContentView: View {
    @StateObject private var model: LibraryViewModel
    @StateObject private var readerRoutes = BookReadingRouteOwner()
    @StateObject private var folioController = LibraryFolioTransitionController()
    @State private var plannedNavigation = LibraryPlannedNavigation()
    @AppStorage(AppAppearance.storageKey) private var appAppearanceRawValue = AppAppearance.ink.rawValue
    @AppStorage(DeveloperMode.storageKey) private var developerMode = false
    @State private var selectedSection: LibrarySection = .shelf
    @State private var shelfQuery = LibraryShelfQuery()
    @State private var informationRoute: LibraryInformationRoute?
    @State private var displayedInformation: LibraryInformationPage = .diagnostics
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AccessibilityFocusState private var focusedLibraryControl: String?

    private var appAppearance: AppAppearance { AppAppearance.restored(from: appAppearanceRawValue) }
    private var appearance: LibraryAppearance {
        LibraryAppearance(colorScheme: colorScheme, appAppearance: appAppearance)
    }
    private var isReaderMounted: Bool { readerRoutes.presentation != nil }

    private var hasCompetingSystemModal: Bool {
        !model.canPresentLibraryFeedback
            || model.encodingChoice != nil
            || (model.canPresentLibraryFeedback && model.message != nil)
    }

    /// New static destinations must not compete with import or reading presentation.
    private var canOpenPlannedFeatures: Bool {
        model.service != nil && model.canPresentLibraryFeedback && !model.importing && !model.deletingBook
            && model.encodingChoice?.id == nil && model.message == nil
            && readerRoutes.presentation?.id == nil
    }
    // A dismissed picker session is retained by the existing model; its dismissal gate above is authoritative.
    private var canNavigateManagement: Bool {
        canOpenPlannedFeatures && !plannedNavigation.isActive && informationRoute == nil
    }
    private var canChangeManagement: Bool { canNavigateManagement }

    init() {
        _model = StateObject(wrappedValue: LibraryViewModel(makeService: Self.makeLibraryService))
    }

    private static func makeLibraryService() async throws -> LibraryService {
        #if DEBUG
        if EPUBUITestFixture.isRequested {
            return try await EPUBUITestFixture.makeService()
        }
        if ReadingUITestFixture.isRequested {
            return try await ReadingUITestFixture.makeService()
        }
        #endif
        return try await LibraryService.openDefault()
    }

    var body: some View {
        ZStack {
            managementStack
                .environment(\.isReaderMounted, isReaderMounted)
                .opacity(isReaderMounted ? 0 : 1)
                .allowsHitTesting(!isReaderMounted)
                .accessibilityHidden(isReaderMounted)

            if let route = readerRoutes.presentation {
                mountedReaderView(for: route)
                    .transition(.identity)
                    .zIndex(10)
            }

            if folioController.isActive && !hasCompetingSystemModal {
                LibraryFolioTransitionOverlay(
                    controller: folioController,
                    appearance: appearance,
                    coverLoader: model.coverLoader
                )
                .transition(.identity)
                .zIndex(20)
            }
        }
        .coordinateSpace(name: LibraryFolioCoordinateSpace.name)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { folioController.viewportSize = proxy.size }
                    .onChange(of: proxy.size) { newSize in
                        folioController.viewportSize = newSize
                    }
            }
        }
        .onPreferenceChange(LibraryCoverAnchorsPreferenceKey.self) { anchors in
            folioController.updateAnchors(anchors)
        }
        .onChange(of: developerMode) { enabled in
            if !enabled, informationRoute?.page == .diagnostics { informationRoute = nil }
        }
        .onChange(of: selectedSection) { _ in
            if !isReaderMounted {
                folioController.cancelImmediately()
            }
        }
        .onChange(of: hasCompetingSystemModal) { competing in
            if competing {
                folioController.cancelImmediately()
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                folioController.cancelImmediately()
            }
        }
        .task { await model.start() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            Task { await model.releaseProcessingCache() }
        }
        .onChange(of: readerRoutes.presentation?.id) { id in
            if id == nil { Task { await model.reload() } }
        }
        .background {
            if let session = model.fileSelection {
                DocumentPickerBridge.Presentation(session: session, onDismiss: model.documentPickerDismissed).id(session.id)
            }
        }
        .sheet(item: $model.encodingChoice) { choice in
            EncodingChoiceView(
                choice: choice,
                appearance: appearance,
                select: { model.choose($0, for: choice) },
                cancel: { Task { await model.cancelImport() } }
            )
            .interactiveDismissDisabled()
        }
        .alert("书架提示", isPresented: Binding(
            get: { model.canPresentLibraryFeedback && model.message != nil },
            set: { if !$0 && model.canPresentLibraryFeedback { model.message = nil } })) {
            Button("知道了", role: .cancel) { model.message = nil }
        } message: { Text(model.message ?? "") }
    }

    private var managementStack: some View {
        NavigationStack {
            LibraryNavigationShell(
                section: sectionSelection,
                drawerPresented: .constant(false),
                canNavigate: canNavigateManagement,
                appearance: appearance,
                focusedControl: $focusedLibraryControl,
                shelf: shelfContent,
                explore: LibraryExploreContent(
                    appearance: appearance,
                    canOpenFeatures: canChangeManagement,
                    onOpenFeature: openPlannedFeature
                ),
                settings: LibrarySettingsContent(appearance: appearance, options: managementOptions())
            )
            .navigationTitle(selectedSection.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                if selectedSection == .shelf {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        importToolbarButton
                    }
                }
            }
            .navigationDestination(isPresented: plannedFeaturePresentation) {
                switch plannedNavigation.displayedFeature {
                case .aiStory:
                    StoryLaunchView(
                        model: model,
                        appearance: appearance,
                        isRouteActive: plannedNavigation.activeRoute?.feature == .aiStory,
                        preselectedBookID: nil
                    )
                default:
                    LibraryPlannedFeatureView(feature: plannedNavigation.displayedFeature, appearance: appearance)
                }
            }
            .navigationDestination(isPresented: informationPresentation) {
                switch displayedInformation {
                case .diagnostics:
                    if developerMode {
                        ReaderDiagnosticsView(
                            importState: model.importDiagnostics,
                            importSummary: model.processingSummary,
                            libraryAppearance: appearance
                        )
                    }
                case .license:
                    LibraryLicenseView(appearance: appearance)
                }
            }
        }
        .accessibilityIdentifier("library.screen")
        .overlay(alignment: .topLeading) {
            #if DEBUG
            if ReadingUITestFixture.isRequested || EPUBUITestFixture.isRequested { ReadingUITestSchemeProbe() }
            #endif
        }
    }

    private var importToolbarButton: some View {
        Button {
            folioController.cancelImmediately()
            model.beginFileSelection()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.caption.weight(.bold))
                Text("导入")
                    .font(.footnote.weight(.semibold))
            }
            .foregroundStyle(appearance.foreground)
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 12)
            .frame(minWidth: 44, minHeight: 36)
            .background {
                Capsule()
                    .fill(appearance.surface.opacity(appearance.isDarkSurface ? 0.56 : 0.68))
                    .overlay {
                        Capsule()
                            .strokeBorder(appearance.edge.opacity(0.72), lineWidth: 0.75)
                    }
            }
            .frame(minHeight: LibraryAppearance.minimumControlHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("导入书籍")
        .disabled(!model.canBeginFileSelection || !canChangeManagement)
        .accessibilityHint("支持导入 TXT 与本地非 DRM 可重排 EPUB")
    }

    @ViewBuilder
    private func mountedReaderView(for route: BookReadingRoute) -> some View {
        Group {
            switch route.content {
            case .txt(let txtRoute):
                ReaderScreen(model: txtRoute.model, routeID: txtRoute.id) {
                    handleSavedReaderExit(routeID: txtRoute.id, bookID: route.bookID)
                }
            case .epub(let epubModel):
                EPUBReaderScreen(model: epubModel, routeID: route.id) {
                    handleSavedReaderExit(routeID: route.id, bookID: route.bookID)
                }
            }
        }
        .id(route.id)
        .environment(\.readingTimeBook, route.bookID)
    }

    private var shelfContent: some View {
        LibraryShelfContent(
            books: model.books,
            notice: model.notice,
            importing: model.importing,
            importPresentation: model.importPresentation,
            serviceUnavailable: model.service == nil,
            appearance: appearance,
            coverLoader: model.coverLoader,
            heroShelfFraction: { book in
                model.heroShelfFraction(for: book)
            },
            ghostedCoverKey: folioController.ghostedCoverKey,
            canImport: model.canBeginFileSelection && canChangeManagement,
            query: $shelfQuery,
            canManageBooks: canChangeManagement,
            onDeleteBook: { book in
                guard selectedSection == .shelf, canChangeManagement else { return }
                folioController.cancelImmediately()
                model.deleteBook(book)
            },
            onOpenBook: { book in
                openBookFromShelf(book, wasUnfilteredNonLead: false)
            },
            onOpenBookFromShelf: { book, wasUnfilteredNonLead in
                openBookFromShelf(book, wasUnfilteredNonLead: wasUnfilteredNonLead)
            },
            onDismissNotice: { model.notice = nil },
            onCancelImport: { Task { await model.cancelImport() } },
            onRetry: { Task { await model.start() } },
            onImport: {
                folioController.cancelImmediately()
                model.beginFileSelection()
            }
        )
    }

    private func openBookFromShelf(_ book: LibraryBook, wasUnfilteredNonLead: Bool) {
        guard canChangeManagement, let service = model.service else { return }
        readerRoutes.open(book: book, service: service)
        guard readerRoutes.presentation?.bookID == book.id else { return }
        if !hasCompetingSystemModal {
            folioController.recordOpen(
                book: book,
                wasUnfilteredNonLead: wasUnfilteredNonLead,
                reduceMotion: reduceMotion,
                voiceOver: voiceOver
            )
        }
    }

    private func handleSavedReaderExit(routeID: UUID, bookID: String) {
        guard readerRoutes.presentation?.id == routeID else { return }
        let fallbackBook = model.books.first(where: { $0.id == bookID })
        if hasCompetingSystemModal {
            folioController.cancelImmediately()
        } else {
            folioController.recordSavedExit(
                bookID: bookID,
                fallbackBook: fallbackBook,
                isOnShelfTab: selectedSection == .shelf && !plannedNavigation.isActive && informationRoute == nil,
                reduceMotion: reduceMotion,
                voiceOver: voiceOver
            )
        }
        readerRoutes.finishExit(routeID)
    }

    private func managementOptions() -> some View {
        LibraryManagementOptions(
            appearance: appearance,
            appAppearance: appAppearance,
            developerMode: $developerMode,
            canChange: canChangeManagement,
            onAppearance: chooseAppearance,
            onOpenFeature: openPlannedFeature,
            onInformation: openInformation
        )
    }

    private func chooseAppearance(_ option: AppAppearance) {
        guard canChangeManagement else { return }
        appAppearanceRawValue = option.rawValue
    }

    private var sectionSelection: Binding<LibrarySection> {
        Binding(get: { selectedSection }, set: { value in
            guard canChangeManagement else { return }
            selectedSection = value
        })
    }

    private func openInformation(_ page: LibraryInformationPage) {
        guard canChangeManagement, page != .diagnostics || developerMode else { return }
        folioController.cancelImmediately()
        displayedInformation = page
        informationRoute = LibraryInformationRoute(page: page)
    }

    private var informationPresentation: Binding<Bool> {
        let expectedID = informationRoute?.id
        return Binding(get: { informationRoute != nil }, set: { presented in
            guard !presented, let expectedID, informationRoute?.id == expectedID else { return }
            informationRoute = nil
        })
    }

    private func openPlannedFeature(_ feature: LibraryPlannedFeature) {
        guard canChangeManagement else { return }
        folioController.cancelImmediately()
        _ = plannedNavigation.begin(feature, allowed: canOpenPlannedFeatures)
    }

    private var plannedFeaturePresentation: Binding<Bool> {
        let expectedID = plannedNavigation.activeRoute?.id
        return Binding(get: { plannedNavigation.isActive }, set: { isPresented in
            guard !isPresented, let expectedID else { return }
            _ = plannedNavigation.end(id: expectedID)
        })
    }
}
