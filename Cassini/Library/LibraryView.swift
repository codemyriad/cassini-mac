// SPDX-License-Identifier: GPL-3.0-or-later
import QuartzCore
import SwiftUI
import CassiniLibrary

@MainActor @Observable
final class LibrarySidebarState {
    static let shared = LibrarySidebarState()
    var isVisible: Bool = true
}

struct LibraryView: View {
    @State private var search = LibrarySearchModel.shared
    @State private var trash = MeetingTrashCoordinator.shared
    @Environment(\.undoManager) private var undoManager
    @State private var exporter = MeetingExportCoordinator.shared
    @State private var bulkExporter = BulkZipExportCoordinator.shared
    @State private var recordingDetails = RecordingDetailsCoordinator.shared
    @State private var store = LibraryStore.shared
    @State private var sessionPlayback = SessionPlaybackController()
    @State private var navigation = MeetingNavigation.shared
    #if DEBUG
    @State private var searchFixturePrepared = false
    @State private var screenshotTestSheet = false
    #endif
    private static let narrowSidebarThreshold: CGFloat = 920
    /// D-1199 item 7 (L-108): docked and floating sidebars share one `sidebarColumn`
    /// and one `LibrarySearchField` component so both presentations match identically.
    private static let usesNativeSidebarSearch = false
    @State private var toolbarWidth: CGFloat = 1120
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var toolbarInSidebar = true
    @State private var userHidSidebar = false
    @State private var autoCollapsedSidebar = false
    @State private var floatingSidebarOpen = false
    @State private var floatingSidebarMounted = false
    @State private var floatingSidebarSlidIn = false
    @State private var contextMenuMeetingKey: String?
    @State private var sidebarHasContentBelow = false
    @State private var sidebarSearchPresented = false
    @State private var sidebarWidth: CGFloat = 390
    private var isNarrowWindow: Bool { toolbarWidth < Self.narrowSidebarThreshold }
    private var isFloatingSidebarVisible: Bool { isNarrowWindow && floatingSidebarOpen }
    private var isSidebarVisible: Bool { isNarrowWindow ? floatingSidebarOpen : (columnVisibility != .detailOnly) }
    private var showsToolbarInSidebar: Bool { toolbarInSidebar || (!isNarrowWindow && columnVisibility != .detailOnly) }
    private var floatingOverlayWidth: CGFloat { min(390, max(280, toolbarWidth - 60)) }
    private static let sidebarSlideAnimation: Animation = .easeInOut(duration: 0.45)
    private var showsEmbeddedSidebarSearch: Bool { true }
    @State private var recordCoordinator = RecordCoordinator.shared
    @State private var recorder = RecordingController.shared
    @State private var companionSetup = CompanionSetup.shared
    @State private var rename = MeetingRenameCoordinator.shared
    @State private var dateTime = MeetingDateTimeCoordinator.shared
    @State private var updates = ApplicationUpdates.shared
    @State private var speechModels = SpeechModelController.shared
    @State private var importer = LibraryImportCoordinator.shared
    @State private var dropState: LibraryDropState = .idle
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appearsActive) private var appearsActive
    private var legacyToolbarInactiveOpacity: Double {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return 1.0 }
        #endif
        return appearsActive ? 1.0 : 0.45
    }
    private var showsFirstRun: Bool {
        store.loaded && store.meetings.isEmpty && importer.transientItems.isEmpty && !store.offline
    }
    private var showsSplit: Bool { !navigation.loading && !search.visible && !showsFirstRun }
    private var recordingSelected: Bool {
        store.selected.map { $0.state.lifecycle != .saved } == true && !search.visible && !showsFirstRun
    }
    private var rootSurface: some View {
        GeometryReader { geometry in
            Group {
                if navigation.loading { ProgressView() }
                else if showsFirstRun {
                    LibraryFirstRunView(
                        root: store.context.root,
                        screenshot: store.context.screenshot,
                        dropState: dropState
                    ) {
                        sessionPlayback.stop()
                        RecordCoordinator.shared.request(parent: store.context.root)
                    }
                }
                else { split }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear { handleWindowWidthChange(geometry.size.width) }
                .onChange(of: geometry.size.width) { _, width in handleWindowWidthChange(width) }
        }
        .modifier(VoicesQuestionPresentation())
        .font(.system(size: 13))
        .safeAreaInset(edge:.bottom,spacing:0) {
            UpdateReadyFooter(updates:updates)
        }
        .safeAreaInset(edge:.top,spacing:0) {
            trashFailure

            if !store.context.screenshot && companionSetup.showLibraryState && showsSplit && !search.visible {
                BrowserConnectionStateView(identifier:"library-browser-status",presenter:.library)
                    .font(.system(size:11.5)).foregroundStyle(CassiniTheme.ink2).padding(.horizontal,18).padding(.vertical,8)
                    .background(CassiniTheme.paneGround, ignoresSafeAreaEdges: [])
            }
        }
        .task { await speechModels.refresh() }
        .onChange(of:scenePhase) { _, phase in
            if phase == .active { Task { await speechModels.refreshRecommendation() } }
        }
        .onChange(of: search.sidebarFocusRequest) { _, _ in
            handleSidebarSearchFocusRequest()
        }
        .onChange(of: columnVisibility) { _, newValue in
            if isNarrowWindow {
                if newValue != .detailOnly {
                    var reset = Transaction()
                    reset.disablesAnimations = true
                    withTransaction(reset) {
                        columnVisibility = .detailOnly
                    }
                    setFloatingSidebarOpen(!floatingSidebarOpen)
                }
            } else {
                autoCollapsedSidebar = false
                userHidSidebar = (newValue == .detailOnly)
                if newValue != .detailOnly {
                    toolbarInSidebar = true
                }
            }
            LibrarySidebarState.shared.isVisible = isSidebarVisible
        }
        .onChange(of: floatingSidebarOpen) { _, _ in
            LibrarySidebarState.shared.isVisible = isSidebarVisible
        }
        .onChange(of: search.query) { _, query in
            if !query.isEmpty {
                if !search.visible { search.open() }
                else { search.refresh() }
            } else if search.visible && !search.hasActiveFilters && !search.openedWithEmptyQuery {
                search.close()
            } else if search.visible {
                search.refresh()
            }
        }
        .onChange(of: search.visible) { _, visible in
            if !visible { sidebarSearchPresented = false }
        }
        .onChange(of: sidebarSearchPresented) { _, presented in
            if !presented && search.visible && search.query.isEmpty && !search.hasActiveFilters && !search.openedWithEmptyQuery {
                search.close()
            }
        }
    }

    private var chromeWrappedSurface: some View {
        rootSurface
            .frame(minWidth: 560, minHeight: 480)
            .modifier(LibraryWindowTitleModifier(
                savedDetail: navigation.savedDetail,
                showsFirstRun: showsFirstRun,
                searchVisible: search.visible,
                format: store.format
            ))
            .toolbar {
                if showsFirstRun {
                    ToolbarItem(placement:.automatic) { Spacer() }
                    ToolbarItem(id:"first-run-actions",placement:.primaryAction) { toolbarControl }
                }
            }
            .cassiniUnifiedToolbarChrome()
            .modifier(LegacyLibraryToolbarTransparencyModifier())
            .background(WindowAccessor { window in
                guard let window else { return }
                window.setAccessibilityIdentifier("cassini-library-window")
                window.backgroundColor = showsFirstRun ? NSColor(CassiniTheme.surface) : .windowBackgroundColor
                ScrollEdgeChrome.configureUnifiedWindow(window)
                #if compiler(>=6.2)
                if #available(macOS 26.0, *) {} else {
                    window.titlebarAppearsTransparent = true
                }
                #else
                window.titlebarAppearsTransparent = true
                #endif
                window.titleVisibility = .hidden
                RecordingConfirmation.attach(to: window)
                WindowClickAwayFocusController.attach(to: window) { endedControl in
                    if endedControl is NSSearchField,
                       search.visible,
                       search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       !search.hasActiveFilters {
                        search.close()
                    }
                }
                SpeakerEditorChrome.update(window,visible:rename.presentation == .speakers)
                #if DEBUG
                if store.loaded { ScreenshotFixture.prepareLibrary(window) }
                #endif
            })
            .disabled(rename.presentation == .speakers)
            .accessibilityHidden(rename.presentation == .speakers)
    }

    var body: some View {
        chromeWrappedSurface
        .overlay(alignment: .leading) {
            ZStack(alignment: .leading) {
                Group {
                    if isFloatingSidebarVisible {
                        Color.black.opacity(0.001)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .ignoresSafeArea(edges: [.horizontal, .bottom])
                            .contentShape(Rectangle())
                            .onTapGesture {
                                setFloatingSidebarOpen(false)
                            }
                            .accessibilityHidden(true)
                            .transition(.opacity)
                    }
                }
                .animation(Self.sidebarSlideAnimation, value: isFloatingSidebarVisible)

                if isNarrowWindow && floatingSidebarMounted {
                    let panelWidth = floatingOverlayWidth
                    let clipWidth = min(max(1, toolbarWidth - 1), panelWidth + 44)
                    ZStack(alignment: .leading) {
                        floatingSidebarPanel
                            .offset(x: floatingSidebarSlidIn ? 0 : -(panelWidth + 32))

                        FloatingSidebarSlideReadyProbe(
                            shouldTrigger: floatingSidebarOpen && !floatingSidebarSlidIn,
                            onReady: startFloatingSidebarSlideIn
                        )
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                    .frame(width: clipWidth, alignment: .leading)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .ignoresSafeArea(edges: .top)
                    .zIndex(1)
                    .allowsHitTesting(floatingSidebarOpen)
                    .accessibilityHidden(!floatingSidebarOpen)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .onExitCommand {
                if isFloatingSidebarVisible {
                    setFloatingSidebarOpen(false)
                }
            }
            .background(alignment: .topLeading) {
                if isFloatingSidebarVisible && !search.visible && search.query.isEmpty {
                    FloatingSidebarEscapeMonitor(isActive: true) {
                        setFloatingSidebarOpen(false)
                    }
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .disabled(rename.presentation == .speakers)
            .accessibilityHidden(rename.presentation == .speakers)
        }
        .overlay {
            if rename.presentation == .speakers {
                ZStack {
                    CassiniTheme.scrim.ignoresSafeArea().contentShape(Rectangle())
                    GeometryReader { geometry in
                        ScrollView {
                            SpeakerEditorView().padding(24)
                                .frame(maxWidth:.infinity)
                                .frame(minHeight:geometry.size.height)
                        }
                    }
                }
            }
        }
         .sheet(isPresented:Binding(get:{ rename.presentation == .sheet },set:{ if !$0 { rename.cancel() } })) {
            MeetingRenameView()
        }
        .sheet(isPresented:Binding(get:{ dateTime.showing },set:{ if !$0 { dateTime.cancel() } })) {
            MeetingDateTimeView()
        }
        .sheet(isPresented:$exporter.showing) { if let meeting = exporter.meeting { MeetingExportSheet(meeting:meeting) } }
        .sheet(isPresented:$recordingDetails.showing) { RecordingDetailsSheet() }
        .overlay(alignment:.bottom) { MeetingExportNotice() }
        .overlay(alignment:.bottom) { SpeakerEditFailureNotice() }
        .overlay(alignment:.bottom) { SpeakerEditToastView() }
        #if DEBUG
        .overlay(alignment:.topLeading) {
            if RecordingFixture.enabled {
                Text(CaptureNotifications.savedFixtureTitles.joined(separator:"\n")).font(.system(size:1))
                    .frame(width:1,height:1).opacity(0.01).accessibilityIdentifier("recording-notification-fixture")
            }
        }
        #endif
        .sheet(isPresented: $recordCoordinator.showingFirst) { RecordFirstView() }
        #if DEBUG
        .sheet(isPresented: $screenshotTestSheet) { TestRecordingView() }
        #endif
        .sheet(isPresented:Binding(get:{ companionSetup.presenter == .library },set:{ if !$0 { companionSetup.close() } })) { CompanionSetupView() }
        .onAppear {
            search.update(store.meetings)
            sessionPlayback.onFailure = { NSApp.presentError($0) }
            store.start()
            if navigation.detail == nil { openSelection() }
        }
        .onDisappear { rename.cancel(); dateTime.cancel(); sessionPlayback.stop(); navigation.back(); search.close() }
        .onChange(of: recorder.isSaving) { _,saving in
            if saving, let folder = recorder.directory { navigation.captureBeganSaving(at:folder) }
        }
        .onChange(of: search.visible) { _, visible in
            if !visible, navigation.detail == nil { openSelection() }
        }
        .onReceive(NotificationCenter.default.publisher(for: MeetingNavigation.returnToLibrarySelection)) { _ in
            openSelection(userInitiated: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .cassiniToggleSidebar)) { _ in
            toggleSidebar()
        }
        .onChange(of: store.selectedKeys) { _, _ in
            sessionPlayback.stop()
            openSelection()
        }
        .onChange(of: store.revision) { _, _ in
            search.update(store.meetings)
            if !store.offline { RecordingPageModel.reconcile(store.meetings) }
            sessionPlayback.reconcile(store.selected, offline: store.offline)
            navigation.update(store.meetings, offline: store.offline)
            if navigation.detail == nil { openSelection() }
            if recordCoordinator.openRecordingWhenReady, RecordingOverview.active,
               let current = store.meetings.first(where: { $0.libraryKey == RecordingOverview.directory?.lastPathComponent }) {
                recordCoordinator.openRecordingWhenReady = false; navigation.open(current)
            }
            #if DEBUG
            if store.context.screenshot, LibraryLaunchContext.argument("-CassiniScreenshot") == "recording", navigation.detail == nil,
               let meeting = store.meetings.first(where: { $0.state.lifecycle == .recording }) { navigation.open(meeting, frozen:true) }
            #endif
            #if DEBUG
            if store.context.screenshot, LibraryLaunchContext.argument("-CassiniScreenshot") == "search", !searchFixturePrepared {
                searchFixturePrepared = true
                search.query = "budget"; search.speaker = "Marta"; search.open()
            }
            if store.context.screenshot, LibraryLaunchContext.argument("-CassiniScreenshot") == "record-first", !recordCoordinator.showingFirst {
                recordCoordinator.showingFirst = true
            }
            if store.context.screenshot, LibraryLaunchContext.argument("-CassiniScreenshot") == "test-recording-testing", !screenshotTestSheet {
                TestRecordingController.shared.freezeForScreenshot(phase: .recording, elapsedMs: 3_000, heard: [.me], levels: [.me: 0.42, .others: 0])
                screenshotTestSheet = true
            }
            if store.context.screenshot, LibraryLaunchContext.argument("-CassiniScreenshot") == "test-recording-result", !screenshotTestSheet {
                TestRecordingController.shared.freezeForScreenshot(phase: .result, elapsedMs: 8_000, heard: [.me], levels: [:])
                screenshotTestSheet = true
            }
            if store.context.screenshot, LibraryLaunchContext.argument("-CassiniScreenshot") == "test-recording-refused", !screenshotTestSheet {
                TestRecordingController.shared.freezeRefusedForScreenshot()
                screenshotTestSheet = true
            }
            if store.context.screenshot, ["meeting","export","voices-question"].contains(LibraryLaunchContext.argument("-CassiniScreenshot") ?? ""), navigation.detail == nil,
               let meeting = store.visibleMeetings.first(where: { $0.title == (LibraryLaunchContext.argument("-CassiniScreenshot") == "export" ? "Budget review" : "Client call, Rossi & Partners") }) {
                store.selectedKey = meeting.libraryKey
                navigation.open(meeting,frozen:true)
                if LibraryLaunchContext.argument("-CassiniScreenshot") == "export" {
                    Task { @MainActor in
                        try? await Task.sleep(for:.milliseconds(300)); exporter.show(meeting)
                    }
                }
            }
            #endif
        }
        .onOpenURL { LegacyOpening.openDocument($0) }
        .overlay {
            let activeSidebarDropWidth: CGFloat? = {
                if showsFirstRun { return nil }
                if isFloatingSidebarVisible { return min(390, max(280, toolbarWidth - 60)) }
                if columnVisibility == .detailOnly { return nil }
                return sidebarWidth
            }()
            LibraryWindowDropDestination(
                state: $dropState,
                sidebarDropWidth: activeSidebarDropWidth,
                showsVisualStates: !navigation.loading,
                onDropFiles: { LegacyOpening.openDocuments($0) }
            )
            .accessibilityHidden(true)
        }
        .preferredColorScheme(LibraryLaunchContext.screenshotDark ? .dark : (store.context.screenshot ? .light : nil))
    }
    @ViewBuilder private var trashFailure: some View {
        if let meeting = trash.failure, (navigation.detail?.meeting.libraryKey ?? store.selectedKey) == meeting.libraryKey {
            HStack(spacing:12) {
                Text(UXText.text(trash.unsupported ? "meeting.trashUnsupported" : "meeting.trashFailed"))
                Spacer()
                if trash.unsupported {
                    Button(UXText.text("meeting.showInFiles")) { NSWorkspace.shared.activateFileViewerSelecting([meeting.folder]) }
                        .buttonStyle(PageSecondaryButtonStyle())
                } else {
                    Button(UXText.text("common.tryAgain")) { trash.move(meeting,undoManager:undoManager) }
                        .buttonStyle(PageSecondaryButtonStyle())
                        .disabled(!trash.canTrash(meeting))
                }
            }.padding(12).foregroundStyle(CassiniTheme.warnInk).background(CassiniTheme.warnTint, ignoresSafeAreaEdges: [])
                .accessibilityIdentifier("trash-failure")
        }
    }
    // Attention takes precedence while failures remain. Only reveal an imported
    // selection once its row is present in the watcher snapshot.
    private var importScrollTarget: String? {
        guard store.preferences.filter == .all else { return nil }
        if let failed = importer.transientItems.first(where: {
            if case .failed = $0.state { return true }; return false
        }) { return "import-" + failed.id }
        if let key = store.importedSelection, store.selectedKey == key,
           store.visibleMeetings.contains(where: { $0.libraryKey == key }) { return key }
        return nil
    }
    private var split: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarColumn(isFloating: false)
                .cassiniSidebarBackground()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebarWidth = $0 }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("library-split")).maxX } action: { maxX in
                    if columnVisibility == .detailOnly && toolbarInSidebar && maxX <= 1 {
                        toolbarInSidebar = false
                    }
                }
                .onDisappear {
                    if columnVisibility == .detailOnly && toolbarInSidebar {
                        toolbarInSidebar = false
                    }
                }
                .toolbar {
                    sidebarToolbar
                }
                .frame(minWidth: 390, idealWidth: 390, maxWidth: 420)
                .navigationSplitViewColumnWidth(min: 390, ideal: 390, max: 420)
        } detail: {
            let detailNoticeBackground = (navigation.savedDetail != nil || recordingSelected)
                ? CassiniTheme.meetingPageBackground
                : CassiniTheme.paneGround
            let showsDetailDropOverlay = !isSidebarVisible && dropState != .idle
            ZStack {
                VStack(spacing: 0) {
                    detailColumn
                        .safeAreaInset(edge: .top, spacing: 0) {
                            VStack(alignment: .leading, spacing: 0) {
                                ParakeetRecommendationView(afterFirst: true, horizontalPadding: 44, background: detailNoticeBackground)
                                ParakeetDefaultNotice(horizontalPadding: 44, background: detailNoticeBackground)
                            }
                        }
                #if DEBUG
                if RecordingFinalizationFixture.shared.waiting {
                    HStack {
                        Spacer()
                        Button("Finish fixture recording") { RecordingFinalizationFixture.shared.release() }
                            .accessibilityIdentifier("recording-fixture-finish")
                    }
                    .padding(8)
                }
                #endif
            }
                .opacity(showsDetailDropOverlay && dropState.dimsListContent ? 0.30 : 1.0)
                if showsDetailDropOverlay {
                    LibraryDropListOverlay(state: dropState, inset: 8)
                }
            }
            .accessibilityHidden(isFloatingSidebarVisible)
            .frame(minWidth: 520)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth in
                if columnVisibility == .detailOnly && toolbarInSidebar && detailWidth >= toolbarWidth - 1 {
                    #if compiler(>=6.2)
                    if #available(macOS 26.0, *) {} else {
                        toolbarInSidebar = false
                    }
                    #else
                    toolbarInSidebar = false
                    #endif
                }
            }
            .toolbar {
                detailToolbar
            }
        }
        .coordinateSpace(name: "library-split")
        .modifier(ConditionalNativeSidebarSearch(
            enabled: Self.usesNativeSidebarSearch,
            query: $search.query,
            isPresented: $sidebarSearchPresented,
            prompt: UXText.text("search.field.placeholder")
        ))
    }

    private func handleSidebarSearchFocusRequest() {
        var presentation = LibrarySidebarSearchPresentation(
            floatingSidebarOpen: floatingSidebarOpen,
            userHidSidebar: userHidSidebar,
            showsSplitSidebar: columnVisibility != .detailOnly,
            sidebarSearchPresented: sidebarSearchPresented
        )
        let target = presentation.requestFocus(isNarrowWindow: isNarrowWindow)
        if presentation.floatingSidebarOpen != floatingSidebarOpen {
            setFloatingSidebarOpen(presentation.floatingSidebarOpen)
        }
        userHidSidebar = presentation.userHidSidebar
        if presentation.showsSplitSidebar && !isNarrowWindow {
            toolbarInSidebar = true
            columnVisibility = .all
        }
        sidebarSearchPresented = presentation.sidebarSearchPresented
        if target == .nativeSearchField {
            DispatchQueue.main.async {
                SidebarSearchFocus.focusLibrarySearchField()
            }
        }
    }

    private func handleWindowWidthChange(_ width: CGFloat) {
        let wasNarrow = toolbarWidth < Self.narrowSidebarThreshold
        toolbarWidth = width
        let nowNarrow = width < Self.narrowSidebarThreshold
        if nowNarrow {
            if columnVisibility != .detailOnly {
                autoCollapsedSidebar = true
                columnVisibility = .detailOnly
            }
            toolbarInSidebar = false
        } else if wasNarrow {
            if floatingSidebarOpen || floatingSidebarMounted {
                floatingSidebarOpen = false
                floatingSidebarMounted = false
                floatingSidebarSlidIn = false
                userHidSidebar = false
                autoCollapsedSidebar = false
                toolbarInSidebar = true
                columnVisibility = .all
            } else if !userHidSidebar && autoCollapsedSidebar {
                autoCollapsedSidebar = false
                toolbarInSidebar = true
                columnVisibility = .all
            }
        }
        LibrarySidebarState.shared.isVisible = isSidebarVisible
    }

    private func setFloatingSidebarOpen(_ open: Bool) {
        if open {
            guard isNarrowWindow else { return }
            floatingSidebarOpen = true
            if !floatingSidebarMounted {
                var mount = Transaction()
                mount.disablesAnimations = true
                withTransaction(mount) {
                    floatingSidebarSlidIn = false
                    floatingSidebarMounted = true
                }
            } else {
                withAnimation(Self.sidebarSlideAnimation) {
                    floatingSidebarSlidIn = true
                }
            }
        } else {
            floatingSidebarOpen = false
            guard floatingSidebarMounted else {
                floatingSidebarSlidIn = false
                return
            }
            withAnimation(Self.sidebarSlideAnimation) {
                floatingSidebarSlidIn = false
            } completion: {
                if !floatingSidebarOpen {
                    floatingSidebarMounted = false
                }
            }
        }
    }

    private func startFloatingSidebarSlideIn() {
        guard isNarrowWindow, floatingSidebarMounted, floatingSidebarOpen, !floatingSidebarSlidIn else { return }
        withAnimation(Self.sidebarSlideAnimation) {
            floatingSidebarSlidIn = true
        }
    }

    private func toggleSidebar() {
        guard !showsFirstRun else { return }
        if isNarrowWindow {
            setFloatingSidebarOpen(!floatingSidebarOpen)
        } else if columnVisibility == .detailOnly {
            toolbarInSidebar = true
            withAnimation(Self.sidebarSlideAnimation) {
                columnVisibility = .all
            }
        } else {
            withAnimation(Self.sidebarSlideAnimation) {
                columnVisibility = .detailOnly
            } completion: {
                if columnVisibility == .detailOnly && toolbarInSidebar {
                    toolbarInSidebar = false
                }
            }
        }
    }

    private var floatingSidebarPanel: some View {
        let overlayWidth = floatingOverlayWidth
        return VStack(spacing: 0) {
            sidebarColumn(isFloating: true)
                .padding(.top, 44)
        }
        .frame(width: overlayWidth)
        .frame(maxHeight: .infinity)
        .modifier(FloatingSidebarGlassModifier(cornerRadius: 16))
        .shadow(color: CassiniTheme.shadow, radius: 18, x: 0, y: 6)
        .padding(8)
        .onExitCommand {
            setFloatingSidebarOpen(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(floatingSidebarOpen ? "floating-sidebar" : "")
    }

    private var showsLiveToolbarPill: Bool {
        RecordingOverview.active || RecordingOverview.saving
            || store.meetings.contains(where: { $0.state.lifecycle == .recording })
    }

    private var standardToolbarPillHeight: CGFloat {
        if #available(macOS 26.0, *) { return 36 }
        return 28
    }

    /// On macOS 15, SwiftUI's NSToolbarItemViewer copies a direct child Button's
    /// accessibilityIdentifier onto both the viewer and inner NSButton (2 hittable matches).
    /// Wrapping in HStack(spacing: 0) on macOS 15 avoids the duplicate AX node while keeping
    /// pure standalone ToolbarItem Buttons on macOS 26+.
    @ViewBuilder
    private func toolbarButtonContainer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if #available(macOS 26.0, *) {
            content()
        } else {
            HStack(spacing: 0) {
                content()
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("")
        }
    }

    private var sidebarImportButton: some View {
        let enabled = !LibraryMoveCoordinator.shared.busy && LibraryLocationModel.shared.available
        return toolbarButtonContainer {
            Button {
                LegacyOpening.chooseDocuments()
            } label: {
                ImportTrayIcon(size: 15, strokeWidth: 1.8)
                    .opacity(legacyToolbarInactiveOpacity)
            }
            .disabled(!enabled)
            .help(UXText.text("import.action"))
            .accessibilityLabel(UXText.text("import.action"))
            .accessibilityIdentifier("toolbar-import")
        }
    }

    @ViewBuilder
    private var sidebarRecordToolbarButton: some View {
        let enabled = RecordingOverview.canStart
        let title = UXText.text("common.record")
        let action = {
            sessionPlayback.stop()
            RecordCoordinator.shared.request(parent: store.context.root)
        }

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            Button(action: action) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(enabled ? CassiniTheme.onRecord : CassiniTheme.ink3)
                        .frame(width: 7, height: 7)
                    Text(title)
                        .fontWeight(.semibold)
                }
            }
            .tint(CassiniTheme.record)
            .buttonStyle(.glassProminent)
            .disabled(!enabled)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityIdentifier("toolbar-record")
        } else {
            legacyMacRecordToolbarButton(enabled: enabled, title: title, action: action)
        }
        #else
        legacyMacRecordToolbarButton(enabled: enabled, title: title, action: action)
        #endif
    }

    private func legacyMacRecordToolbarButton(enabled: Bool, title: String, action: @escaping () -> Void) -> some View {
        toolbarButtonContainer {
            Button(action: action) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(enabled ? CassiniTheme.onRecord : CassiniTheme.ink3)
                        .frame(width: 7, height: 7)
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(enabled ? CassiniTheme.onRecord : CassiniTheme.ink3)
                }
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: standardToolbarPillHeight)
                .background(enabled ? CassiniTheme.record : CassiniTheme.neutralPillFill, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityIdentifier("toolbar-record")
        }
    }

    /// Option E (Alex, 3 Dec; D-1199 items 20–22): keep macOS's own sidebar button.
    /// While the sidebar is docked and open (and while it finishes sliding closed), Import and Record
    /// (or the live pill) sit in the sidebar's part of the toolbar right after the system button
    /// (followed by a flexible spacer).
    @ToolbarContentBuilder
    private var sidebarToolbar: some ToolbarContent {
        if showsToolbarInSidebar {
            ToolbarItem(placement: .primaryAction) {
                sidebarImportButton
            }
            if showsLiveToolbarPill {
                #if compiler(>=6.2)
                if #available(macOS 26.0, *) {
                    ToolbarItem(placement: .primaryAction) {
                        liveRecordingToolbarControl(height: standardToolbarPillHeight)
                            .padding(.leading, 3)
                    }
                    .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .primaryAction) {
                        liveRecordingToolbarControl(height: standardToolbarPillHeight)
                    }
                }
                #else
                ToolbarItem(placement: .primaryAction) {
                    liveRecordingToolbarControl(height: standardToolbarPillHeight)
                }
                #endif
            } else {
                ToolbarItem(placement: .primaryAction) {
                    sidebarRecordToolbarButton
                }
            }
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.flexible, placement: .primaryAction)
            } else {
                ToolbarItem(placement: .primaryAction) {
                    Spacer()
                }
            }
            #else
            ToolbarItem(placement: .primaryAction) {
                Spacer()
            }
            #endif
        }
    }

    /// While the sidebar is closed or floating (`columnVisibility == .detailOnly`) after any close
    /// slide completes, Import and Record (or the live pill) sit right after the system sidebar
    /// button in the main toolbar.
    @ToolbarContentBuilder
    private var leadingLibraryToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            sidebarImportButton
        }
        if showsLiveToolbarPill {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .navigation) {
                    liveRecordingToolbarControl(height: standardToolbarPillHeight)
                        .padding(.leading, 3)
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .navigation) {
                    liveRecordingToolbarControl(height: standardToolbarPillHeight)
                }
            }
            #else
            ToolbarItem(placement: .navigation) {
                liveRecordingToolbarControl(height: standardToolbarPillHeight)
            }
            #endif
        } else {
            ToolbarItem(placement: .navigation) {
                sidebarRecordToolbarButton
            }
        }
    }

    private func liveRecordingToolbarControl(height: CGFloat) -> some View {
        let compact = height <= 24
        let innerHeight = max(18, height - 6)
        return Group {
            if RecordingOverview.active {
                LiveRecordingPill(
                    started: RecordingOverview.startedAt ?? Date(),
                    microphone: RecordingOverview.levels["microphone", default: 0],
                    output: RecordingOverview.levels["output", default: 0],
                    height: height
                )
            } else if RecordingOverview.saving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(UXText.text("states.badge.saving"))
                        .font(.system(size: compact ? 12 : 13, weight: .semibold))
                        .foregroundStyle(CassiniTheme.ink2)
                }
                .padding(.horizontal, compact ? 10 : 14)
                .frame(height: height)
                .background(CassiniTheme.neutralPillFill, in: Capsule())
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("toolbar-saving")
            } else if let live = store.meetings.first(where: { $0.state.lifecycle == .recording }) {
                HStack(spacing: 6) {
                    Circle().fill(CassiniTheme.recordInk).frame(width: compact ? 7 : 8, height: compact ? 7 : 8)
                    Text(LibraryFormat.liveBadge(live.state.liveMs ?? 0))
                        .font(.system(size: compact ? 12 : 13, weight: .semibold))
                        .monospacedDigit().foregroundStyle(CassiniTheme.recordInk)
                    Text(UXText.text("common.stop"))
                        .font(.system(size: compact ? 11 : 12, weight: .semibold))
                        .foregroundStyle(CassiniTheme.onRecord)
                        .padding(.horizontal, compact ? 8 : 12)
                        .frame(height: innerHeight)
                        .background(CassiniTheme.record, in: Capsule())
                }
                .fixedSize()
                .padding(.leading, compact ? 8 : 12)
                .padding(.trailing, 3)
                .frame(height: height)
                .background(CassiniTheme.recordTint, in: Capsule())
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("toolbar-live-pill")
            }
        }
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    private var displayedSearchPreviewMeeting: LibraryMeeting? {
        guard search.visible, let hit = search.selected else { return nil }
        return search.meeting(hit)
    }

    private var detailToolbarTarget: LibraryDetailToolbarTarget {
        LibraryDetailToolbarTarget.resolve(
            searchVisible: search.visible,
            searchPreviewMeeting: displayedSearchPreviewMeeting,
            savedDetailMeeting: navigation.savedDetail?.meeting,
            recordingSelected: recordingSelected,
            selectedMeeting: store.selected
        )
    }

    @ViewBuilder
    private func detailMeetingActionButtons(for meeting: LibraryMeeting, allowTrash: Bool, exportDisabled: Bool) -> some View {
        let starred = store.isStarred(meeting)
        Button {
            store.toggleStar(meeting)
        } label: {
            Image(systemName: starred ? "star.fill" : "star")
                .opacity(legacyToolbarInactiveOpacity)
        }
        .help(UXText.text(starred ? "meeting.unstar" : "meeting.star"))
        .accessibilityLabel(UXText.text(starred ? "meeting.unstar" : "meeting.star"))
        .accessibilityIdentifier("meeting-star")

        Button {
            exporter.show(meeting)
        } label: {
            Image(systemName: "square.and.arrow.up")
                .opacity(legacyToolbarInactiveOpacity)
        }
        .disabled(exportDisabled || !MeetingExportCoordinator.canExport(meeting))
        .help(UXText.text("common.exportEllipsis"))
        .accessibilityLabel(UXText.text("common.exportEllipsis"))
        .accessibilityIdentifier("meeting-export")

        if allowTrash {
            Button {
                store.selectedKey = meeting.libraryKey
                trash.move(meeting, undoManager: undoManager ?? NSApp.keyWindow?.undoManager)
            } label: {
                Image(systemName: "trash")
                    .opacity(legacyToolbarInactiveOpacity)
            }
            .disabled(!trash.canTrash(meeting))
            .help(UXText.text("common.moveToTrash"))
            .accessibilityLabel(UXText.text("common.moveToTrash"))
            .accessibilityIdentifier("meeting-trash")
        }
    }

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        let target = detailToolbarTarget
        if !showsToolbarInSidebar {
            leadingLibraryToolbar
        }
        detailCompactHeaderToolbarItem(for: target)
        detailToolbarSpacer
        detailFindToolbarItem(for: target)
        detailActionToolbarItem(for: target)
    }

    @ToolbarContentBuilder
    private func detailCompactHeaderToolbarItem(for target: LibraryDetailToolbarTarget) -> some ToolbarContent {
        if target.showsCompactHeader, let detail = navigation.savedDetail,
           !isFloatingSidebarVisible, detail.compactHeaderProgress > 0.001 {
            let title = detail.meeting.title ?? UXText.text("library.untitled")
            let subtitle = store.format.previewSubtitle(
                detail.meeting.meetingTime,
                durationMs: detail.meeting.durationMs,
                received: detail.meeting.state.origin == .received,
                transcribedOnAnotherDevice: detail.meeting.transcribedOnAnotherDevice
            )
            let titleMaxWidth: CGFloat = toolbarWidth < 660 ? 110 : toolbarWidth < 960 ? 180 : 320
            // Item 25: 44 pt from sidebar edge when docked (32 pt + ~12 pt detail toolbar margin),
            // 12 pt after Record when closed (4 pt + ~8 pt toolbar spacing). Animated with sidebar slide.
            let leadingInset: CGFloat = columnVisibility == .detailOnly ? 4 : 32
            // Item 24 (approved fallback) & Item 25: scroll-driven opacity + 6 pt rise.
            // Item isn't mounted when hidden (progress == 0 or floating sidebar open) so it takes no toolbar width.
            let progress = detail.compactHeaderProgress
            let titleView = MeetingWindowTitleView(
                title: title,
                subtitle: subtitle,
                canRename: rename.canRename(detail.meeting),
                maxWidth: titleMaxWidth,
                onCommit: { newTitle in rename.renameInline(detail.meeting, to: newTitle) }
            )
            .padding(.leading, leadingInset)
            .animation(Self.sidebarSlideAnimation, value: columnVisibility)
            .opacity(progress)
            .offset(y: (1 - progress) * 6)
            .allowsHitTesting(progress > 0.01)
            .accessibilityHidden(progress <= 0.01)

            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .navigation) {
                    titleView
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .navigation) {
                    titleView
                }
            }
            #else
            ToolbarItem(placement: .navigation) {
                titleView
            }
            #endif
        }
    }

    @ToolbarContentBuilder
    private var detailToolbarSpacer: some ToolbarContent {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        } else {
            ToolbarItem(placement: .automatic) { Spacer() }
        }
        #else
        ToolbarItem(placement: .automatic) { Spacer() }
        #endif
    }

    @ToolbarContentBuilder
    private func detailFindToolbarItem(for target: LibraryDetailToolbarTarget) -> some ToolbarContent {
        if target.showsFindAction, let detail = navigation.savedDetail {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if detail.find.visible { detail.find.close() }
                    else { detail.focusFind() }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .opacity(legacyToolbarInactiveOpacity)
                }
                .help("\(UXText.text("meeting.find.placeholder")) (⌘F)")
                .accessibilityLabel(UXText.text("meeting.find.placeholder"))
                .accessibilityIdentifier("meeting-find-button")
            }
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            #endif
        }
    }

    private func recordingMoreActionsButton(for meeting: LibraryMeeting) -> some View {
        let starTitle = UXText.text(store.isStarred(meeting) ? "meeting.unstar" : "meeting.star")
        let detailsTitle = UXText.text("details.menu")
        return LibraryToolbarAction(
            title: "",
            label: UXText.text("meeting.moreActions"),
            identifier: "recording-more-actions",
            style: .more,
            menu: {
                let entries: [LibraryToolbarAction.MenuEntry] = [
                    LibraryToolbarAction.MenuEntry(title: starTitle, identifier: "recording-star") {
                        store.toggleStar(meeting)
                    },
                    LibraryToolbarAction.MenuEntry(title: detailsTitle, identifier: "recording-details") {
                        recordingDetails.show(meeting)
                    }
                ]
                return LibraryToolbarAction.menu(entries)
            }
        ) {}
    }

    private func detailMeetingActionConfig(for target: LibraryDetailToolbarTarget) -> (meeting: LibraryMeeting, allowTrash: Bool, exportDisabled: Bool)? {
        switch target {
        case .savedDetail(let meeting):
            return (meeting, true, false)
        case .searchPreview(let meeting):
            return (meeting, false, search.searching)
        case .recording, .none:
            return nil
        }
    }

    private func recordingActionMeeting(for target: LibraryDetailToolbarTarget) -> LibraryMeeting? {
        if case .recording(let meeting) = target { return meeting }
        return nil
    }

    @ToolbarContentBuilder
    private func detailActionToolbarItem(for target: LibraryDetailToolbarTarget) -> some ToolbarContent {
        if let config = detailMeetingActionConfig(for: target) {
            ToolbarItemGroup(placement: .primaryAction) {
                detailMeetingActionButtons(
                    for: config.meeting,
                    allowTrash: config.allowTrash,
                    exportDisabled: config.exportDisabled
                )
            }
        }
        if let meeting = recordingActionMeeting(for: target) {
            ToolbarItem(placement: .primaryAction) {
                recordingMoreActionsButton(for: meeting)
            }
        }
    }

    @ViewBuilder
    private func sidebarTopHeader(isFloating: Bool) -> some View {
        let activeFloating = isNarrowWindow && floatingSidebarOpen
        VStack(spacing: 0) {
            if showsEmbeddedSidebarSearch {
                LibrarySearchField(
                    text: $search.query,
                    large: false,
                    focusRequest: isFloating == activeFloating ? search.focusRequest : 0,
                    onChange: {
                        if !search.query.isEmpty {
                            if !search.visible { search.open() }
                            else { search.refresh() }
                        } else if search.visible && !search.hasActiveFilters && !search.openedWithEmptyQuery {
                            search.close()
                        } else if search.visible {
                            search.refresh()
                        }
                    },
                    onCancel: {
                        let hadQueryOrSearch = !search.query.isEmpty || search.visible
                        search.close()
                        if isFloating && !hadQueryOrSearch {
                            setFloatingSidebarOpen(false)
                        }
                    }
                )
                .frame(height: 28)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 6)
            }
            if !search.visible {
                HStack {
                    LibraryFilterSegmentedControl(selection: $store.preferences.filter)
                        .fixedSize()
                        .onChange(of: store.preferences.filter) { _, _ in
                            store.selectedKeys.formIntersection(Set(store.visibleMeetings.map(\.libraryKey)))
                        }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 6)
            }
        }
    }

    private func sidebarColumn(isFloating: Bool) -> some View {
        ZStack {
            Group {
                if search.visible {
                    LibrarySearchSidebarContent(
                        format: store.format,
                        showEmbeddedField: false,
                        onPickResult: {
                            var presentation = LibrarySidebarSearchPresentation(
                                floatingSidebarOpen: floatingSidebarOpen,
                                userHidSidebar: userHidSidebar,
                                showsSplitSidebar: columnVisibility != .detailOnly,
                                sidebarSearchPresented: sidebarSearchPresented
                            )
                            presentation.didPickSearchResult()
                            if presentation.floatingSidebarOpen != floatingSidebarOpen {
                                setFloatingSidebarOpen(presentation.floatingSidebarOpen)
                            }
                        }
                    )
                } else {
                    libraryListSidebarColumn
                }
            }
            .modifier(SidebarTopControlsModifier {
                sidebarTopHeader(isFloating: isFloating)
            })
            .opacity(dropState.dimsListContent ? 0.30 : 1.0)

            LibraryDropListOverlay(state: dropState, inset: 4)
        }
    }

    private func dayHeaderRow(title: String, identifier: String, isFirst: Bool) -> some View {
        // Item 30: first date stays ~20 pt below All/Starred; subsequent dates 24 pt above, 9 pt below.
        Text(title)
            .font(.system(size: 11.5, weight: .bold))
            .foregroundStyle(CassiniTheme.ink2)
            .textCase(nil)
            .accessibilityIdentifier(identifier)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
            .padding(.trailing, 10)
            .padding(.top, isFirst ? 10 : 18)
            .padding(.bottom, 5.5)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            .selectionDisabled(true)
    }

    private var libraryListSidebarColumn: some View {
        let todayTitle = UXText.text("format.today")
        let firstGroupIsToday = store.groups.first?.title == todayTitle
        let hasLeadingImportSection = store.preferences.filter == .all && !importer.transientItems.isEmpty && !firstGroupIsToday
        let showsStarredEmpty = store.preferences.filter == .starred && store.visibleMeetings.isEmpty
        return ScrollViewReader { proxy in
            ZStack {
                List(selection: Binding(get: { store.selectedKeys }, set: {
                    let changed = $0 != store.selectedKeys
                    store.selectedKeys = $0
                    if changed, let window = NSApp.keyWindow,
                       LibraryKeyboardMenu.hasListFocus(in: window) {
                        openSelection(userInitiated: true)
                    }
                })) {
                    if hasLeadingImportSection {
                        dayHeaderRow(title: todayTitle, identifier: "library-day-header-importing", isFirst: true)
                        ForEach(importer.transientItems) { item in
                            transientImportRow(item)
                        }
                    }
                    ForEach(Array(store.groups.enumerated()), id: \.element.id) { groupIndex, group in
                        dayHeaderRow(
                            title: group.title,
                            identifier: "library-day-header-" + (group.meetings.first?.libraryKey ?? "empty"),
                            isFirst: groupIndex == 0 && !hasLeadingImportSection
                        )
                        if store.preferences.filter == .all && groupIndex == 0 && firstGroupIsToday {
                            ForEach(importer.transientItems) { item in
                                transientImportRow(item)
                            }
                        }
                        ForEach(group.meetings, id: \.libraryKey) { meeting in
                            row(meeting)
                                .accessibilityIdentifier("meeting-" + meeting.libraryKey)
                                .tag(meeting.libraryKey).id(meeting.libraryKey)
                                .background {
                                    LibraryRowOpenAnchor(
                                        rowKey: meeting.libraryKey,
                                        open: {
                                            guard !LibraryMoveCoordinator.shared.busy else { return }
                                            readTranscript(meeting)
                                        },
                                        isEnabled: rename.presentation != .speakers,
                                        menuAccessibilityLabel: UXText.text("meeting.moreActions"),
                                        menuAccessibilityIdentifier: "meeting-menu-" + meeting.libraryKey,
                                        buildContextMenu: {
                                            LibraryKeyboardMenu.buildContextMenu(
                                                for: meeting,
                                                trash: trash,
                                                undo: undoManager,
                                                forKeyboard: false
                                            )
                                        },
                                        onContextMenuOpenChanged: { open in
                                            if open {
                                                contextMenuMeetingKey = meeting.libraryKey
                                            } else if contextMenuMeetingKey == meeting.libraryKey {
                                                contextMenuMeetingKey = nil
                                            }
                                        }
                                    )
                                    .accessibilityIdentifier("meeting-menu-" + meeting.libraryKey)
                                    if store.primarySelectedKey == meeting.libraryKey { LibraryMenuAnchor() }
                                }
                                .accessibilityAction(named: UXText.text("meeting.moreActions")) {
                                    LibraryRowOpenAnchor.performShowMenu(forKey: meeting.libraryKey)
                                }
                                .simultaneousGesture(TapGesture().onEnded {
                                    if NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
                                        store.selectedKey = meeting.libraryKey
                                        openSelection(userInitiated: true)
                                        if floatingSidebarOpen {
                                            setFloatingSidebarOpen(false)
                                        }
                                        LibraryKeyboardMenu.focusList()
                                        DispatchQueue.main.async { LibraryKeyboardMenu.focusList() }
                                    }
                                })
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .listRowInsets(EdgeInsets(top: 3.5, leading: 4, bottom: 3.5, trailing: 4))
                        }
                    }
                    if !store.meetings.isEmpty, store.meetings.allSatisfy({ $0.state.origin == .received }) {
                        Text(UXText.text("received.libraryHint")).font(.system(size: 11.5)).foregroundStyle(CassiniTheme.ink2)
                            .padding(.horizontal, 10)
                            .listRowBackground(Color.clear).listRowSeparator(.hidden)
                            .selectionDisabled(true)
                    }
                }
                .listStyle(.plain)
                .contentMargins(.horizontal, 0, for: .scrollContent)
                .scrollContentBackground(.hidden)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentSize.height - geometry.visibleRect.maxY > 1
                } action: { _, hasBelow in
                    if sidebarHasContentBelow != hasBelow {
                        sidebarHasContentBelow = hasBelow
                    }
                }
                .modifier(SidebarBottomScrollEdgeModifier(hasContentBelow: sidebarHasContentBelow))
                .accessibilityLabel(UXText.text("library.listPane.a11y"))
                .modifier(SidebarDropFooterModifier {
                    LibraryDropHintFooter(entered: dropState.showsWindowOutline)
                })

                // Item 29: centred Starred empty state (28 pt star outline in ink-3, 15 pt semibold text).
                if showsStarredEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "star")
                            .font(.system(size: 28, weight: .regular))
                            .foregroundStyle(CassiniTheme.ink3)
                            .accessibilityHidden(true)
                        Text(UXText.mac("library.starred.empty"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(CassiniTheme.ink)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("library-starred-empty")
                }
            }
            .onChange(of: importScrollTarget, initial: true) { _, target in
                if let target {
                    proxy.scrollTo(target, anchor: .center)
                    store.consumeImportedSelection(target)
                }
            }
        }
    }

    @ViewBuilder
    private var detailColumn: some View {
        if search.visible, let hit = search.selected, let meeting = search.meeting(hit) {
            LibrarySearchPreviewPane(hit: hit, meeting: meeting, format: store.format)
        } else if let detail = navigation.savedDetail {
            MeetingView(model: detail, format: store.format).id(ObjectIdentifier(detail))
        } else if let meeting = store.selected, meeting.state.lifecycle != .saved {
            RecordingPageView(meeting: meeting, format: store.format).id(meeting.libraryKey)
        } else if navigation.loading {
            VStack(spacing: 0) {
                if CaptureCollection.shared.hasFailure {
                    CaptureFailureBanner()
                        .padding(.horizontal, 44)
                        .padding(.top, 12)
                }
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CassiniTheme.paneGround)
        } else if store.selectedKeys.count > 1 {
            VStack(spacing: 0) {
                if CaptureCollection.shared.hasFailure {
                    CaptureFailureBanner()
                        .padding(.horizontal, 44)
                        .padding(.top, 12)
                }
                Spacer()
                Button(UXText.text("export.zip.selected")) { bulkExporter.exportSelected() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!bulkExporter.canExportSelected)
                    .accessibilityIdentifier("preview-export-selected-zip")
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CassiniTheme.paneGround)
        } else {
            VStack(spacing: 0) {
                if CaptureCollection.shared.hasFailure {
                    CaptureFailureBanner()
                        .padding(.horizontal, 44)
                        .padding(.top, 12)
                }
                VStack(spacing: 12) {
                    Text(UXText.text("meeting.emptySelection"))
                        .foregroundStyle(CassiniTheme.ink2)
                        .accessibilityIdentifier("meeting-empty-selection")
                    if !isSidebarVisible {
                        Button {
                            toggleSidebar()
                        } label: {
                            Label(UXText.mac("meeting.showMeetings"), systemImage: "sidebar.left")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .clipShape(Capsule())
                        .help("\(UXText.mac("meeting.showMeetings")) (⌃⌘S)")
                        .accessibilityIdentifier("meeting-show-meetings")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CassiniTheme.paneGround)
        }
    }
    private func transientImportRow(_ item: LibraryImportCoordinator.TransientItem) -> some View {
        LibraryTransientImportRowView(
            item: item,
            format: store.format,
            isAnimatingBadges: !store.context.screenshot && scenePhase == .active,
            onDismiss: { importer.dismissTransientItem(item.id) }
        )
    }
    private var toolbarControl: some View {
        HStack(spacing: 4) {
            LibraryImportHeaderButton(
                enabled: !LibraryMoveCoordinator.shared.busy && LibraryLocationModel.shared.available
            ) {
                LegacyOpening.chooseDocuments()
            }
            if RecordingOverview.active, let started = RecordingOverview.startedAt {
                LiveRecordingPill(started: started, microphone: RecordingOverview.levels["microphone", default: 0], output: RecordingOverview.levels["output", default: 0])
            } else if RecordingOverview.saving {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(UXText.text("states.badge.saving")).fontWeight(.semibold).foregroundStyle(CassiniTheme.ink2)
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(CassiniTheme.neutralPillFill, in: Capsule())
                .accessibilityElement(children:.contain)
                .accessibilityIdentifier("toolbar-saving")
            } else if let live = store.meetings.first(where: { $0.state.lifecycle == .recording }) {
                // Read-only header placeholder until UX5 owns transport/levels.
                HStack(spacing: 8) {
                    Circle().fill(CassiniTheme.recordInk).frame(width: 8, height: 8)
                    Text(LibraryFormat.liveBadge(live.state.liveMs ?? 0)).fontWeight(.semibold).monospacedDigit().foregroundStyle(CassiniTheme.recordInk)
                    VStack(spacing: 3) {
                        Capsule().fill(CassiniTheme.recordInk.opacity(0.6)).frame(width: 24, height: 4)
                        Capsule().fill(CassiniTheme.recordInk.opacity(0.3)).frame(width: 24, height: 4)
                    }.accessibilityHidden(true)
                    Text(UXText.text("common.stop")).font(.system(size: 12, weight: .semibold)).foregroundStyle(CassiniTheme.onRecord)
                        .padding(.horizontal, 12).frame(height: 26).background(CassiniTheme.record, in: Capsule())
                }.fixedSize().padding(.leading, 13).padding(.trailing, 4).frame(height: 34).background(CassiniTheme.recordTint, in: Capsule())
            } else if !showsFirstRun || search.visible {
                let title = UXText.text("common.record")
                LibraryToolbarAction(title: title, label: title, identifier: "toolbar-record", style: .record, enabled: RecordingOverview.canStart) {
                    sessionPlayback.stop(); RecordCoordinator.shared.request(parent: store.context.root)
                }.frame(minWidth: 90).fixedSize(horizontal: true, vertical: false)
            }
        }.accessibilityElement(children: .contain)
    }
    private func row(_ meeting: LibraryMeeting) -> some View {
        LibraryMeetingRowView(
            meeting: meeting,
            isSelected: store.selectedKeys.contains(meeting.libraryKey),
            isContextMenuTarget: false,
            isStarred: store.isStarred(meeting),
            format: store.format,
            isAnimatingBadges: !store.context.screenshot && scenePhase == .active
        )
    }
    private func openSelection(userInitiated: Bool = false) {
        guard !search.visible, store.loaded, !LibraryMoveCoordinator.shared.busy, !trash.busy else { return }
        if navigation.detail?.fileURL != nil && !userInitiated { return }
        if let meeting = store.selected {
            #if DEBUG
            if store.context.screenshot, navigation.detail == nil,
               ["meeting", "export", "recording"].contains(LibraryLaunchContext.argument("-CassiniScreenshot") ?? "") { return }
            #endif
            if meeting.state.lifecycle == .saving {
                sessionPlayback.stop()
                navigation.back()
            } else if navigation.detail?.meeting.libraryKey != meeting.libraryKey {
                sessionPlayback.stop()
                navigation.open(meeting, frozen: store.context.screenshot, activate: false)
            }
        } else if store.selectedKeys.count > 1 || store.selectedKeys.isEmpty { navigation.back() }
    }

    private func readTranscript(_ meeting: LibraryMeeting) {
        sessionPlayback.stop(); navigation.open(meeting)
    }
}

/// Passive local key monitor so pressing Esc closes the floating sidebar even if
/// no control inside the overlay currently holds first responder.
private struct FloatingSidebarEscapeMonitor: NSViewRepresentable {
    let isActive: Bool
    let onEscape: () -> Void

    final class PassiveMonitorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator {
        var isActive = false
        var onEscape: (() -> Void)?
        var monitor: Any?

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isActive, event.keyCode == 53,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else {
                    return event
                }
                self.onEscape?()
                return nil
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            removeMonitor()
        }
    }

    func makeCoordinator() -> Coordinator {
        let c = Coordinator()
        c.install()
        return c
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.isActive = isActive
        context.coordinator.onEscape = onEscape
        return PassiveMonitorView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isActive = isActive
        context.coordinator.onEscape = onEscape
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }
}

/// Waits until the off-screen floating sidebar panel has existed on a committed display
/// frame before triggering the horizontal slide-in animation.
private struct FloatingSidebarSlideReadyProbe: NSViewRepresentable {
    let shouldTrigger: Bool
    let onReady: @MainActor () -> Void

    final class PassiveProbeView: NSView {
        var onWindowAttach: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                onWindowAttach?()
            }
        }
    }

    private final class LinkTarget: NSObject {
        weak var coordinator: Coordinator?

        @objc func step(_ sender: CADisplayLink) {
            MainActor.assumeIsolated {
                coordinator?.handleDisplayTick()
            }
        }
    }

    final class Coordinator {
        var shouldTrigger = false
        var onReady: (@MainActor () -> Void)?
        private var link: CADisplayLink?
        private var linkTarget: LinkTarget?
        private var ticksRemaining = 0
        private var armed = false

        @MainActor
        func sync(view: PassiveProbeView, shouldTrigger: Bool, onReady: @escaping @MainActor () -> Void) {
            self.shouldTrigger = shouldTrigger
            self.onReady = onReady
            guard shouldTrigger else {
                disarm()
                return
            }
            syncIfAttached(view: view)
        }

        @MainActor
        func syncIfAttached(view: PassiveProbeView) {
            guard shouldTrigger, !armed, let window = view.window else { return }
            arm(screen: window.screen ?? NSScreen.main ?? NSScreen.screens.first)
        }

        @MainActor
        private func arm(screen: NSScreen?) {
            guard !armed else { return }
            armed = true
            guard let screen else {
                ticksRemaining = 0
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.armed else { return }
                        self.armed = false
                        self.onReady?()
                    }
                }
                return
            }
            ticksRemaining = 2
            let target = LinkTarget()
            target.coordinator = self
            linkTarget = target
            let dl = screen.displayLink(target: target, selector: #selector(LinkTarget.step(_:)))
            dl.add(to: .main, forMode: .common)
            link = dl
        }

        @MainActor
        func handleDisplayTick() {
            guard armed else {
                invalidateLink()
                return
            }
            ticksRemaining -= 1
            if ticksRemaining <= 0 {
                armed = false
                invalidateLink()
                onReady?()
            }
        }

        @MainActor
        func disarm() {
            armed = false
            ticksRemaining = 0
            invalidateLink()
        }

        private func invalidateLink() {
            link?.invalidate()
            link = nil
            linkTarget = nil
        }

        deinit {
            link?.invalidate()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PassiveProbeView {
        let view = PassiveProbeView(frame: .zero)
        let coord = context.coordinator
        coord.shouldTrigger = shouldTrigger
        coord.onReady = onReady
        view.onWindowAttach = { [weak view, weak coord] in
            guard let view, let coord else { return }
            coord.syncIfAttached(view: view)
        }
        return view
    }

    func updateNSView(_ nsView: PassiveProbeView, context: Context) {
        let coord = context.coordinator
        viewUpdateAttachHook(nsView, coordinator: coord)
        coord.sync(view: nsView, shouldTrigger: shouldTrigger, onReady: onReady)
    }

    private func viewUpdateAttachHook(_ nsView: PassiveProbeView, coordinator: Coordinator) {
        nsView.onWindowAttach = { [weak nsView, weak coordinator] in
            guard let nsView, let coordinator else { return }
            coordinator.syncIfAttached(view: nsView)
        }
    }

    static func dismantleNSView(_ nsView: PassiveProbeView, coordinator: Coordinator) {
        nsView.onWindowAttach = nil
        coordinator.disarm()
    }
}
