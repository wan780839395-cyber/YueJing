import ReaderDomain
import SwiftUI
import UIKit

@MainActor
struct ContentView: View {
    @StateObject private var model: LibraryViewModel
    @StateObject private var readerRoutes = BookReadingRouteOwner()
    @State private var plannedNavigation = LibraryPlannedNavigation()
    @AppStorage(AppAppearance.storageKey) private var appAppearanceRawValue = AppAppearance.ink.rawValue
    @AppStorage(DeveloperMode.storageKey) private var developerMode = false
    @State private var selectedSection: LibrarySection = .shelf
    @State private var shelfQuery = LibraryShelfQuery()
    @State private var informationRoute: LibraryInformationRoute?
    @State private var displayedInformation: LibraryInformationPage = .diagnostics
    @Environment(\.colorScheme) private var colorScheme

    private var appAppearance: AppAppearance { AppAppearance.restored(from: appAppearanceRawValue) }
    private var appearance: LibraryAppearance {
        LibraryAppearance(colorScheme: colorScheme, appAppearance: appAppearance)
    }
    private var isReaderMounted: Bool { readerRoutes.presentation != nil }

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

    private var interactionPage: InteractionPage? {
        guard developerMode, informationRoute == nil else { return nil }
        if let reader = readerRoutes.presentation {
            switch reader.content {
            case .txt: return .txt
            case .epub: return .epub
            }
        }
        if plannedNavigation.activeRoute?.feature == .aiStory { return .lobby }
        switch selectedSection {
        case .shelf: return .shelf
        case .explore: return .explore
        case .settings: return .settings
        }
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
            }
        }
        .modifier(InteractionFrameLifecycle(page: interactionPage))
        .onChange(of: developerMode) { enabled in
            if !enabled {
                InteractionFrameRecorder.shared.stop(clear: true)
                if informationRoute?.page == .diagnostics { informationRoute = nil }
            }
        }
        .task { await model.start() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            Task { await model.releaseProcessingCache() }
        }
        .onChange(of: readerRoutes.presentation?.id) { id in
            if id == nil {
                #if DEBUG
                ReaderHitProbeStore.traceExit(.shelfObserved)
                #endif
                Task {
                    await model.reload()
                    #if DEBUG
                    ReaderHitProbeStore.traceExit(.shelfReloadFinished)
                    #endif
                }
            }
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
                canNavigate: canNavigateManagement,
                appearance: appearance,
                shelf: shelfContent,
                explore: LibraryExploreContent(
                    appearance: appearance,
                    canOpenFeatures: canChangeManagement,
                    onOpenFeature: openPlannedFeature
                ),
                settings: LibrarySettingsContent(appearance: appearance, options: managementOptions())
            )
            .navigationTitle(selectedSection == .shelf ? "" : selectedSection.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(
                (selectedSection == .shelf && !plannedNavigation.isActive && informationRoute == nil) ? .hidden : .visible,
                for: .navigationBar
            )
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .navigationDestination(isPresented: plannedFeaturePresentation) {
                switch plannedNavigation.displayedFeature {
                case .aiStory:
                    StoryLaunchView(
                        model: model,
                        appearance: appearance,
                        isRouteActive: plannedNavigation.activeRoute?.feature == .aiStory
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

    @ViewBuilder
    private func mountedReaderView(for route: BookReadingRoute) -> some View {
        Group {
            switch route.content {
            case .txt(let txtRoute):
                ReaderScreen(model: txtRoute.model, routeID: txtRoute.id) {
                    handleSavedReaderExit(routeID: txtRoute.id)
                }
            case .epub(let epubModel):
                EPUBReaderScreen(model: epubModel, routeID: route.id) {
                    handleSavedReaderExit(routeID: route.id)
                }
            }
        }
        .id(route.id)
        .environment(\.readingTimeBook, route.bookID)
    }

    private var shelfContent: some View {
        LibraryShelfContent(
            index: model.shelf,
            notice: model.notice,
            importing: model.importing,
            importPresentation: model.importPresentation,
            serviceUnavailable: model.service == nil,
            appearance: appearance,
            coverLoader: model.coverLoader,
            heroShelfFraction: { book in
                model.heroShelfFraction(for: book)
            },
            canImport: model.canBeginFileSelection && canChangeManagement,
            query: $shelfQuery,
            canManageBooks: canChangeManagement,
            onDeleteBook: { book in
                guard selectedSection == .shelf, canChangeManagement else { return }
                model.deleteBook(book)
            },
            onOpenBook: { book in
                openBookFromShelf(book)
            },
            onDismissNotice: { model.notice = nil },
            onCancelImport: { Task { await model.cancelImport() } },
            onRetry: { Task { await model.start() } },
            onImport: { model.beginFileSelection() }
        )
    }

    private func openBookFromShelf(_ book: LibraryBook) {
        guard canChangeManagement, let service = model.service else { return }
        readerRoutes.open(book: book, service: service)
    }

    private func handleSavedReaderExit(routeID: UUID) {
        guard readerRoutes.presentation?.id == routeID else { return }
        readerRoutes.finishExit(routeID)
        #if DEBUG
        if readerRoutes.presentation == nil { ReaderHitProbeStore.traceExit(.routeReleased) }
        #endif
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
