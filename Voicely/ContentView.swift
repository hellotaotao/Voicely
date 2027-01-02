//
//  ContentView.swift
//  Voicely
//
//  Created by Tao Wang on 1/6/2025.
//

import AVFoundation
import Combine
import CoreML
import os
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \VoiceNote.timestamp, order: .reverse) private var voiceNotes: [VoiceNote]
    @Query private var folderRecords: [NoteFolder]
    @StateObject private var audioService: AudioRecordingService
    @StateObject private var modelManager: ModelManager
    @StateObject private var transcriptionService: TranscriptionService
    @StateObject private var recordingSession: RecordingSession
    @ObservedObject private var cloudManager = CloudStorageManager.shared
    @EnvironmentObject private var syncMonitor: CloudKitSyncMonitor
    @State private var selectedNoteID: UUID?
    /// The note being dragged toward a folder, marked in place in the list.
    @State private var draggingNoteID: UUID?
    @State private var showingSettings = false
    @State private var didSetupServices = false
    @State private var recordingInterruptionNotice: String?
    @State private var inboundAudioImportError: String?
    @State private var shouldShowFirstLaunchOnboarding = FirstLaunchOnboarding.shouldPresent()
    @State private var compactNavigationPath: [UUID] = []
    /// The recording bar grows with the language, timer and microphone rows.
    @State private var compactRecordingBarHeight: CGFloat = 0
    #if DEBUG
    @MainActor private static var demoLaunchApplied = false
    #endif
    // An iPad in portrait would otherwise open on the empty detail pane, with the
    // note list and the record button folded behind the sidebar button. The same
    // holds for iPhone Duo's inner display held upright.
    @State private var splitColumnVisibility: NavigationSplitViewVisibility =
        ProcessInfo.processInfo.isMacCatalystApp ? .automatic : .all
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var compactLibraryEditMode: EditMode = .inactive
    @State private var isDropTargeted = false
    @State private var folderFilter: NoteFolderFilter = .all
    @State private var searchText = ""
    @State private var compactSearchOpen = false
    /// Set by the magnifier only, so coming back from a note leaves the keyboard down.
    @State private var compactSearchNeedsFocus = false
    @AppStorage(Qwen3ASRDefaults.selectedLanguageKey) private var languageSetting = "auto"
    @AppStorage(MainScreenStyle.storageKey) private var mainScreenStyle: MainScreenStyle = .cards
    @State private var editingFolderSlot: FolderEditRequest?
    @State private var pendingFolderRemoval: FolderEditRequest?

    init() {
        let audioService = AudioRecordingService()
        let modelManager = ModelManager()
        let transcriptionService = TranscriptionService()
        _audioService = StateObject(wrappedValue: audioService)
        _modelManager = StateObject(wrappedValue: modelManager)
        _transcriptionService = StateObject(wrappedValue: transcriptionService)
        _recordingSession = StateObject(wrappedValue: RecordingSession(
            audioService: audioService,
            transcriptionService: transcriptionService
        ))
    }

    private var isPhoneDevice: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

    /// The iPad's list-and-detail split: iPad and Mac, and a phone screen that
    /// is regular in both directions, such as iPhone Duo's inner display. A
    /// regular iPhone in landscape is regular only across, and keeps its own layout.
    private var usesSplitLayout: Bool {
        !isPhoneDevice || (horizontalSizeClass == .regular && verticalSizeClass == .regular)
    }

    private var selectedNote: VoiceNote? {
        guard let selectedNoteID else { return nil }
        return voiceNotes.first { $0.id == selectedNoteID }
    }

    private var folders: NoteFolderSet {
        NoteFolderSet(folderRecords)
    }

    /// The notes the list shows: the selected folder, narrowed by the search.
    private var visibleNotes: [VoiceNote] {
        NoteLibraryFilter.notes(voiceNotes, in: folderFilter, matching: searchText)
    }

    var body: some View {
        libraryInteractions
        .onChange(of: languageSetting) { _, _ in
            Task { await transcriptionService.followLanguageSetting() }
        }
        .onChange(of: voiceNotes.count) { _, _ in
            syncInitialSelection()
        }
        .alert(
            "Import Failed",
            isPresented: Binding(
                get: { inboundAudioImportError != nil },
                set: { if !$0 { inboundAudioImportError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { inboundAudioImportError = nil }
        } message: {
            Text(inboundAudioImportError ?? "")
        }
        .alert(
            "Recording Stopped",
            isPresented: Binding(
                get: { recordingInterruptionNotice != nil },
                set: { if !$0 { recordingInterruptionNotice = nil } }
            )
        ) {
            Button("OK", role: .cancel) { recordingInterruptionNotice = nil }
        } message: {
            Text(recordingInterruptionNotice ?? "")
        }
        .overlay {
            if shouldShowFirstLaunchOnboarding {
                FirstLaunchOnboardingView(
                    modelSetupStatus: onboardingModelSetupStatus,
                    microphonePermission: audioService.microphonePermission,
                    requestMicrophone: { await audioService.requestPermission() },
                    onComplete: completeFirstLaunchOnboarding
                )
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: shouldShowFirstLaunchOnboarding)
    }

    private var libraryInteractions: some View {
        libraryLayout
        .tint(VoicelyTheme.accent)
        .onAppear {
            configureRecordingSession()
            syncInitialSelection()
            consumePendingStartRecordingQuickActionIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .startRecordingQuickAction)) { _ in
            consumePendingStartRecordingQuickActionIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .recordingInterruptedBySystem)) { _ in
            recordingSession.stopDueToInterruption()
            recordingInterruptionNotice = String(localized: "An incoming call or another app interrupted recording. What you recorded so far has been saved. Start a new recording to continue.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .recordingStoppedAfterWriteFailure)) { _ in
            recordingSession.stopDueToInterruption()
            recordingInterruptionNotice = String(localized: "Voicely could not save more audio, so the recording was stopped. The device may be out of storage. What you recorded up to that point has been kept.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .recordingStoppedAfterMicrophoneLost)) { _ in
            recordingSession.stopDueToInterruption()
            recordingInterruptionNotice = String(localized: "The microphone was disconnected and no other microphone could take over, so the recording was stopped. What you recorded up to that point has been saved.")
        }
        .onOpenURL { url in
            handleIncomingURL(url)
        }
        .onDrop(of: [.audio], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(VoicelyTheme.accent, lineWidth: 3)
                    .padding(6)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: scenePhase) { _, newValue in
            guard !AppRuntime.isIsolatedFromUserData else { return }
            if newValue == .background { transcriptionService.savedTranscriptionsDidEnterBackground() }
            if newValue == .active {
                // The user may have changed microphone access in Settings.
                audioService.refreshPermission()
                Task { @MainActor in
                    await transcriptionService.resumeSavedTranscriptionsInForeground()
                    await processQueuedTranscriptionsIfReady()
                    resumePendingImports()
                    EnglishModelDownload.shared.start()
                    startModelWarmUp()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .modelLoadedNotification)) { _ in
            resumeWaitingWork()
        }
        .onReceive(EnglishModelDownload.shared.$isReady.removeDuplicates().dropFirst()) { isReady in
            // A downloaded model is compiled for the Neural Engine ahead, as after an update.
            if isReady && !AppRuntime.isIsolatedFromUserData { startModelWarmUp() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .transcriptionCanResumeNotification)) { _ in
            resumeWaitingWork()
        }
    }

    private var libraryLayout: some View {
        GeometryReader { geometry in
            Group {
                if shouldUseHorizontalLayout(geometry: geometry) {
                    horizontalSplitView(geometry: geometry)
                } else {
                    defaultNavigationView
                }
            }
            .background(VoicelyTheme.groupedBackground)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettings)) { _ in
            showingSettings = true
        }
        .onChange(of: usesSplitLayout) { _, isSplit in
            // Unfolding or folding iPhone Duo swaps the layouts: keep the open note on screen.
            if isSplit {
                if selectedNoteID == nil {
                    selectedNoteID = compactNavigationPath.last ?? voiceNotes.first?.id
                }
            } else if let selectedNoteID, voiceNotes.contains(where: { $0.id == selectedNoteID }) {
                compactNavigationPath = [selectedNoteID]
            }
        }
        .onChange(of: folderRecords.count) { _, _ in
            // Another device may have removed the folder this list shows.
            if case .folder(let slot) = folderFilter, folders.folder(forSlot: slot) == nil {
                folderFilter = .all
            }
            // "No Folder" leaves the bar with the last folder.
            if folderFilter == .unfiled, folders.folders.isEmpty {
                folderFilter = .all
            }
        }
        .sheet(item: $editingFolderSlot) { request in
            NoteFolderEditor(
                slot: request.slot,
                folder: folders.folder(forSlot: request.slot),
                noteCount: noteCount(inSlot: request.slot),
                onSave: { name, colorIndex in
                    saveFolder(slot: request.slot, name: name, colorIndex: colorIndex)
                },
                onRemove: { removeFolder(slot: request.slot) }
            )
        }
        .confirmationDialog(
            NoteFolderCopy.removalTitle(folderName: pendingFolderRemoval.flatMap { folders.folder(forSlot: $0.slot)?.name } ?? ""),
            isPresented: Binding(
                get: { pendingFolderRemoval != nil },
                set: { if !$0 { pendingFolderRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingFolderRemoval
        ) { request in
            Button("Remove Folder", role: .destructive) {
                removeFolder(slot: request.slot)
            }
        } message: { request in
            Text(NoteFolderCopy.removalMessage(noteCount: noteCount(inSlot: request.slot)))
        }
    }

    private var onboardingModelSetupStatus: FirstLaunchModelSetupStatus {
        FirstLaunchOnboarding.modelSetupStatus(
            for: modelManager.modelState,
            progress: modelManager.loadingProgressValue,
            errorMessage: modelManager.errorMessage,
            loadsWhenNeeded: transcriptionService.loadsQwenOnDemand
        )
    }

    private func completeFirstLaunchOnboarding() {
        FirstLaunchOnboarding.markCompleted()
        withAnimation(.easeInOut(duration: 0.2)) {
            shouldShowFirstLaunchOnboarding = false
        }
    }

    private func shouldUseHorizontalLayout(geometry: GeometryProxy) -> Bool {
        return geometry.size.width > geometry.size.height
            && geometry.size.width >= Self.minimumHorizontalLayoutWidth
            && !usesSplitLayout
    }

    /// The narrowest iPhone held sideways (812 pt, the mini) still leaves the
    /// detail pane room for the transcript. iPhone Duo's outer display held
    /// sideways is about 680 pt: its detail pane wrapped a letter per line.
    private static let minimumHorizontalLayoutWidth: CGFloat = 720

    private func horizontalSplitView(geometry: GeometryProxy) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                compactSplitHeader
                noteLibraryList(usesSplitNavigationSelection: false)
            }
            .frame(width: sidebarWidth(for: geometry))
            .background(VoicelyTheme.groupedBackground)
            .sheet(isPresented: $showingSettings) {
                SettingsView(isRecording: audioService.isRecording)
                    .environmentObject(modelManager)
            }
            .task {
                await setupServices()
            }

            Divider()

            detailPane(hasNavigationBar: false)
        }
    }

    @ViewBuilder
    private var defaultNavigationView: some View {
        if usesSplitLayout {
            splitNavigationView
        } else {
            compactPhoneNavigationView
        }
    }

    private var compactPhoneNavigationView: some View {
        return NavigationStack(path: $compactNavigationPath) {
            noteLibraryList(
                usesSplitNavigationSelection: false,
                opensDetailInCompactStack: true,
                showsRecordingControls: false,
                showsCustomCompactHeader: true
            )
            .environment(\.editMode, $compactLibraryEditMode)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { noteID in
                if let note = voiceNotes.first(where: { $0.id == noteID }) {
                    detailView(note, usesCompactRecordingNavigation: true)
                } else {
                    DetailPlaceholderView()
                }
            }
        }
        .overlay(alignment: .bottom) {
            // One recording bar, pinned to the stack so it floats over both the
            // list and any pushed detail. On the list it is always available
            // (idle → start). It only floats into a pushed detail while a
            // recording is active (pause/stop); once you stop there it
            // disappears, so a new recording can only be started from the list.
            if compactNavigationPath.isEmpty || audioService.isRecording {
                recordingControlsBar()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { compactRecordingBarHeight = $0 }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 28)
                    .ignoresSafeArea(.container, edges: .bottom)
                    .ignoresSafeArea(.keyboard)
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView(isRecording: audioService.isRecording)
                .environmentObject(modelManager)
        }
        .task {
            await setupServices()
        }
    }

    private var splitNavigationView: some View {
        NavigationSplitView(columnVisibility: $splitColumnVisibility) {
            noteLibraryList(
                usesSplitNavigationSelection: true,
                opensDetailInCompactStack: false,
                showsSidebarSearchField: true
            )
                .navigationTitle("Voicely")
                // The sidebar draws its own flat header row (sidebarHeader).
                .toolbar(.hidden, for: .navigationBar)
                .navigationSplitViewColumnWidth(min: 340, ideal: 376, max: 420)
                .sheet(isPresented: $showingSettings) {
                    SettingsView(isRecording: audioService.isRecording)
                        .environmentObject(modelManager)
                }
                .task {
                    await setupServices()
                }
        } detail: {
            detailPane(hasNavigationBar: true)
        }
        .onAppear(perform: hideWindowTitle)
    }

    /// The sidebar's title is for the iPad. The Mac would repeat it in the
    /// window's title bar, above whichever note is open.
    private func hideWindowTitle() {
        #if targetEnvironment(macCatalyst)
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.titlebar?.titleVisibility = .hidden
        }
        #endif
    }

    /// The split layout's sidebar header: settings, sync status, Edit and
    /// the button that hides the sidebar, as one flat row.
    private var sidebarHeader: some View {
        HStack(spacing: 14) {
            Button {
                showingSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 19))
                    .foregroundStyle(VoicelyTheme.textPrimary)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, -8)
            .accessibilityLabel("Settings")
            .accessibilityIdentifier(AccessibilityIdentifiers.Navigation.settingsButton)

            Spacer(minLength: 0)

            EditButton()
                .font(.system(size: 15, weight: .medium))
                .tint(VoicelyTheme.accent)
                .frame(minHeight: 40)

            // A narrow iPad window shows the list alone, with no sidebar to hide.
            if horizontalSizeClass != .compact {
                Button {
                    withAnimation { splitColumnVisibility = .detailOnly }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 17))
                        .foregroundStyle(VoicelyTheme.accent)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -8)
                .accessibilityLabel("Hide Sidebar")
            }
        }
        .modifier(WindowControlsClearance())
        .overlay {
            if cloudManager.isCloudEnabled {
                SyncStatusView(showsCompactLabel: true)
                    .environmentObject(cloudManager)
            }
        }
    }

    private var compactLibraryToolbar: some View {
        HStack {
            Button {
                showingSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 20))
                    .foregroundStyle(VoicelyTheme.textPrimary)
                    .frame(width: 44, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
            .accessibilityIdentifier(AccessibilityIdentifiers.Navigation.settingsButton)

            Spacer()

            if !showsCompactSearch {
                Button {
                    compactSearchNeedsFocus = true
                    compactSearchOpen = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Search recordings and transcripts")
                .accessibilityIdentifier("OpenLibrarySearch")
            }

            EditButton()
                .font(.system(size: 15, weight: .semibold))
                .tint(VoicelyTheme.accent)
                .frame(minHeight: 44)
        }
        .overlay {
            if cloudManager.isCloudEnabled {
                SyncStatusView(iconOnly: true)
                    .environmentObject(cloudManager)
            }
        }
        .padding(.horizontal, 18)
    }

    /// Navigation gives the focus back on return to whatever had it when the
    /// note opened, so the search keyboard is put away first.
    private func openInCompactStack(_ noteID: UUID) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        compactNavigationPath = [noteID]
    }

    private var showsCompactSearch: Bool {
        compactSearchOpen || !searchText.isEmpty
    }

    @ViewBuilder
    private var compactLibraryHeader: some View {
        compactLibraryToolbar
        if showsCompactSearch {
            HStack(spacing: 10) {
                LibrarySearchBar(text: $searchText, height: 41, needsFocus: $compactSearchNeedsFocus)
                Button("Cancel") {
                    searchText = ""
                    compactSearchOpen = false
                }
                .font(.body)
                .frame(minHeight: 44)
            }
            .padding(.horizontal, 18)
        } else {
            LibraryTitleHeader(style: mainScreenStyle)
                .padding(.horizontal, 18)
                .padding(.bottom, 6)
        }
    }

    private func sidebarWidth(for geometry: GeometryProxy) -> CGFloat {
        min(max(geometry.size.width * 0.36, 300), 400)
    }

    private var compactSplitHeader: some View {
        HStack(spacing: 12) {
            Button {
                showingSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.body.weight(.regular))
                    .foregroundStyle(VoicelyTheme.accent)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
            .accessibilityIdentifier(AccessibilityIdentifiers.Navigation.settingsButton)

            Spacer()

            if cloudManager.isCloudEnabled {
                SyncStatusView()
                    .environmentObject(cloudManager)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.5)
        }
    }

    private func noteLibraryList(
        usesSplitNavigationSelection: Bool,
        opensDetailInCompactStack: Bool = false,
        showsRecordingControls: Bool = true,
        showsCustomCompactHeader: Bool = false,
        showsSidebarSearchField: Bool = false
    ) -> some View {
        let horizontalMargin: CGFloat = showsCustomCompactHeader ? 18 : 16
        let bottomMargin: CGFloat = showsCustomCompactHeader
            ? compactRecordingOverlayInset
            : (showsRecordingControls ? sidebarRecordingOverlayInset : 16)
        return ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                noteList(
                    usesSplitNavigationSelection: usesSplitNavigationSelection,
                    opensDetailInCompactStack: opensDetailInCompactStack,
                    horizontalMargin: horizontalMargin
                )
                    .listStyle(.plain)
                    .environment(\.defaultMinListRowHeight, 1)
                    .scrollContentBackground(.hidden)
                    .background(VoicelyTheme.groupedBackground)
                    .contentMargins(.bottom, bottomMargin, for: .scrollContent)
                    .refreshable {
                        await cloudManager.refreshSync()
                    }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            if showsCustomCompactHeader {
                                compactLibraryHeader
                            }
                            if showsSidebarSearchField {
                                sidebarHeader
                                    .padding(.horizontal, horizontalMargin)
                                    .padding(.top, 14)
                                LibrarySearchBar(text: $searchText, height: 40, cornerRadius: 12)
                                    .padding(.horizontal, horizontalMargin)
                                    .padding(.top, 8)
                                    .padding(.bottom, mainScreenStyle == .cards ? 0 : 4)
                            }
                            folderBar(horizontalInset: horizontalMargin)
                            transcriptionQueueBar(horizontalInset: horizontalMargin) { noteID in
                                selectedNoteID = noteID
                                if opensDetailInCompactStack {
                                    openInCompactStack(noteID)
                                }
                                withAnimation { proxy.scrollTo(noteID, anchor: .center) }
                            }
                        }
                        .background(VoicelyTheme.background)
                    }
            }

            if showsRecordingControls {
                recordingControlsBar()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .zIndex(1)
            }
        }
        .background(VoicelyTheme.groupedBackground)
        // Preserve the identifiers on the recording controls and note rows.
    }

    private func folderBar(horizontalInset: CGFloat) -> some View {
        NoteFolderBar(
            folders: folders,
            filter: $folderFilter,
            style: mainScreenStyle,
            horizontalInset: horizontalInset,
            onDropNote: { noteID, slot in moveNote(noteID, toSlot: slot) },
            onEditSlot: { editingFolderSlot = FolderEditRequest(slot: $0) },
            onRemoveSlot: requestFolderRemoval(slot:)
        )
    }

    private func noteCount(inSlot slot: Int) -> Int {
        voiceNotes.reduce(0) { $0 + ($1.folderSlot == slot ? 1 : 0) }
    }

    /// An empty folder goes at once; one holding recordings asks first.
    private func requestFolderRemoval(slot: Int) {
        if noteCount(inSlot: slot) == 0 {
            removeFolder(slot: slot)
        } else {
            pendingFolderRemoval = FolderEditRequest(slot: slot)
        }
    }

    /// The note this device is transcribing outside a live recording.
    private var activeTranscriptionNote: VoiceNote? {
        guard let activeID = transcriptionService.activeNoteID,
              !transcriptionService.isLocalRecording(noteID: activeID) else { return nil }
        return voiceNotes.first { $0.id == activeID }
    }

    @ViewBuilder
    private func transcriptionQueueBar(horizontalInset: CGFloat, onSelect: @escaping (UUID) -> Void) -> some View {
        let active = activeTranscriptionNote
        let waiting = voiceNotes
            .compactMap { note in
                transcriptionService.waitReason(for: note).map {
                    TranscriptionQueueBar.WaitingNote(id: note.id, title: note.displayTitle, reason: $0)
                }
            }
            .enumerated()
            .sorted { lhs, rhs in
                // Queue order first; everything else keeps the list's order.
                switch (lhs.element.reason, rhs.element.reason) {
                case let (.inLine(a), .inLine(b)): return a < b
                case (.inLine, _): return true
                case (_, .inLine): return false
                default: return lhs.offset < rhs.offset
                }
            }
            .map(\.element)

        if active != nil || !waiting.isEmpty {
            TranscriptionQueueBar(
                activeNoteID: active?.id,
                activeTitle: active?.displayTitle,
                activeProgress: active.map { transcriptionService.localProgress(for: $0) } ?? 0,
                waiting: waiting,
                onSelect: onSelect
            )
            .padding(.horizontal, horizontalInset)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .background(VoicelyTheme.groupedBackground)
        }
    }

    private func recordingControlsBar() -> some View {
        RecordingControls(
            session: recordingSession,
            audioService: audioService,
            transcriptionService: transcriptionService,
            onManageModels: {
                showingSettings = true
            }
        )
    }

    @ViewBuilder
    private func noteList(
        usesSplitNavigationSelection: Bool,
        opensDetailInCompactStack: Bool,
        horizontalMargin: CGFloat
    ) -> some View {
        if usesSplitNavigationSelection {
            List(selection: $selectedNoteID) {
                noteListContent(
                    usesSplitNavigationSelection: true,
                    opensDetailInCompactStack: false,
                    horizontalMargin: horizontalMargin
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityIdentifiers.Library.noteList)
        } else {
            List {
                noteListContent(
                    usesSplitNavigationSelection: false,
                    opensDetailInCompactStack: opensDetailInCompactStack,
                    horizontalMargin: horizontalMargin
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityIdentifiers.Library.noteList)
        }
    }

    @ViewBuilder
    private func noteListContent(
        usesSplitNavigationSelection: Bool,
        opensDetailInCompactStack: Bool,
        horizontalMargin: CGFloat
    ) -> some View {
        if shouldShowSyncStatusBanner {
            Section {
                SyncStatusBannerCard(
                    description: syncMonitor.statusDescription,
                    tint: syncMonitor.statusColor,
                    showsRetry: shouldShowSyncRetry,
                    retryAction: {
                        Task {
                            await syncMonitor.checkCloudKitAccountStatus()
                        }
                    }
                )
                .accessibilityIdentifier(AccessibilityIdentifiers.Library.syncStatusBanner)
                .listRowInsets(EdgeInsets(top: 8, leading: horizontalMargin, bottom: 6, trailing: horizontalMargin))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }

        let notes = visibleNotes
        if voiceNotes.isEmpty {
            Section {
                EmptyLibraryCard()
                    .accessibilityIdentifier(AccessibilityIdentifiers.Library.emptyState)
                    .listRowInsets(EdgeInsets(top: 6, leading: horizontalMargin, bottom: 10, trailing: horizontalMargin))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        } else if notes.isEmpty {
            Section {
                EmptyFilterCard(isSearching: !searchText.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier(AccessibilityIdentifiers.Library.emptyFilterState)
                    .listRowInsets(EdgeInsets(top: 6, leading: horizontalMargin, bottom: 10, trailing: horizontalMargin))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        } else {
            let sections = NoteDateGrouping.sections(for: notes, style: mainScreenStyle)
            ForEach(sections) { section in
                Section {
                    LibrarySectionHeader(title: section.bucket.title, style: mainScreenStyle)
                        .listRowInsets(EdgeInsets(top: 0, leading: horizontalMargin, bottom: 0, trailing: horizontalMargin))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    ForEach(Array(section.notes.enumerated()), id: \.element.id) { index, note in
                        let rowInsets = mainScreenStyle == .cards
                            ? EdgeInsets(top: 5, leading: horizontalMargin, bottom: 5, trailing: horizontalMargin)
                            : EdgeInsets(top: 0, leading: horizontalMargin, bottom: 0, trailing: horizontalMargin)
                        noteRow(
                            note: note,
                            isFirstInSection: index == 0,
                            isLastInSection: index == section.notes.count - 1,
                            usesSplitNavigationSelection: usesSplitNavigationSelection,
                            opensDetailInCompactStack: opensDetailInCompactStack
                        )
                            .listRowInsets(rowInsets)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .id(note.id)
                            .draggable(NoteDragPayload.string(for: note.id)) {
                                NoteDragPreview(title: note.displayTitle, timestamp: note.timestamp, duration: note.knownDuration)
                            }
                            .modifier(NoteDragSourceTracking(noteID: note.id, draggingNoteID: $draggingNoteID))
                            .contextMenu {
                                moveToFolderMenu(for: note)

                                if transcriptionService.isLocallyTranscribing(note)
                                    || transcriptionService.isQueuedForLocalTranscription(note) {
                                    Button {
                                        cancelTranscription(for: note)
                                    } label: {
                                        Label("Cancel Transcription", systemImage: "xmark.circle")
                                    }
                                }

                                Button(role: .destructive) {
                                    deleteNote(note)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .disabled(recordingSession.isRecording(note))
                            }
                            .deleteDisabled(recordingSession.isRecording(note))
                    }
                    .onDelete { offsets in deleteNotes(offsets.map { section.notes[$0] }) }
                }
            }
        }
    }

    private var shouldShowSyncStatusBanner: Bool {
        switch syncMonitor.syncStatus {
        case .idle, .available:
            return false
        case .error(let message):
            return message != "No iCloud account found"
        case .checkingAccount:
            return true
        }
    }

    private var shouldShowSyncRetry: Bool {
        guard case .error(let message) = syncMonitor.syncStatus else {
            return false
        }
        return message != "No iCloud account found"
    }

    private func noteRow(
        note: VoiceNote,
        isFirstInSection: Bool,
        isLastInSection: Bool,
        usesSplitNavigationSelection: Bool,
        opensDetailInCompactStack: Bool
    ) -> some View {
        let row = VoiceNoteRow(
            note: note,
            isLocallyTranscribing: transcriptionService.isLocallyTranscribing(note),
            isRemoteTranscribing: transcriptionService.isTranscribingOnAnotherDevice(note),
            isRemoteStalled: transcriptionService.remoteTranscriptionHasStalled(note),
            isPending: transcriptionService.shouldShowPendingState(note) || transcriptionService.isQueuedForLocalTranscription(note),
            waitReason: transcriptionService.waitReason(for: note),
            localProgress: transcriptionService.localProgress(for: note),
            isRecordingPaused: isRecordingPaused(note),
            style: mainScreenStyle,
            isFirstInSection: isFirstInSection,
            isLastInSection: isLastInSection,
            isSelected: selectedNoteID == note.id,
            isBeingDragged: draggingNoteID == note.id,
            // Inside a folder every row would show the same folder name.
            folderName: folderFilter == .all ? folders.folder(forSlot: note.folderSlot)?.name : nil,
            searchQuery: NoteSearch.query(searchText),
            compact: opensDetailInCompactStack
        )

        return Group {
            if usesSplitNavigationSelection {
                NavigationLink(value: note.id) {
                    row.foregroundStyle(.primary)
                }
                .accessibilityIdentifier(AccessibilityIdentifiers.Library.noteRow)
            } else {
                Button {
                    selectedNoteID = note.id
                    if opensDetailInCompactStack {
                        openInCompactStack(note.id)
                    }
                } label: {
                    row.foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AccessibilityIdentifiers.Library.noteRow)
            }
        }
    }

    private func detailPane(hasNavigationBar: Bool) -> some View {
        Group {
            if let selectedNote = selectedNote {
                detailView(selectedNote, hasNavigationBar: hasNavigationBar)
            } else {
                DetailPlaceholderView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VoicelyTheme.groupedBackground)
    }

    private func detailView(
        _ note: VoiceNote, usesCompactRecordingNavigation: Bool = false, hasNavigationBar: Bool = true
    ) -> some View {
        VoiceNoteDetailView(
            note: note,
            audioService: audioService,
            showingSettings: $showingSettings,
            isPreparingAudio: recordingSession.isPreparingAudio(note),
            activeTranscriptionTitle: activeTranscriptionNote?.displayTitle,
            sidebarIsHidden: splitColumnVisibility == .detailOnly,
            searchQuery: NoteSearch.query(searchText),
            recordingBottomClearance: usesCompactRecordingNavigation ? compactRecordingOverlayInset : 20,
            usesCompactRecordingNavigation: usesCompactRecordingNavigation,
            hasNavigationBar: hasNavigationBar,
            folderName: folders.folder(forSlot: note.folderSlot)?.name,
            moveToFolderMenu: { AnyView(moveToFolderMenu(for: note)) },
            onDelete: { deleteNote(note) },
            onShowSidebar: usesSplitLayout ? {
                withAnimation { splitColumnVisibility = .all }
            } : nil
        )
        .environmentObject(transcriptionService)
    }

    private var sidebarRecordingOverlayInset: CGFloat {
        // The scheduled-stop row adds a line above the recording buttons.
        recordingSession.stopSchedule == nil ? 112 : 150
    }

    private var compactRecordingOverlayInset: CGFloat {
        max(recordingSession.stopSchedule == nil ? 108 : 148, compactRecordingBarHeight + 28)
    }

    private func syncInitialSelection() {
        guard !voiceNotes.isEmpty else {
            selectedNoteID = nil
            compactNavigationPath = []
            return
        }

        #if DEBUG
        if AppRuntime.isDemoMode, !Self.demoLaunchApplied {
            // Screenshot launches can open a note and fill in the search field.
            Self.demoLaunchApplied = true
            let environment = ProcessInfo.processInfo.environment
            if let query = environment["VOICELY_DEMO_SEARCH"] { searchText = query }
            if environment["VOICELY_DEMO_SETTINGS"] == "1" { showingSettings = true }
            if let title = environment["VOICELY_DEMO_SELECT"],
               let note = voiceNotes.first(where: { $0.title == title }) {
                selectedNoteID = note.id
                if !usesSplitLayout { compactNavigationPath = [note.id] }
            }
        }
        if AppRuntime.isDemoMode, let elapsed = DemoLibrary.recordingElapsedSeconds,
           let note = voiceNotes.first(where: { $0.isTranscribing && $0.duration == 0 }),
           !transcriptionService.isLocalRecording(noteID: note.id) {
            // A demo note shown mid-recording with its live transcript, without the microphone.
            transcriptionService.beginLocalRecording(noteID: note.id)
            note.claimTranscription(ownerDeviceID: transcriptionService.deviceIDProvider(),
                attemptID: "demo-live", queuedAt: Date().addingTimeInterval(-elapsed),
                leaseExpiresAt: Date().addingTimeInterval(-60))
            audioService.recordingDuration = elapsed
            audioService.isRecording = true
        }
        if AppRuntime.isRunningTests,
           ProcessInfo.processInfo.environment["VOICELY_UI_TEST_EXPIRED_LIVE_RECORDING"] == "1",
           let note = voiceNotes.first, !transcriptionService.isLocalRecording(noteID: note.id) {
            // Exercise the real status predicates without opening the microphone.
            transcriptionService.beginLocalRecording(noteID: note.id)
            note.claimTranscription(ownerDeviceID: transcriptionService.deviceIDProvider(),
                attemptID: "ui-test-live", queuedAt: Date().addingTimeInterval(-360),
                leaseExpiresAt: Date().addingTimeInterval(-60))
            note.isTranscribing = true
            audioService.recordingDuration = 360
            audioService.isRecording = true
        }
        if AppRuntime.isRunningTests,
           ProcessInfo.processInfo.environment["VOICELY_UI_TEST_FINALIZING_RECORDING"] == "1",
           let note = voiceNotes.first, !transcriptionService.isLocalRecording(noteID: note.id) {
            // A stopped recording whose remaining audio is still being transcribed.
            transcriptionService.beginLocalRecording(noteID: note.id)
            note.claimTranscription(ownerDeviceID: transcriptionService.deviceIDProvider(),
                attemptID: "ui-test-finalizing", queuedAt: Date(),
                leaseExpiresAt: Date().addingTimeInterval(600))
            note.isTranscribing = true
        }
        #endif

        guard let selectedNoteID else {
            if usesSplitLayout {
                self.selectedNoteID = voiceNotes.first?.id
            }
            return
        }

        guard voiceNotes.contains(where: { $0.id == selectedNoteID }) else {
            self.selectedNoteID = usesSplitLayout ? voiceNotes.first?.id : nil
            if !usesSplitLayout {
                compactNavigationPath = []
            }
            return
        }
    }

    /// Wires the recording session's note-creation callback into SwiftData
    /// insertion and navigation selection. Bindings are captured (rather than
    /// `self`) so the session — which owns this closure — does not retain the view.
    private func configureRecordingSession() {
        recordingSession.onRecordingComplete = { [modelContext, selection = $selectedNoteID, navigationPath = $compactNavigationPath, filter = $folderFilter] note in
            // A recording started while a folder is shown belongs to that folder.
            note.folderSlot = filter.wrappedValue.slotForNewNotes
            modelContext.insert(note)
            // Save now rather than at the next autosave: if the app dies mid-recording,
            // launch recovery can only reattach the live PCM file to a saved note.
            try? modelContext.save()
            selection.wrappedValue = note.id
            navigationPath.wrappedValue = [note.id]
        }
    }

    private func setupServices() async {
        guard !didSetupServices else { return }
        didSetupServices = true

        guard !AppRuntime.isIsolatedFromUserData else {
            transcriptionService.setModelManager(modelManager)
            consumePendingStartRecordingQuickActionIfNeeded()
            return
        }

        transcriptionService.setModelManager(modelManager)
        transcriptionService.migrateLegacyOwnershipIfNeeded(notes: voiceNotes)
        recordingSession.recoverInterruptedFinalizations(in: voiceNotes)

        // The iCloud folder is looked up off the main thread at launch.
        await cloudManager.cloudContainerReady()
        if cloudManager.isCloudEnabled {
            await cloudManager.migrateLocalFilesToCloudIfNeeded()
            await cloudManager.refreshSync()
        }

        consumePendingStartRecordingQuickActionIfNeeded()
        AudioTrimmer.purgeExpired(audioInUse: Set(voiceNotes.map(\.audioFilePath)))

        if !transcriptionService.isReadyToTranscribe() {
            Task {
                let didLoadModel = await transcriptionService.loadSpeechModel()
                if didLoadModel {
                    await processQueuedTranscriptionsIfReady()
                }
            }
        } else {
            await processQueuedTranscriptionsIfReady()
        }
        EnglishModelDownload.shared.start()
        startModelWarmUp()
    }

    /// After an app or system update, loads each model once while the app is
    /// idle, from the first launch's onboarding on.
    private func startModelWarmUp() {
        let session = recordingSession
        ModelWarmUpRunner.shared.start(transcriptionService: transcriptionService) {
            session.currentRecordingNote != nil || session.isStartingRecording
        }
    }

    private func resumeWaitingWork() {
        if !AppRuntime.isIsolatedFromUserData { resumePendingImports() }
        Task { @MainActor in
            await processQueuedTranscriptionsIfReady()
        }
    }

    private func processQueuedTranscriptionsIfReady() async {
        transcriptionService.setModelManager(modelManager)

        guard transcriptionService.isReadyToTranscribe() else {
            return
        }

        let eligibleNotes = voiceNotes.filter { note in
            // Imported notes (empty audioFilePath) are handled exclusively by
            // SegmentedAudioTranscriber; the whole-file path can't read them.
            !note.isTranscribing && !note.audioFilePath.isEmpty
        }

        guard !eligibleNotes.isEmpty else {
            return
        }

        await transcriptionService.processPendingTranscriptions(notes: eligibleNotes)
    }

    private func handleIncomingURL(_ url: URL) {
        if let deepLink = VoicelyDeepLink(url: url) {
            handleDeepLink(deepLink)
            return
        }

        let languageKey = Qwen3ASRDefaults.languageKey(transcriptionService.languageSettingKey())
        Task { @MainActor in
            await importIncomingAudio(from: url, languageKey: languageKey)
        }
    }

    private func handleDeepLink(_ deepLink: VoicelyDeepLink) {
        switch deepLink {
        case .startRecording:
            requestStartRecordingFromQuickAction()
        case .toggleRecordingPause:
            requestTogglePauseFromQuickAction()
        }
    }

    /// `languageKey` is the Speech Language setting when the file came in,
    /// which the import keeps even if the setting changes meanwhile.
    /// `title` names the note when `url` is a temporary copy under another name.
    private func importIncomingAudio(from url: URL, title suppliedTitle: String? = nil, languageKey: String) async {
        transcriptionService.setModelManager(modelManager)
        guard CloudStorageManager.isSupportedImportedAudioURL(url) else {
            inboundAudioImportError = String(localized: "Unsupported audio file type.")
            return
        }

        var unpublishedWorkingCopy: URL?
        do {
            let title = suppliedTitle ?? url.deletingPathExtension().lastPathComponent
            // Keep the file name as the title. audioFilePath stays empty until
            // the transcript is in; a listening copy is stored then.
            let note = VoiceNote(title: title.isEmpty ? String(localized: "Imported Audio") : title, audioFilePath: "")
            note.titleWasManuallyEdited = true
            note.folderSlot = folderFilter.slotForNewNotes

            // Transcribe from a non-synced working copy of the original.
            let store = transcriptionService.segmentProgressStore
            store.beginImport(note.id)
            defer { store.endImport(note.id) }
            let workingCopy = try await store.importWorkingCopyAsync(from: url, for: note.id)
            unpublishedWorkingCopy = workingCopy
            try Task.checkCancellation()
            // Pre-flight: if AVFoundation can't open it (unsupported codec such
            // as OGG/Opus, or a corrupt file), fail fast with a clear message
            // instead of creating a note that will just end up "failed".
            guard SegmentedAudioTranscriber.readAudioInfo(workingCopy) != nil else {
                transcriptionService.segmentProgressStore.removeWorkingCopy(for: note.id)
                inboundAudioImportError = String(localized: "Couldn't read this audio file — its format or encoding may be unsupported.")
                return
            }
            note.duration = await audioDuration(for: workingCopy)
            try Task.checkCancellation()

            modelContext.insert(note)
            // The context now owns this note. Retain its recovery file even if
            // saving fails, since the inserted note may be persisted later.
            unpublishedWorkingCopy = nil
            try modelContext.save()
            selectedNoteID = note.id

            if !transcriptionService.isReadyToTranscribe() {
                _ = await transcriptionService.loadSpeechModel()
            }
            guard transcriptionService.isReadyToTranscribe() else { return }
            transcriptionService.setLanguageKey(languageKey, for: note.id, source: .setting)
            transcriptionService.logLanguageDecision(noteID: note.id, trigger: "import")
            await runImportTranscription { await $0.transcribe(note: note, sourceURL: workingCopy) }
        } catch {
            if let unpublishedWorkingCopy {
                await Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: unpublishedWorkingCopy)
                }.value
            }
            if !(error is CancellationError) {
                inboundAudioImportError = error.localizedDescription
            }
        }
    }

    /// The dropped file's own name, without its extension. The copy is
    /// imported under a generated name, so the title is taken from here.
    static func droppedAudioTitle(suggestedName: String?, fileURL: URL) -> String {
        let name = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let source = name.isEmpty ? fileURL.lastPathComponent : name
        // "Q3 1.5 review" has no extension to drop; only an audio one is removed.
        let hasAudioExtension = CloudStorageManager.isSupportedImportedAudioURL(URL(fileURLWithPath: source))
        return hasAudioExtension ? (source as NSString).deletingPathExtension : source
    }

    /// Imports audio files dropped onto the window. Separate from `.onOpenURL`
    /// (Dock icon / Finder "open with" / Share). Uses `loadFileRepresentation`
    /// because dragging files from Finder provides file item-providers, which
    /// `.dropDestination(for: URL.self)` does NOT accept (that only handles web
    /// URLs). `loadFileRepresentation` hands us a sandbox-readable temp copy.
    /// Returns true when at least one audio provider was accepted.
    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        let audioProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.audio.identifier)
        }
        guard !audioProviders.isEmpty else { return false }
        let languageKey = Qwen3ASRDefaults.languageKey(transcriptionService.languageSettingKey())
        for provider in audioProviders {
            let suggestedName = provider.suggestedName
            provider.loadFileRepresentation(forTypeIdentifier: UTType.audio.identifier) { tempURL, _ in
                guard let tempURL else { return }
                let droppedName = tempURL.lastPathComponent
                // The system temp copy is valid only inside this closure — move
                // it somewhere stable before importing on the main actor.
                let ext = tempURL.pathExtension.isEmpty ? "m4a" : tempURL.pathExtension
                let stableURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("dropped_\(UUID().uuidString).\(ext)")
                do {
                    try FileManager.default.copyItem(at: tempURL, to: stableURL)
                } catch {
                    return
                }
                Task { @MainActor in
                    let title = Self.droppedAudioTitle(suggestedName: suggestedName,
                                                       fileURL: URL(fileURLWithPath: droppedName))
                    await importIncomingAudio(from: stableURL, title: title, languageKey: languageKey)
                    try? FileManager.default.removeItem(at: stableURL)
                }
            }
        }
        return true
    }

    /// Runs an import transcription inside a background-task window so a
    /// suspended app can stop cleanly at a segment boundary (sidecar persists).
    @MainActor
    private func runImportTranscription(_ work: (SegmentedAudioTranscriber) async -> Void) async {
        let transcriber = SegmentedAudioTranscriber(
            transcriptionService: transcriptionService,
            progressStore: transcriptionService.segmentProgressStore
        )
        #if targetEnvironment(macCatalyst)
        // Mac Catalyst apps aren't suspended — no background assertion needed.
        await work(transcriber)
        #else
        let expired = OSAllocatedUnfairLock(initialState: false)
        transcriber.shouldStopForBackground = { expired.withLock { $0 } }
        let taskID = UIApplication.shared.beginBackgroundTask {
            expired.withLock { $0 = true }
        }
        await work(transcriber)
        if taskID != .invalid { UIApplication.shared.endBackgroundTask(taskID) }
        #endif
    }

    /// On returning to the foreground, resume any imported transcription that
    /// was interrupted while a sidecar + working copy still exist, and store
    /// listening copies that finished imports still lack.
    private func resumePendingImports() {
        Task { @MainActor in
            await SegmentedAudioTranscriber(
                transcriptionService: transcriptionService,
                progressStore: transcriptionService.segmentProgressStore
            ).storePendingImportedAudio(notes: voiceNotes)
        }
        guard !transcriptionService.segmentProgressStore.listPendingNoteIDs().isEmpty else { return }
        Task { @MainActor in
            if !transcriptionService.isReadyToTranscribe() {
                _ = await transcriptionService.loadSpeechModel()
            }
            guard transcriptionService.isReadyToTranscribe() else { return }
            await runImportTranscription { await $0.resumePending(notes: voiceNotes) }
        }
    }

    private func audioDuration(for url: URL) async -> TimeInterval {
        let asset = AVURLAsset(url: url)

        do {
            let duration = try await asset.load(.duration)
            let seconds = CMTimeGetSeconds(duration)
            return seconds.isFinite && seconds > 0 ? seconds : 0
        } catch {
            debugLog("Failed to read imported audio duration: \(error.localizedDescription)")
            return 0
        }
    }

    private func consumePendingStartRecordingQuickActionIfNeeded() {
        guard QuickAction.consumePendingStartRecording() else { return }
        requestStartRecordingFromQuickAction()
    }

    /// Starts here rather than through the recording bar: on a phone the bar is
    /// not on a note's page until a recording runs, so a request that arrived
    /// there was consumed and nothing started. The list, where the bar is, shows.
    private func requestStartRecordingFromQuickAction() {
        if !usesSplitLayout { compactNavigationPath = [] }
        recordingSession.startRecordingFromQuickAction()
    }

    private func requestTogglePauseFromQuickAction() {
        recordingSession.togglePauseResumeFromQuickAction()
    }

    private func deleteNotes(_ notes: [VoiceNote]) {
        withAnimation {
            for note in notes {
                deleteNoteAndAudio(note)
            }
        }
    }

    @ViewBuilder
    private func moveToFolderMenu(for note: VoiceNote) -> some View {
        let configured = folders.folders
        if !configured.isEmpty {
            Menu {
                ForEach(configured, id: \.slot) { folder in
                    Button {
                        _ = moveNote(note.id, toSlot: folder.slot)
                    } label: {
                        Label(folder.name, systemImage: note.folderSlot == folder.slot ? "checkmark" : "folder")
                    }
                }
                Divider()
                Button {
                    _ = moveNote(note.id, toSlot: NoteFolderSlots.unfiled)
                } label: {
                    Label(NoteFolderCopy.noFolder, systemImage: NoteFolderSlots.isFolder(note.folderSlot) ? "tray" : "checkmark")
                }
            } label: {
                Label("Move to", systemImage: "folder")
            }
        }
    }

    /// Returns whether the note changed folder.
    private func moveNote(_ noteID: UUID, toSlot slot: Int) -> Bool {
        guard let note = voiceNotes.first(where: { $0.id == noteID }), note.folderSlot != slot else { return false }
        withAnimation {
            note.folderSlot = slot
        }
        try? modelContext.save()
        return true
    }

    private func saveFolder(slot: Int, name: String, colorIndex: Int) {
        let records = folderRecords.filter { $0.slot == slot }
        if let kept = folders.folder(forSlot: slot) {
            kept.name = name
            kept.colorIndex = colorIndex
            kept.modifiedAt = Date()
            // Drop copies another device created for the same slot.
            for record in records where record !== kept {
                modelContext.delete(record)
            }
        } else {
            modelContext.insert(NoteFolder(slot: slot, name: name, colorIndex: colorIndex))
            folderFilter = .folder(slot)
        }
        try? modelContext.save()
    }

    private func removeFolder(slot: Int) {
        for note in voiceNotes where note.folderSlot == slot {
            note.folderSlot = NoteFolderSlots.unfiled
        }
        for record in folderRecords where record.slot == slot {
            modelContext.delete(record)
        }
        if folderFilter == .folder(slot) {
            folderFilter = .all
        }
        try? modelContext.save()
    }

    private func deleteNote(_ note: VoiceNote) {
        withAnimation {
            deleteNoteAndAudio(note)
        }
    }

    private func deleteNoteAndAudio(_ note: VoiceNote) {
        guard !recordingSession.isRecording(note) else { return }
        transcriptionService.discardTranscription(for: note)
        transcriptionService.segmentProgressStore.deleteRetainedAttempts(for: note.id)
        transcriptionService.segmentProgressStore.delete(for: note.id)
        transcriptionService.segmentProgressStore.removeWorkingCopy(for: note.id)
        AudioTrimmer.discard(noteID: note.id)

        if !note.audioFilePath.isEmpty {
            cloudManager.deleteFile(at: note.audioFilePath)
        }

        if selectedNoteID == note.id {
            if usesSplitLayout {
                selectedNoteID = voiceNotes.first { $0.id != note.id }?.id
            } else {
                selectedNoteID = nil
                compactNavigationPath = []
            }
        }

        modelContext.delete(note)
    }

    private func cancelTranscription(for note: VoiceNote) {
        transcriptionService.cancelTranscription(for: note)
    }

    private func isRecordingPaused(_ note: VoiceNote) -> Bool {
        audioService.isRecording
            && audioService.isPaused
            && note.isTranscribing
            && note.duration <= 0
    }
}

// MARK: - Voice Note Row (moved to NoteRowViews.swift)

// MARK: - Recording Controls

struct RecordingControls: View {
    /// The default language from Settings. A chosen language overrides
    /// auto-detect for every recording, which is easy to forget, so the
    /// control shows the language the next recording will use.
    @AppStorage(Qwen3ASRDefaults.selectedLanguageKey) private var selectedLanguage = "auto"
    @ObservedObject var session: RecordingSession
    @ObservedObject var audioService: AudioRecordingService
    @ObservedObject var transcriptionService: TranscriptionService
    @ObservedObject private var englishModel = EnglishModelDownload.shared
    @ObservedObject private var warmUpStatus = ModelWarmUpStatus.shared
    let onManageModels: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var timerSheetRequest: RecordingTimerSheetRequest?
    /// Set from the bar's own width, not the device: an iPad sidebar, iPad
    /// split view and a narrow Mac window all give it less than 340 pt.
    @State private var isNarrow = false

    /// Below this width the bar drops the "Language" caption and steps its buttons down a size.
    static let narrowWidth: CGFloat = 340

    private var itemSpacing: CGFloat { 8 }
    private var pillPadding: CGFloat { isNarrow ? 10 : 12 }
    private var sideButtonSize: CGFloat { isNarrow ? 44 : 48 }
    private var mainButtonSize: CGFloat { isNarrow ? 52 : 56 }

    private var controlPhase: RecordingControlPhase {
        session.controlPhase
    }

    private var canStopRecording: Bool {
        session.canStopRecording
    }

    private var isModelLoading: Bool {
        guard let modelManager = transcriptionService.modelManager else { return false }
        return modelManager.modelState == .loading
            || modelManager.modelState == .prewarming
    }

    private var isModelLoaded: Bool {
        guard let modelManager = transcriptionService.modelManager else { return false }
        return modelManager.isModelLoaded()
    }

    private var modelManager: ModelManager? {
        transcriptionService.modelManager
    }

    /// Green when a transcription started now waits for no model to load or
    /// compile: after an app or system update the warm-up compiles each model
    /// once, and the dot stays orange until the ones this choice needs are done.
    private var statusTint: Color {
        if audioService.microphonePermission == .denied { return .orange }
        let ready: Color = warmUpStatus.pending.contains(.speakers) ? .orange : VoicelyTheme.barReady
        // English goes to Parakeet, which loads when a recording needs it;
        // until it is on the device, Qwen3-ASR takes its work.
        if nextRecordingLanguageName != nil && englishModel.isReady {
            return warmUpStatus.pending.contains(.parakeet) ? .orange : ready
        }
        guard let modelManager else { return VoicelyTheme.barSecondary }
        switch modelManager.modelState {
        case .loaded: return ready
        case .loading, .prewarming: return .orange
        case .unloaded:
            // A model that loads when needed is ready all the same.
            return transcriptionService.loadsQwenOnDemand && modelManager.errorMessage == nil ? ready : VoicelyTheme.barSecondary
        }
    }

    private var recordingTint: Color {
        audioService.isPaused ? .orange : .red
    }

    var body: some View {
        Group {
            switch controlPhase {
            case .recording:
                recordingLayout
            case .starting:
                startingLayout
            case .idle:
                idleLayout
            }
        }
        .padding(.vertical, 8)
        .padding(.trailing, 8)
        .padding(.leading, controlPhase == .recording ? (isNarrow ? 14 : 18) : 8)
        .background(recordingControlBackground)
        .overlay(recordingControlBorder)
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.55 : 0.26), radius: 20, x: 0, y: 18)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width < Self.narrowWidth
        } action: { narrow in
            isNarrow = narrow
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: controlPhase)
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: audioService.isPaused)
        .onAppear {
            audioService.prewarmRecordingSessionIfPossible()
            session.registerLiveActivityControls()
        }
        .onChange(of: audioService.hasPermission) { _, _ in
            audioService.prewarmRecordingSessionIfPossible()
        }
        .alert("Microphone Access Is Off", isPresented: $audioService.isShowingMicrophoneDeniedNotice) {
            Button("Open Settings") { MicrophoneSettings.open() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(MicrophoneSettings.deniedExplanation)
        }
        .alert("No Microphone Found", isPresented: $audioService.isShowingNoMicrophoneNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Connect a microphone or headset, or choose an input device in System Settings › Sound, then try again.")
        }
        .sheet(item: $timerSheetRequest) { request in
            RecordingTimerSheet(session: session, request: request)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifiers.Library.recordingControls)
    }

    private var recordingControlBackground: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(VoicelyTheme.barBackground)
    }

    private var recordingControlBorder: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(VoicelyTheme.barBorder, lineWidth: 1)
    }

    /// The Speech Language setting, which this menu and Settings both change.
    private var nextRecordingLanguageKey: String {
        Qwen3ASRDefaults.languageKey(selectedLanguage)
    }

    private var nextRecordingLanguageName: String? {
        Qwen3ASRDefaults.languageHint(forSelectedLanguageKey: nextRecordingLanguageKey)
    }

    private func languageLabel(for key: String) -> String {
        SpeechLanguageCopy.name(for: key, englishModel: englishModel.display)
    }

    private var languageChoice: Binding<String> {
        Binding(
            get: { nextRecordingLanguageKey },
            set: { selectedLanguage = $0 }
        )
    }

    private var idleLayout: some View {
        HStack(spacing: itemSpacing) {
            Menu {
                Picker("Speech Language", selection: languageChoice) {
                    ForEach(Qwen3ASRDefaults.languageKeys, id: \.self) { key in
                        Text(languageLabel(for: key)).tag(key)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Button("Speech Settings…") {
                    onManageModels()
                }
            } label: {
                HStack(spacing: isNarrow ? 8 : 10) {
                    Circle()
                        .fill(statusTint)
                        .frame(width: 8, height: 8)
                    if isNarrow {
                        languageNameText
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Language")
                                .font(.system(size: 11))
                                .foregroundStyle(VoicelyTheme.barSecondary)
                                .lineLimit(1)
                            languageNameText
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(VoicelyTheme.barSecondary)
                }
                .padding(.horizontal, pillPadding)
                .frame(height: sideButtonSize)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel("Speech language: \(languageLabel(for: nextRecordingLanguageKey))")
            .accessibilityIdentifier(AccessibilityIdentifiers.Library.recordingModelPickerButton)

            timerMenu(isRecording: false)
                .layoutPriority(1)
            recordButton
                .layoutPriority(1)
        }
    }

    /// One line, cut at the end when it does not fit; never wraps.
    private var languageNameText: some View {
        Text(SpeechLanguageCopy.shortName(for: nextRecordingLanguageKey))
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(VoicelyTheme.barText)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private func timerMenu(isRecording: Bool) -> some View {
        RecordingTimerMenu(session: session, isRecording: isRecording, diameter: sideButtonSize) { request in
            timerSheetRequest = request
        }
        .equatable()
    }

    private var startingLayout: some View {
        HStack(spacing: itemSpacing) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(VoicelyTheme.barText)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Starting recording")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(VoicelyTheme.barText)
                    Text("Preparing microphone…")
                        .font(.caption2)
                        .foregroundStyle(VoicelyTheme.barSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, pillPadding)
            .frame(height: sideButtonSize)
            .frame(maxWidth: .infinity)

            Circle()
                .fill(VoicelyTheme.barPill.opacity(0.45))
                .frame(width: mainButtonSize, height: mainButtonSize)
                .overlay {
                    Circle()
                        .fill(VoicelyTheme.recordKeyDot.opacity(0.6))
                        .frame(width: 20, height: 20)
                }
        }
        .accessibilityLabel("Starting recording")
    }

    private var recordingLayout: some View {
        VStack(spacing: 8) {
            if session.recordingUsesParakeet {
                recordingLanguageRow
            }
            if let schedule = session.stopSchedule {
                RecordingStopStatusRow(session: session, schedule: schedule)
            }
            if let notice = audioService.silentInputNotice {
                silentInputRow(notice)
            }
            if let notice = audioService.microphoneSwitchNotice {
                microphoneSwitchRow(notice)
            }
            recordingButtonsRow
        }
        .animation(.easeInOut(duration: 0.2), value: audioService.microphoneSwitchNotice)
        .animation(.easeInOut(duration: 0.2), value: audioService.silentInputNotice)
    }

    private func silentInputRow(_ notice: String) -> some View {
        Label(notice, systemImage: "mic.slash.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(VoicelyTheme.warningText)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(VoicelyTheme.warningText.opacity(0.18))
            )
            .transition(.opacity)
            .accessibilityIdentifier(AccessibilityIdentifiers.Library.silentInputNotice)
    }

    private func microphoneSwitchRow(_ notice: String) -> some View {
        Label(notice, systemImage: "mic.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(VoicelyTheme.barText)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(VoicelyTheme.barPauseFill.opacity(0.7))
            )
            .transition(.opacity)
    }

    /// A recording with English & European chosen says so, and can switch to
    /// All supported languages (Qwen3-ASR first) once when it turns out to need it.
    private var recordingLanguageRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "character.bubble")
                Text(SpeechLanguageCopy.shortName(for: "english"))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(VoicelyTheme.warningText)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Speech language: \(SpeechLanguageCopy.name(for: "english"))")

            Spacer(minLength: 4)

            Button {
                session.switchRecordingToAutoDetect()
            } label: {
                Text("Other languages? Switch")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VoicelyTheme.barText)
                    .lineLimit(1)
                    // German and French need about 40 pt more than a
                    // 6.1-inch iPhone gives this row; shrink before truncating.
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(VoicelyTheme.barPauseFill))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(AccessibilityIdentifiers.Library.switchToAutoDetectButton)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(VoicelyTheme.barPauseFill.opacity(0.7))
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifiers.Library.recordingLanguageStatus)
    }

    private var recordingButtonsRow: some View {
        HStack(spacing: 8) {
            PulsingRecordDot(isPaused: audioService.isPaused, size: 8)

            AudioWaveformView(
                isAnimating: audioService.isRecording && !audioService.isPaused,
                audioService: audioService,
                barColor: VoicelyTheme.waveform
            )
            .frame(height: 32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()

            RecordingClockReader(clock: audioService.clock) { elapsed in
                Text(formatDuration(elapsed))
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(VoicelyTheme.barText)
                    // The waveform gives up width first; the clock never wraps.
                    .fixedSize()
            }
            .layoutPriority(1)

            Button(action: { session.togglePauseResume() }) {
                Image(systemName: audioService.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(VoicelyTheme.barText)
                    .frame(width: sideButtonSize, height: sideButtonSize)
                    .background(VoicelyTheme.barPauseFill, in: Circle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .accessibilityLabel(audioService.isPaused ? "Resume" : "Pause")
            .accessibilityIdentifier(AccessibilityIdentifiers.Library.pauseRecordingButton)

            timerMenu(isRecording: true)
                .layoutPriority(1)
            // Stop is held off for the first second. Nothing else redraws
            // these controls as time passes, so the clock does it.
            RecordingClockReader(clock: audioService.clock) { _ in stopButton }
                .layoutPriority(1)
        }
    }

    private var recordButton: some View {
        // Stays tappable without permission: an undecided user is asked on the
        // spot, and a user who turned the microphone off is told where to turn it on.
        let microphoneOff = audioService.microphonePermission == .denied
        return Button(action: { session.startRecording() }) {
            ZStack {
                Circle()
                    .fill(microphoneOff ? VoicelyTheme.barSecondary.opacity(0.6) : VoicelyTheme.barPill)
                if microphoneOff {
                    Image(systemName: "mic.slash.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(VoicelyTheme.barPillText.opacity(0.75))
                } else {
                    Circle()
                        .fill(VoicelyTheme.recordKeyDot)
                        .frame(width: 20, height: 20)
                }
            }
            .frame(width: mainButtonSize, height: mainButtonSize)
            .contentShape(Circle())
            .accessibilityIdentifier(AccessibilityIdentifiers.Library.recordButton)
        }
        .buttonStyle(.plain)
        .disabled(session.isStartingRecording)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Start Recording")
        .accessibilityHint(microphoneOff ? "Microphone access is off" : "")
        .accessibilityIdentifier(AccessibilityIdentifiers.Library.recordButton)
    }

    private var stopButton: some View {
        Button(action: { session.stopRecording() }) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(Color.white)
                .frame(width: 13, height: 13)
                .frame(width: mainButtonSize, height: mainButtonSize)
                .background(Circle().fill(VoicelyTheme.record))
        }
        .buttonStyle(.plain)
        .disabled(!canStopRecording)
        .opacity(canStopRecording ? 1 : 0.55)
        .accessibilityLabel("Stop Recording")
        .accessibilityIdentifier(AccessibilityIdentifiers.Library.stopRecordingButton)
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

}

// MARK: - Voice Note Detail

/// Playback identity excludes transient transcript and progress updates.
struct AudioPlaybackSelection: Equatable {
    let noteID: UUID
    let filePath: String

    init?(noteID: UUID, filePath: String, isRecording: Bool, isPreparingAudio: Bool = false) {
        guard !isRecording, !isPreparingAudio, !filePath.isEmpty else { return nil }
        self.noteID = noteID
        self.filePath = filePath
    }
}

struct VoiceNoteDetailView: View {
    let note: VoiceNote
    @ObservedObject var audioService: AudioRecordingService
    @Binding var showingSettings: Bool
    var isPreparingAudio = false
    /// Title of the note this device is transcribing, to explain a queue position.
    var activeTranscriptionTitle: String?
    var sidebarIsHidden = false
    /// The library search, trimmed; its matches are marked in the transcript.
    var searchQuery = ""
    var recordingBottomClearance: CGFloat = 108
    var usesCompactRecordingNavigation = false
    /// False beside the list on a sideways iPhone, where the page sits outside
    /// any navigation stack and has no bar to hold its buttons.
    var hasNavigationBar = true
    /// The wide layout's folder tag and "More" menu actions, which belong to the library.
    var folderName: String? = nil
    var moveToFolderMenu: (() -> AnyView)? = nil
    var onDelete: (() -> Void)? = nil
    /// Shown in the wide layout's top bar while the sidebar is hidden.
    var onShowSidebar: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject var transcriptionService: TranscriptionService
    @State private var speakerPresentation: SpeakerTranscriptPresentation?
    @State private var liveSpeakers: [NoteSpeakerSummary.Entry] = []
    @State private var speakerCount = 0
    @State private var speakerPlaybackTimeline: SpeakerPlaybackTimeline?
    @State private var speakerNameEditRequest: SpeakerNameEditRequest?
    @State private var speakerRenameError: String?
    @State private var speakerLabelsRemovalFailed = false
    @State private var showLoadModelPrompt = false
    @State private var showingShareSheet = false
    /// During a re-transcription the new text is shown; this switches back
    /// to the transcript that stays in place until the new one completes.
    @State private var showsCurrentTranscriptDuringRetranscription = false
    @State private var showingRetranscribeConfirmation = false
    /// Whether the note's text is in languages Parakeet knows, which picks the
    /// language a re-transcription offers first. Read off the main actor on opening.
    @State private var transcriptSuitsParakeet: Bool?
    @State private var copyConfirmVisible = false
    @State private var retainedAttempts: [RetainedTranscriptionAttempt] = []
    @State private var transcriptionRequestError: String?
    @StateObject private var audioPlayer = AudioPlayerService()
    @State private var loadedAudioSelection: AudioPlaybackSelection?
    @State private var isScrubbingWaveform = false
    @State private var playerCardReachedTop = false
    /// The wide layout's top bar shows the title once the page title scrolls under it.
    @State private var wideTitleScrolledAway = false
    @State private var showingDeleteConfirmation = false
    @State private var searchMatches: [NSRange] = []
    @State private var currentSearchMatch = 0
    @State private var searchJump = 0
    /// Editing the recording at a transcript slice boundary.
    @State private var isChoosingTrim = false
    @State private var trimCut: TranscriptTrimCut?
    /// The tapped sentence the cut still sits at; nil once the cut is adjusted.
    @State private var trimSentence: Int?
    @State private var trimAlignment: TrimAlignment?
    @State private var trimHover: (cut: TranscriptTrimCut, action: AudioTrimmer.Action)?
    @State private var trimSummary: (audioPath: String, message: String)?
    @State private var trimSuggestions: (input: TrimSuggestionInput, result: MeetingCutSuggestions, alignment: TrimAlignment)?
    @State private var isFindingTrimSuggestions = false
    /// Bumped to scroll the transcript to the pending cut.
    @State private var trimJump = 0
    /// Notes whose trim is still writing audio. The page shows other notes
    /// while one runs, and only the note being trimmed waits for it.
    @State private var trimmingNoteIDs: Set<UUID> = []
    @State private var trimError: String?
    @State private var trimUndoRecord: AudioTrimRecord?
    /// Titles of the split-off recordings an undo would delete, while asking.
    @State private var undoTrimDeletedTitles: [String]?
    @State private var transcriptEdit: TranscriptEdit?
    @State private var transcriptEditStart: Int?
    /// The transcript changed during the edit; the user picks one version.
    @State private var showingEditConflict = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isLocallyTranscribing: Bool {
        transcriptionService.isLocallyTranscribing(note)
    }

    private var isAwaitingTranscription: Bool {
        transcriptionService.isQueuedForLocalTranscription(note)
    }

    private var isRemoteTranscribing: Bool {
        transcriptionService.isTranscribingOnAnotherDevice(note)
    }

    /// The note's audio, or for an import that failed before it got a
    /// listening copy, the working copy kept for a retry.
    private var hasTranscribableAudio: Bool {
        !note.audioFilePath.isEmpty
            || transcriptionService.segmentProgressStore.existingWorkingCopyURL(for: note.id) != nil
    }

    private var waitReason: TranscriptionWaitReason? {
        transcriptionService.waitReason(for: note)
    }

    private var hasVisibleTranscript: Bool {
        !note.transcription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var recordingPhase: RecordingNotePhase {
        RecordingNotePhase(
            isTranscribing: note.isTranscribing,
            duration: note.duration,
            hasVisibleTranscript: hasVisibleTranscript,
            isOwnedByTranscriptionJob: isLocallyTranscribing || isAwaitingTranscription || isRemoteTranscribing
        )
    }

    private var isLiveUpdatingTranscript: Bool { recordingPhase.isLiveUpdatingTranscript }

    private var isRecordingInProgress: Bool { recordingPhase.isRecording }

    private var isRecordingPaused: Bool {
        isRecordingInProgress && audioService.isPaused
    }

    private var isFinalizingTranscription: Bool { recordingPhase.isFinalizing }

    private var isTranscribingHere: Bool {
        isLocallyTranscribing || isLiveUpdatingTranscript || isRecordingInProgress || isFinalizingTranscription
    }

    /// Another device holds the note, with or without text. Not offered while
    /// that device is still recording: the audio does not exist yet.
    private var shouldShowTakeOverAction: Bool {
        transcriptionService.canTakeOver(note)
    }

    /// Text that is already there is only replaced after the user confirms.
    private func takeOverTranscription() {
        if note.transcription.isEmpty {
            requestTranscription(takeOver: true)
        } else {
            showingRetranscribeConfirmation = true
        }
    }

    private var shouldShowPendingState: Bool {
        transcriptionService.shouldShowPendingState(note)
    }

    private var shouldShowPrimaryTranscribeActionInBody: Bool {
        isAwaitingTranscription || shouldShowPendingState
            || note.transcriptionOutcome == .noSpeech || note.transcriptionOutcome == .failed
    }

    private var localTranscriptionProgress: Float {
        if isLocallyTranscribing {
            return transcriptionService.localProgress(for: note)
        }
        return max(0, min(note.transcriptionProgress, 1))
    }

    private var shouldShowComputeTelemetry: Bool {
        // Demo notes have no measured speed, so the card would show zeros.
        isTranscribingHere && !AppRuntime.isDemoMode
    }

    private var fallbackTelemetrySnapshot: TranscriptionTelemetrySnapshot {
        .inactive(describing: [transcriptionService.expectedTelemetryModel(for: note.id)],
                  qwenBackend: transcriptionService.qwenBackend)
    }

    private static let detailPageSpace = "NoteDetailPage"
    private static let playerCardPadding: CGFloat = 16
    private static let pinnedPlayerHeight: CGFloat = 86

    /// The iPhone page, also used in a narrow iPad window: there the split view
    /// collapses into a stack, and the page needs the system bar's back button.
    private var usesCompactDetailLayout: Bool {
        horizontalSizeClass == .compact
    }

    /// Caps the detail content width only on Mac (Catalyst). On a very wide
    /// window — e.g. fullscreen on an ultrawide display — an unconstrained
    /// layout stretches the waveform and transcript across the whole screen.
    /// iPhone/iPad always fill, so no width is wasted there.
    private var detailContentMaxWidth: CGFloat {
        ProcessInfo.processInfo.isMacCatalystApp ? 1100 : .infinity
    }

    /// Shown under the transcription header when re-running would use
    /// another engine than the one that wrote the text, such as a note from
    /// before Qwen3-ASR. nil when a re-run uses the same engine, there's
    /// nothing to re-transcribe yet, or transcription is currently running.
    private var retranscribeModelHint: String? {
        guard !note.transcription.isEmpty,
              !shouldShowTakeOverAction,
              !isTranscribingHere,
              !isRemoteTranscribing,
              let current = note.transcriptionModelDisplayName else {
            return nil
        }
        let next = Self.engineDisplayName(
            languageKey: retranscribeLanguage.key, englishModelReady: EnglishModelDownload.shared.isReady)
        guard next != current else { return nil }
        return String(localized: "Re-transcribe will use \(next)")
    }

    /// The language a re-run uses unless the user picks the other one: the
    /// note's own, which `TranscriptionService.noteLanguage(for:)` reads.
    private var retranscribeLanguage: RunLanguageStore.Entry {
        transcriptionService.noteLanguage(for: note, transcriptSuitsParakeet: transcriptSuitsParakeet)
    }

    /// Changes when the text to read does; empty while it is still being
    /// written, so a running transcription does not set off a read per slice.
    private var transcriptLanguageReadID: [String] {
        isLocallyTranscribing || isRemoteTranscribing ? [] : [note.id.uuidString, note.transcription]
    }

    static func retranscribeButtonTitle(languageKey: String) -> String {
        SpeechLanguageCopy.retranscribeTitle(for: languageKey)
    }

    /// The engine that writes the text for `languageKey`: Qwen3-ASR takes
    /// English & European too until that model is on the device.
    static func engineDisplayName(languageKey: String, englishModelReady: Bool) -> String {
        languageKey == "english" && englishModelReady
            ? SpeechModelKind.parakeet.displayName : Qwen3ASRDefaults.modelDisplayName
    }

    private var retranscribeConfirmationMessage: String {
        let engines = SpeechLanguageCopy.description(for: retranscribeLanguage.key)
        if isRemoteTranscribing {
            return String(localized: "This device takes over and transcribes the whole recording. \(engines) The current transcript is kept until the new one finishes.")
        }
        return String(localized: "\(engines) The new text replaces the current transcript, and speakers are labeled when more than one is heard.")
    }

    private var audioPlaybackSelection: AudioPlaybackSelection? {
        AudioPlaybackSelection(noteID: note.id, filePath: note.audioFilePath, isRecording: isRecordingInProgress, isPreparingAudio: isPreparingAudio)
    }

    private var shouldShowAudioPlayerCard: Bool {
        !note.audioFilePath.isEmpty && !isRecordingInProgress && !isPreparingAudio
    }

    private struct SpeakerPresentationInput: Equatable {
        var noteID: UUID
        var text: String
        var audioPath: String
        var timeline: Data?
        var script: ChineseScript
    }

    private var speakerPresentationInput: SpeakerPresentationInput {
        SpeakerPresentationInput(noteID: note.id, text: note.transcription, audioPath: note.audioFilePath,
                                 timeline: note.transcriptSpansData, script: ChineseScriptSetting.shared.script)
    }

    private struct SpeakerPlaybackTimeline {
        let input: SpeakerPresentationInput
        let spans: [TranscriptSpan]
        /// With Parakeet's word times, which place the cuts of a trim.
        let timedSpans: [TranscriptSpan]
    }

    private struct SpeakerNameEditRequest: Identifiable {
        let id: UUID
        let text: String
        let speakers: SpeakerTranscript
    }

    private var speakerPlaybackSpans: [TranscriptSpan]? {
        guard let cached = speakerPlaybackTimeline, cached.input == speakerPresentationInput else { return nil }
        return cached.spans
    }

    private var transcriptForSharing: String { speakerPresentation?.shareText ?? note.displayTranscription }

    private var canEditSpeakerNames: Bool {
        !isTranscribingHere && !isAwaitingTranscription && !isRemoteTranscribing
    }

    private func makeSpeakerNameRequest() -> SpeakerNameEditRequest? {
        guard canEditSpeakerNames, let speakers = note.speakerTranscript else { return nil }
        return SpeakerNameEditRequest(id: note.id, text: note.transcription, speakers: speakers)
    }

    private func editSpeakerNames() {
        speakerNameEditRequest = makeSpeakerNameRequest()
    }

    private func validateSpeakerNameRequest(_ request: SpeakerNameEditRequest) throws {
        guard canEditSpeakerNames, note.id == request.id, note.transcription.utf8.elementsEqual(request.text.utf8)
        else { throw SpeakerNameSaveError.changed }
    }

    private func startInlineSpeakerRename(_ speakerID: Int) -> TappableTranscriptView.SpeakerRenameSession? {
        guard let request = makeSpeakerNameRequest(), request.speakers.speakerIDs.contains(speakerID) else {
            return nil
        }
        return .init(initialName: request.speakers.customName(for: speakerID) ?? "",
                     defaultName: String(localized: "Speaker \(speakerID)")) { name in
            try validateSpeakerNameRequest(request)
            try note.saveSpeakerName(name, for: speakerID, matching: request.speakers)
        }
    }

    private func refreshSpeakerPresentation(input: SpeakerPresentationInput) {
        // Playback updates continuously; do not decode a note's word timing
        // payload every time the playback cursor moves.
        let timedSpans = note.transcriptSpans
        let spans = timedSpans?.map { $0.withoutWordTimings() }
        speakerPlaybackTimeline = timedSpans.map {
            SpeakerPlaybackTimeline(input: input, spans: $0.map { $0.withoutWordTimings() }, timedSpans: $0)
        }
        let speakers = note.speakerTranscript
        speakerCount = Set(speakers?.units.compactMap(\.speaker) ?? []).count
        if isRecordingInProgress, let speakers {
            liveSpeakers = NoteSpeakerSummary.build(
                text: note.displayTranscription, speakers: speakers, spans: spans,
                totalDuration: spans?.map(\.end).max()
            ).speakers
        } else {
            liveSpeakers = []
        }
        speakerPresentation = speakers.flatMap {
            SpeakerTranscriptPresentation(text: note.displayTranscription, speakers: $0,
                                          fallbackSpans: spans ?? [], label: $0.displayName(for:))
        }
    }

    private func removeSpeakerLabels() {
        guard let context = note.modelContext, !note.isDeleted, note.speakerTranscript != nil else { return }
        let previous = note.transcriptSpansData
        guard note.setSpeakerTranscript(nil) else { return }
        do {
            try context.save()
            speakerLabelsRemovalFailed = false
        } catch {
            note.transcriptSpansData = previous
            speakerLabelsRemovalFailed = true
        }
    }

    @ViewBuilder
    private var speakerLabelingControls: some View {
        if !isChoosingTrim {
            if speakerPresentation != nil {
                PlaybackSteadyMenu(isPlaying: audioPlayer.isPlaying, state: menuState) {
                    Menu {
                        Button("Edit Speaker Names", action: editSpeakerNames)
                            .disabled(!canEditSpeakerNames)
                            .accessibilityIdentifier("EditSpeakerNames")
                        Button("Remove Speaker Labels", role: .destructive, action: removeSpeakerLabels)
                    } label: {
                        Label("Speaker Labels", systemImage: "person.2.wave.2")
                            .font(.footnote.weight(.medium))
                    }
                    .fixedSize()
                    .menuStyle(.borderlessButton)
                    .accessibilityIdentifier("SpeakerLabelsMenu")
                }
                .equatable()
            }
        }
        speakerLabelingError
    }

    @ViewBuilder
    private var speakerLabelingError: some View {
        if speakerLabelsRemovalFailed {
            Label("The speaker labels could not be saved. Your transcript is unchanged.",
                  systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("SpeakerLabelingError")
        }
    }

    // MARK: Edit the text

    private var isEditing: Bool { transcriptEdit != nil }

    /// A run or a trim that finishes during an edit would replace it, so the
    /// edit waits for them, and they can't start while it is open.
    private var canEditText: Bool {
        hasVisibleTranscript && !isEditing && !isChoosingTrim && !isTrimming && !isTranscribingHere
            && !isAwaitingTranscription && !isRemoteTranscribing && !shouldShowPendingState
    }

    private var editTextButton: some View {
        Button(action: beginEditing) {
            Label("Edit Text", systemImage: "square.and.pencil")
        }
        .disabled(!canEditText)
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.editTextButton)
    }

    private func beginEditing() {
        guard canEditText else { return }
        transcriptEditStart = editStartLocation
        transcriptEdit = TranscriptEdit(note: note)
    }

    /// Opens the editor at the search match or the sentence last played.
    private var editStartLocation: Int? {
        if searchMatches.indices.contains(currentSearchMatch) { return searchMatches[currentSearchMatch].location }
        guard audioPlayer.currentTime > 0, let spans = trimSpans else { return nil }
        let units = TranscriptTimeline.units(text: note.transcription, spans: spans)
        return TranscriptTimeline.unitIndex(at: audioPlayer.currentTime, in: units).map { units[$0].range.location }
    }

    /// Done, and leaving the page: the edit is saved either way.
    private func endEditing() {
        transcriptEdit?.save()
        transcriptEdit = nil
        showingEditConflict = false
    }

    private var doneEditingButton: some View {
        Button("Done", action: endEditing)
            .fontWeight(.semibold)
            .tint(VoicelyTheme.accent)
            .accessibilityIdentifier(AccessibilityIdentifiers.Detail.doneEditingButton)
    }

    /// Covers the page, which keeps its scroll position for when the edit ends.
    private var editingPage: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if hidesNavigationBar || !hasNavigationBar {
                    HStack {
                        Text("Edit Text").font(.headline)
                        Spacer(minLength: 12)
                        doneEditingButton
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .modifier(WindowControlsClearance())
                    .padding(.horizontal, usesCompactDetailLayout ? 16 : Self.wideSidePadding)
                    .frame(height: 60)
                }
                if usesCompactDetailLayout, shouldShowAudioPlayerCard, verticalSizeClass != .compact {
                    pinnedPlayerCard
                }
                if let transcriptEdit {
                    TranscriptEditor(edit: transcriptEdit, startLocation: transcriptEditStart)
                        .id(ObjectIdentifier(transcriptEdit))
                        .frame(maxWidth: Self.wideColumnWidth)
                        .padding(.horizontal, usesCompactDetailLayout ? 12 : Self.wideSidePadding)
                }
                if !usesCompactDetailLayout, shouldShowAudioPlayerCard {
                    widePlayerBar
                        .padding(.horizontal, Self.wideSidePadding)
                        .padding(.vertical, 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The recording bar is anchored to the screen edge rather than the safe area.
            .padding(.bottom, max(0, floatingBarClearance - geometry.safeAreaInsets.bottom))
        }
        .background(VoicelyTheme.surface)
    }

    // MARK: Trim the end

    private var trimDuration: TimeInterval {
        note.knownDuration ?? AudioDurationMetadata.known(audioPlayer.duration) ?? 0
    }

    private var trimSpans: [TranscriptSpan]? {
        guard let cached = speakerPlaybackTimeline, cached.input == speakerPresentationInput else { return nil }
        return cached.timedSpans
    }

    /// Only a finished transcript with a timeline can be cut, and only while
    /// nothing else is writing to the note.
    private var canTrim: Bool {
        shouldShowAudioPlayerCard && hasVisibleTranscript && !isEditing && !isTranscribingHere
            && !isAwaitingTranscription && !isRemoteTranscribing && !shouldShowPendingState
            && trimSpans?.isEmpty == false && trimDuration >= 0.2
    }

    private struct TrimSuggestionInput: Equatable {
        let transcript: SpeakerPresentationInput
        let duration: TimeInterval
    }

    private var trimSuggestionInput: TrimSuggestionInput? {
        guard isChoosingTrim, trimSpans != nil else { return nil }
        return TrimSuggestionInput(transcript: speakerPresentationInput, duration: trimDuration)
    }

    private func cutDisplayLocation(_ cut: TranscriptTrimCut, spans: [TranscriptSpan]) -> Int {
        let kept = TranscriptTrim.keptLength(of: cut, spans: spans)
        let total = (note.transcription as NSString).length
        guard let speakerPresentation else { return kept }
        return speakerPresentation.trimmedDisplayRange(fromSource: kept, sourceLength: total)?.location
            ?? (speakerPresentation.text as NSString).length
    }

    private var trimmedDisplayRange: NSRange? {
        guard isChoosingTrim, let trimHover, let spans = trimSpans else { return nil }
        let location = cutDisplayLocation(trimHover.cut, spans: spans)
        let total = ((speakerPresentation?.text ?? note.displayTranscription) as NSString).length
        if trimHover.action == .start {
            return NSRange(location: 0, length: location)
        }
        return NSRange(location: location, length: max(0, total - location))
    }

    private var pickTrimSentence: ((Int) -> Void)? {
        guard isChoosingTrim else { return nil }
        return { offset in
            if let trimAlignment { selectCut(trimAlignment.cut(beforeTextAt: offset), sentence: offset) }
        }
    }

    private var cutLines: [TranscriptCutLine] {
        guard isChoosingTrim, let spans = trimSpans else { return [] }
        func line(_ cut: TranscriptTrimCut, suggestion: String? = nil) -> TranscriptCutLine {
            TranscriptCutLine(cut: cut, location: cutDisplayLocation(cut, spans: spans),
                              removedBefore: TrimScale.label(cut.time),
                              removedAfter: TrimScale.label(trimDuration - cut.time),
                              hasFollowingText: cut.partialLength != nil || cut.keptSpans < spans.count,
                              suggestion: suggestion, isBusy: isTrimming || !canTrim)
        }
        if let trimCut { return [line(trimCut)] }
        guard let trimSuggestions, trimSuggestions.input == trimSuggestionInput else { return [] }
        var lines: [TranscriptCutLine] = []
        // The quoted words come from the stored text; show them in the chosen Chinese script.
        if let start = trimSuggestions.result.start, let phrase = start.phrase.map(ChineseScriptSetting.shared.display) {
            lines.append(line(start.cut, suggestion: String(localized:
                "The meeting may have started here: it gets louder and someone says “\(phrase)”."
            )))
        }
        if let end = trimSuggestions.result.end,
           !lines.contains(where: { $0.cut == end.cut }) {
            let reason = end.phrase.map(ChineseScriptSetting.shared.display).map { phrase in
                String(localized: "The meeting may have ended here: it gets quieter after “\(phrase)”.")
            } ?? String(localized: "The meeting may have ended here: it gets much quieter after this.")
            lines.append(line(end.cut, suggestion: reason))
        }
        return lines
    }

    private func hoverCut(_ line: TranscriptCutLine, action: AudioTrimmer.Action, entered: Bool) {
        if entered {
            guard !isTrimming, cutLines.contains(line) else { return }
            trimHover = (line.cut, action)
        } else if trimHover?.cut == line.cut, trimHover?.action == action {
            trimHover = nil
        }
    }

    private func selectMarker(_ line: TranscriptCutLine) {
        guard cutLines.contains(line) else { return }
        selectCut(line.cut)
    }

    private func selectCut(_ cut: TranscriptTrimCut, sentence: Int? = nil) {
        guard isChoosingTrim, !isTrimming, canTrim else { return }
        audioPlayer.pause()
        audioPlayer.seek(to: cut.time)
        trimHover = nil
        trimCut = cut
        trimSentence = sentence
        trimJump += 1
    }

    private func beginChoosingTrim() {
        audioPlayer.pause()
        trimCut = nil
        trimSentence = nil
        trimHover = nil
        isChoosingTrim = true
        trimJump += 1
    }

    private func endChoosingTrim() {
        if audioPlayer.previewCut != nil { audioPlayer.pause() }
        isChoosingTrim = false
        isFindingTrimSuggestions = false
        trimCut = nil
        trimSentence = nil
        trimAlignment = nil
        trimHover = nil
    }

    private func findTrimSuggestions() async {
        guard let input = trimSuggestionInput, let spans = trimSpans else { return }
        isFindingTrimSuggestions = false
        if let cached = trimSuggestions, cached.input == input {
            trimAlignment = cached.alignment
            return
        }
        // Until the scan ends a cut can still move, so none can be confirmed.
        isFindingTrimSuggestions = true
        defer { if !Task.isCancelled { isFindingTrimSuggestions = false } }
        let text = input.transcript.text
        let speakers = note.speakerTranscript
        let duration = input.duration
        let alignment = await Task.detached(priority: .userInitiated) {
            TrimAlignment(text: text, spans: spans, speakers: speakers, duration: duration)
        }.value
        guard !Task.isCancelled, trimSuggestionInput == input else { return }
        trimAlignment = alignment
        if let cut = trimCut, cut.time > duration { selectCut(alignment.lastWords) }
        let cuts = alignment.suggestions
        let lastKnownStart = max(spans.last?.start ?? 0, speakers?.units.compactMap(\.start).last ?? 0,
                                 spans.last?.wordTimings?.map(\.end).max() ?? 0)
        guard let url = await CloudStorageManager.shared.prepareFileForReading(at: input.transcript.audioPath),
              !Task.isCancelled else { return }
        let scan = Task.detached(priority: .utility) {
            let levels = try MeetingEnd.loudness(of: url)
            var refined = alignment
            refined.refineEnd(levels: levels, lastKnownStart: lastKnownStart)
            return (MeetingCutSuggestions.find(in: levels, text: text, spans: spans, cuts: cuts), refined)
        }
        let result = try? await withTaskCancellationHandler {
            try await scan.value
        } onCancel: {
            scan.cancel()
        }
        guard !Task.isCancelled, trimSuggestionInput == input, let result else { return }
        trimAlignment = result.1
        trimSuggestions = (input, result.0, result.1)
        // A cut can be placed before the scan ends. Move it to where the quiet
        // tail puts it, even during a preview: that plays the wrong position.
        if let current = trimCut {
            let cut = result.1.updated(current, sentence: trimSentence, from: alignment)
            if cut != current { selectCut(cut, sentence: trimSentence) }
        }
        if trimCut == nil { trimJump += 1 }
    }

    private var isTrimming: Bool { trimmingNoteIDs.contains(note.id) }

    private func refreshTrimUndo() {
        trimUndoRecord = AudioTrimmer.undoRecord(for: note)
    }

    private func performTrim(_ line: TranscriptCutLine, action: AudioTrimmer.Action) {
        guard canTrim, !isTrimming, !isFindingTrimSuggestions, cutLines.contains(line), line.canPerform(action, duration: trimDuration) else { return }
        let trimmedNote = note
        trimmingNoteIDs.insert(trimmedNote.id)
        trimHover = nil
        audioPlayer.pause()
        Task { @MainActor in
            defer { trimmingNoteIDs.remove(trimmedNote.id) }
            do {
                let service = transcriptionService
                try await AudioTrimmer.trim(trimmedNote, at: line.cut, action: action) {
                    !service.isLocallyTranscribing(trimmedNote) && !service.isQueuedForLocalTranscription(trimmedNote)
                        && !service.isTranscribingOnAnotherDevice(trimmedNote)
                }
                // Checkpoints count frames of the audio the note no longer plays.
                transcriptionService.segmentProgressStore.delete(for: trimmedNote.id)
                transcriptionService.segmentProgressStore.removeWorkingCopy(for: trimmedNote.id)
                guard trimmedNote.id == note.id else { return }
                let message: String = switch action {
                case .start: String(localized: "Removed the first \(line.removedBefore).")
                case .end: String(localized: "Removed the last \(line.removedAfter).")
                case .split: String(localized: "Split the last \(line.removedAfter) into a new recording.")
                }
                trimSummary = (trimmedNote.audioFilePath, message)
                endChoosingTrim()
                refreshTrimUndo()
            } catch {
                // Nothing changed; the note shows that when it is opened again.
                guard trimmedNote.id == note.id else { return }
                trimError = error.localizedDescription
            }
        }
    }

    private var canUndoTrim: Bool {
        !isEditing && !isTrimming && !isTranscribingHere && !isAwaitingTranscription && !isRemoteTranscribing
    }

    /// Undo also deletes the recordings split off this one, edits and all, so
    /// it asks first when any are still there.
    private func requestUndoTrim() {
        guard canUndoTrim, let record = trimUndoRecord else { return }
        let titles = note.modelContext.map { AudioTrimmer.splitNotes(of: record, in: $0).map(\.title) } ?? []
        if titles.isEmpty {
            undoTrim()
        } else {
            undoTrimDeletedTitles = titles
        }
    }

    private func undoTrim() {
        guard canUndoTrim else { return }
        audioPlayer.pause()
        do {
            let service = transcriptionService
            try AudioTrimmer.undo(note) { split in
                // The same cleanup as deleting a note from the list: a split-off
                // recording may be transcribing or queued.
                service.discardTranscription(for: split)
                service.segmentProgressStore.deleteRetainedAttempts(for: split.id)
                service.segmentProgressStore.delete(for: split.id)
                service.segmentProgressStore.removeWorkingCopy(for: split.id)
            }
            trimSummary = nil
        } catch {
            trimError = error.localizedDescription
        }
        refreshTrimUndo()
    }

    static func undoTrimDeletionMessage(titles: [String]) -> String {
        if titles.count == 1, let title = titles.first {
            return String(localized: "The recording split off from this one, “\(title)”, will be deleted, along with any changes made to it.")
        }
        return String(localized: "The \(titles.count) recordings split off from this one will be deleted, along with any changes made to them.")
    }

    private var trimButton: some View {
        Button(action: { isChoosingTrim ? endChoosingTrim() : beginChoosingTrim() }) {
            Image(systemName: "scissors")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isChoosingTrim ? VoicelyTheme.onColor : .secondary)
                .frame(minWidth: 34)
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isChoosingTrim ? VoicelyTheme.accent : VoicelyTheme.surfaceRaised)
                )
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isTrimming)
        .help("Trim Recording")
        .accessibilityLabel("Trim Recording")
        .accessibilityIdentifier("TrimRecordingButton")
    }

    @ViewBuilder
    private var trimUndoRow: some View {
        if let record = trimUndoRecord, !isChoosingTrim {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "scissors")
                    .foregroundStyle(.secondary)
                Group {
                    if let trimSummary, trimSummary.audioPath == record.trimmedAudioPath {
                        Text(trimSummary.message)
                    } else {
                        Text("This recording was edited. You can undo this until \(record.expiresAt.formatted(date: .abbreviated, time: .omitted)).")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Undo Trim", action: requestUndoTrim)
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.borderless)
                    .disabled(!canUndoTrim)
                    .accessibilityIdentifier("UndoTrim")
            }
        }
    }

    var body: some View {
        detailPage
        .sheet(item: $speakerNameEditRequest) { request in
            SpeakerNameEditor(speakers: request.speakers) { names in
                try validateSpeakerNameRequest(request)
                try note.saveSpeakerNames(names, matching: request.speakers)
            }
        }
        .alert("Could Not Rename Speaker", isPresented: Binding(
            get: { speakerRenameError != nil },
            set: { if !$0 { speakerRenameError = nil } }
        )) {
            Button("OK", role: .cancel) { speakerRenameError = nil }
        } message: {
            Text(speakerRenameError ?? "")
        }
    }

    private var recordingLanguageKey: String {
        Qwen3ASRDefaults.languageKey(
            transcriptionService.fixedLanguage(for: note.id)?.key ?? transcriptionService.languageSettingKey()
        )
    }

    private var usesInlineRecordingHeader: Bool {
        usesCompactRecordingNavigation && isRecordingInProgress
    }

    private func recordingStatusBarClearance(in geometry: GeometryProxy) -> CGFloat {
        guard usesInlineRecordingHeader else { return 0 }
        // A hidden navigation bar can report zero destination insets during the push.
        // Use the actual window inset and never add more than that inset.
        let windowTop = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.safeAreaInsets.top }
            .first ?? geometry.safeAreaInsets.top
        return max(0, windowTop - max(0, geometry.frame(in: .global).minY))
    }

    @ViewBuilder
    private var detailBodyContent: some View {
        if isRecordingInProgress {
            GeometryReader { geometry in
                ActiveRecordingView(
                    note: note,
                    isPaused: isRecordingPaused,
                    languageKey: recordingLanguageKey,
                    compact: usesCompactDetailLayout,
                    typography: transcriptTypography,
                    presentation: speakerPresentation,
                    speakers: liveSpeakers,
                    // The compact bar is anchored to the screen edge rather than the safe area.
                    bottomClearance: usesCompactRecordingNavigation
                        ? max(0, recordingBottomClearance - geometry.safeAreaInsets.bottom)
                        : recordingBottomClearance,
                    onBack: usesCompactRecordingNavigation ? { dismiss() } : nil
                ) {
                    if usesCompactDetailLayout {
                        headerBlock
                    } else {
                        wideHeader
                    }
                }
                .padding(.top, recordingStatusBarClearance(in: geometry))
            }
        } else if showsWideFinishedLayout {
            wideDetailPage
        } else {
            finishedDetailScrollView
        }
    }

    private var finishedDetailScrollView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerBlock
                metadataRow

                if isPreparingAudio {
                    ProgressView("Preparing audio…")
                } else if shouldShowAudioPlayerCard && trimCut == nil {
                    audioPlayerCard
                }

                transcriptionCard
            }
            .padding(usesCompactDetailLayout ? 16 : 20)
            .frame(maxWidth: detailContentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .onChange(of: SearchTarget(noteID: note.id, query: searchQuery), initial: true) { _, _ in
                findSearchMatches(jumpToFirst: true)
            }
            .onChange(of: note.transcription) { _, _ in
                findSearchMatches(jumpToFirst: false)
            }
        }
        .modifier(TopScrollEdgeEffectHidden(isHidden: hidesNavigationBar))
        .coordinateSpace(name: Self.detailPageSpace)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isChoosingTrim {
                trimControls
                    .padding(.bottom, audioService.isRecording ? recordingBottomClearance : 0)
            } else if floatingBarClearance > 0 {
                // Lets the end of the transcript scroll clear of the recording bar.
                Color.clear
                    .frame(height: floatingBarClearance)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if playerCardReachedTop, shouldShowAudioPlayerCard, trimCut == nil {
                pinnedPlayerCard
            }
        }
        .overlay(alignment: .bottom) {
            if !isChoosingTrim, !searchQuery.isEmpty, !searchMatches.isEmpty || titleMatchesSearch {
                GeometryReader { geometry in
                    SearchMatchBar(
                        current: currentSearchMatch,
                        count: searchMatches.count,
                        isCapped: searchMatches.count >= NoteSearch.matchLimit,
                        onStep: stepSearchMatch(by:)
                    )
                    // The recording bar is anchored to the screen edge rather than the safe area.
                    .padding(.bottom, 12 + max(0, floatingBarClearance - geometry.safeAreaInsets.bottom))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
    }

    /// The recording bar floats over another recording opened on iPhone.
    private var floatingBarClearance: CGFloat {
        usesCompactRecordingNavigation && audioService.isRecording ? recordingBottomClearance : 0
    }

    @ViewBuilder
    private var trimControls: some View {
        if let alignment = trimAlignment, let cut = trimCut, let line = cutLines.first, line.cut == cut {
            TrimPanel(
                line: line, path: note.audioFilePath, duration: trimDuration,
                isAnalyzing: isFindingTrimSuggestions, player: audioPlayer,
                adjust: { selectCut(alignment.cut(at: $0)) }, cancel: endChoosingTrim,
                hover: { hoverCut(line, action: $0, entered: $1) },
                commit: { performTrim(line, action: $0) }
            )
            .id(note.id)
        } else {
            HStack {
                Text(isFindingTrimSuggestions && cutLines.isEmpty ? "Looking for suggested cuts…" : "Tap a sentence to place a cut line.")
                    .font(.footnote)
                    .accessibilityIdentifier("TrimPrompt")
                Spacer()
                afterLastWordsButton
                Button("Cancel", action: endChoosingTrim).frame(minHeight: 44)
            }
            .padding(.horizontal, 18)
            .background(VoicelyTheme.surface)
        }
    }

    @ViewBuilder
    private var afterLastWordsButton: some View {
        if let alignment = trimAlignment {
            Button { selectCut(alignment.lastWords) } label: {
                Label("After Last Sentence", systemImage: "scissors")
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(VoicelyTheme.accent)
            .disabled(isTrimming)
            .accessibilityIdentifier("TrimAfterLastSentence")
        }
    }

    // MARK: - Wide layout (iPad, Mac)

    static let wideColumnWidth: CGFloat = 680
    static let wideSidePadding: CGFloat = 24
    private static let widePageSpace = "WideNoteDetailPage"

    private var showsWidePlayerBar: Bool {
        !isChoosingTrim && (shouldShowAudioPlayerCard || isPreparingAudio)
    }

    private static let widePageEndID = "WidePageEnd"

    private var wideDetailPage: some View {
        VStack(spacing: 0) {
            wideTopBar
            ZStack(alignment: .bottom) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            wideColumnContent
                                .frame(maxWidth: Self.wideColumnWidth, alignment: .leading)
                                .padding(.horizontal, Self.wideSidePadding)
                                .frame(maxWidth: .infinity)
                                .padding(.bottom, showsWidePlayerBar ? 100 : 24)
                            Color.clear
                                .frame(height: 0)
                                .id(Self.widePageEndID)
                        }
                    }
                    #if DEBUG
                    .task(id: note.id) {
                        // Screenshot launches can open a note at its end.
                        guard AppRuntime.isDemoMode,
                              ProcessInfo.processInfo.environment["VOICELY_DEMO_SCROLL_END"] == "1" else { return }
                        try? await Task.sleep(for: .seconds(1.5))
                        proxy.scrollTo(Self.widePageEndID, anchor: .bottom)
                    }
                    #endif
                }
                .modifier(TopScrollEdgeEffectHidden(isHidden: true))
                .coordinateSpace(name: Self.widePageSpace)

                if showsWidePlayerBar {
                    // The transcript fades out under the player instead of meeting it at a hard edge.
                    // It reaches 40 points past the bottom edge, over the home indicator's inset.
                    LinearGradient(
                        stops: [
                            .init(color: VoicelyTheme.surface.opacity(0), location: 0),
                            .init(color: VoicelyTheme.surface, location: 0.4),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 150)
                    .offset(y: 40)
                    .allowsHitTesting(false)

                    widePlayerBar
                        .padding(.horizontal, Self.wideSidePadding)
                        .padding(.bottom, 16)
                }
            }
            .overlay(alignment: .bottom) {
                if !isChoosingTrim, !searchQuery.isEmpty, !searchMatches.isEmpty || titleMatchesSearch {
                    SearchMatchBar(
                        current: currentSearchMatch,
                        count: searchMatches.count,
                        isCapped: searchMatches.count >= NoteSearch.matchLimit,
                        onStep: stepSearchMatch(by:)
                    )
                    .padding(.bottom, showsWidePlayerBar ? 16 + 60 + 12 : 12)
                }
            }
            if isChoosingTrim {
                trimControls.frame(maxWidth: Self.wideColumnWidth)
            }
        }
        .background(VoicelyTheme.surface)
        .confirmationDialog(
            "Delete This Recording?",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { onDelete?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The recording and its transcript will be deleted.")
        }
    }

    private var wideTopBar: some View {
        ZStack {
            if wideTitleScrolledAway {
                Text(note.displayTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(VoicelyTheme.textPrimary)
                    .lineLimit(1)
                    // Clear of the round buttons on both sides.
                    .padding(.horizontal, 180)
                    .transition(.opacity)
            }

            HStack(spacing: 10) {
                if sidebarIsHidden, let onShowSidebar {
                    wideBarButton(systemImage: "sidebar.leading", label: "Show Sidebar", action: onShowSidebar)
                }
                Spacer(minLength: 0)
                wideBarButton(
                    systemImage: copyConfirmVisible ? "checkmark" : "doc.on.doc",
                    label: "Copy Transcript",
                    tint: copyConfirmVisible ? VoicelyTheme.accent : VoicelyTheme.textPrimary,
                    action: copyTranscription
                )
                .disabled(note.transcription.isEmpty)
                .accessibilityIdentifier(AccessibilityIdentifiers.Detail.copyTranscriptionButton)

                wideBarButton(systemImage: "square.and.arrow.up", label: "Share Transcript", action: shareTranscription)
                    .disabled(note.transcription.isEmpty)
                    .accessibilityIdentifier(AccessibilityIdentifiers.Detail.shareTranscriptionButton)

                wideMoreMenu
            }
            .modifier(WindowControlsClearance())
            .padding(.horizontal, Self.wideSidePadding)
        }
        .frame(height: 60)
        .frame(maxWidth: .infinity)
        .background(VoicelyTheme.surface)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(VoicelyTheme.border)
                .frame(height: 1)
                .opacity(wideTitleScrolledAway ? 1 : 0)
        }
        .animation(.easeOut(duration: 0.15), value: wideTitleScrolledAway)
    }

    private func wideBarCircle(systemImage: String, tint: Color = VoicelyTheme.textPrimary) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 16, weight: .regular))
            .foregroundStyle(tint)
            .frame(width: 40, height: 40)
            .background(Circle().fill(VoicelyTheme.background))
            .overlay(Circle().strokeBorder(VoicelyTheme.border, lineWidth: 1))
            .contentShape(Circle())
    }

    private func wideBarButton(
        systemImage: String,
        label: LocalizedStringKey,
        tint: Color = VoicelyTheme.textPrimary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            wideBarCircle(systemImage: systemImage, tint: tint)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// What the menus on this page show, apart from the note's own properties.
    private var menuState: [AnyHashable] {
        [note.id, canEditText, canEditSpeakerNames, speakerPresentation != nil, speakerCount,
         isTranscribingHere, isAwaitingTranscription, isRemoteTranscribing, isTrimming, isRecordingInProgress,
         hasTranscribableAudio, shouldShowPrimaryTranscribeActionInBody, shouldShowTakeOverAction,
         retranscribeModelHint, folderName, note.folderSlot]
    }

    private var wideMoreMenu: some View {
        PlaybackSteadyMenu(isPlaying: audioPlayer.isPlaying, state: menuState) { wideMoreMenuContent }
            .equatable()
    }

    private var wideMoreMenuContent: some View {
        Menu {
            editTextButton

            if let moveToFolderMenu {
                moveToFolderMenu()
            }

            wideTranscriptionActions

            if speakerPresentation != nil {
                Menu {
                    Button("Edit Speaker Names", action: editSpeakerNames)
                        .disabled(!canEditSpeakerNames)
                        .accessibilityIdentifier("EditSpeakerNames")
                    Button("Remove Speaker Labels", role: .destructive, action: removeSpeakerLabels)
                } label: {
                    Label("Speaker Labels", systemImage: "person.2.wave.2")
                }
                .accessibilityIdentifier("SpeakerLabelsMenu")
            }

            if !note.transcription.isEmpty, !isTranscribingHere {
                Section {
                    Text(note.transcriptionModelDisplayName ?? String(localized: "Model Unknown"))
                    if let computeLabel = note.transcriptionComputeBadgeLabel {
                        Text(computeLabel)
                    }
                    if let speedLabel = note.averageTranscriptionSpeedLabel {
                        Text(speedLabel)
                    }
                }
            }

            if onDelete != nil {
                Section {
                    Button(role: .destructive) {
                        showingDeleteConfirmation = true
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .disabled(isRecordingInProgress)
                }
            }
        } label: {
            wideBarCircle(systemImage: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("More")
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.moreMenu)
    }

    /// Transcribe, take over or re-transcribe, as the transcript's header offered them.
    @ViewBuilder
    private var wideTranscriptionActions: some View {
        let isBlocked = !hasTranscribableAudio || isTranscribingHere || isTrimming
            || (isRemoteTranscribing && !shouldShowTakeOverAction)
        if shouldShowTakeOverAction {
            Button {
                takeOverTranscription()
            } label: {
                Label("Take over", systemImage: "arrow.triangle.branch")
            }
            .disabled(isBlocked)
            .accessibilityIdentifier(AccessibilityIdentifiers.Detail.takeOverTranscriptionButton)
        } else if note.transcription.isEmpty {
            if !shouldShowPrimaryTranscribeActionInBody && !isTranscribingHere {
                Button {
                    requestTranscription()
                } label: {
                    Label("Transcribe", systemImage: "wand.and.stars")
                }
                .disabled(isBlocked)
                .accessibilityIdentifier(AccessibilityIdentifiers.Detail.transcribeButton)
            }
        } else if !isTranscribingHere {
            Section(retranscribeModelHint ?? "") {
                Button {
                    showingRetranscribeConfirmation = true
                } label: {
                    Label("Re-transcribe", systemImage: "arrow.clockwise")
                }
                .disabled(isBlocked)
                .accessibilityIdentifier(AccessibilityIdentifiers.Detail.retranscribeButton)
            }
        }
    }

    private var wideHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            editableNoteTitle

            HStack(spacing: 10) {
                Text(note.timestamp.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                if let duration = note.knownDuration {
                    Text(verbatim: "·")
                    Text(NoteRowDuration.display(duration))
                        .monospacedDigit()
                }
                if speakerCount > 1 {
                    Text(verbatim: "·")
                    Text("\(speakerCount) speakers")
                }
                if let folderName {
                    Text(folderName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(VoicelyTheme.accent)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Capsule().fill(VoicelyTheme.accentSoft))
                }
            }
            .font(.system(size: 14))
            .foregroundStyle(VoicelyTheme.textSecondary)
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(AccessibilityIdentifiers.Detail.metadata)
        }
        .padding(.top, 4)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(VoicelyTheme.border)
                .frame(height: 1)
        }
    }

    private var showsEndOfRecordingMarker: Bool {
        hasVisibleTranscript && !isTranscribingHere && note.knownDuration != nil
    }

    private var wideColumnContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            wideHeader
                .onGeometryChange(for: Bool.self) { proxy in
                    proxy.frame(in: .named(Self.widePageSpace)).minY < -40
                } action: { scrolledAway in
                    wideTitleScrolledAway = scrolledAway
                }

            VStack(alignment: .leading, spacing: 12) {
                trimUndoRow
                if !audioPlayer.isPreparingAudio, let message = audioPlayer.playbackStatusMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(VoicelyTheme.textSecondary)
                }
                speakerLabelingError
                if shouldShowComputeTelemetry {
                    TranscriptionTelemetryCard(
                        noteID: note.id,
                        telemetryState: transcriptionService.telemetryState,
                        fallbackSnapshot: fallbackTelemetrySnapshot
                    )
                }
                transcriptionBody
            }
            .padding(.top, 18)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityIdentifiers.Detail.transcriptionBody)

            if showsEndOfRecordingMarker, let duration = note.knownDuration {
                Text("End of recording · \(NoteRowDuration.display(duration))")
                    .font(.system(size: 12))
                    .foregroundStyle(VoicelyTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 28)
            }
        }
        .onChange(of: SearchTarget(noteID: note.id, query: searchQuery), initial: true) { _, _ in
            findSearchMatches(jumpToFirst: true)
        }
        .onChange(of: note.transcription) { _, _ in
            findSearchMatches(jumpToFirst: false)
        }
    }

    private var widePlayerBar: some View {
        Group {
            if isPreparingAudio || audioPlayer.isPreparingAudio {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(audioPlayer.playbackStatusMessage ?? String(localized: "Preparing audio…"))
                        .font(.footnote)
                        .foregroundStyle(VoicelyTheme.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 6) {
                    Button(action: { audioPlayer.togglePlayPause() }) {
                        Image(systemName: audioPlayer.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(VoicelyTheme.onColor)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(VoicelyTheme.accent))
                    }
                    .buttonStyle(.plain)
                    // Playing would take the shared audio session from the microphone.
                    .disabled(audioService.isRecording && !audioPlayer.isPlaying)
                    .accessibilityLabel(audioPlayer.isPlaying ? "Pause" : "Play")
                    .accessibilityIdentifier(AccessibilityIdentifiers.Detail.playButton)

                    widePlayerIconButton(systemImage: "gobackward.15", label: "Back 15 Seconds") {
                        audioPlayer.seekBackward(seconds: 15)
                    }
                    widePlayerIconButton(systemImage: "goforward.15", label: "Forward 15 Seconds") {
                        audioPlayer.seekForward(seconds: 15)
                    }

                    Text(NoteRowDuration.display(audioPlayer.currentTime))
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(VoicelyTheme.textPrimary)
                        .lineLimit(1)
                        .frame(minWidth: 38, alignment: .trailing)
                        .fixedSize()

                    GeometryReader { geo in
                        WaveformBars(
                            seed: waveformSeed,
                            progress: waveformProgress,
                            levels: audioPlayer.waveformLevels,
                            barCount: max(8, Int((geo.size.width + 2) / 5)),
                            activeTint: VoicelyTheme.accent,
                            inactiveTint: VoicelyTheme.track,
                            height: 28,
                            barSpacing: 2,
                            solidColors: true,
                            onSeek: { ratio in
                                audioPlayer.seek(to: ratio * max(audioPlayer.duration, 0))
                            },
                            onScrubbingChanged: { isScrubbingWaveform = $0 }
                        )
                    }
                    .frame(height: 28)
                    .padding(.horizontal, 6)

                    Text(AudioDurationMetadata.known(audioPlayer.duration).map(NoteRowDuration.display) ?? "—")
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(VoicelyTheme.textSecondary)
                        .lineLimit(1)
                        .frame(minWidth: 38, alignment: .leading)
                        .fixedSize()

                    Button(action: cyclePlaybackRate) {
                        Text(String(format: "%.2g×", audioPlayer.playbackRate))
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(VoicelyTheme.textPrimary)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(Capsule().fill(VoicelyTheme.background))
                            .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 4)
                    .accessibilityLabel("Playback Speed")
                    .accessibilityIdentifier(AccessibilityIdentifiers.Detail.playbackRateButton)

                    if canTrim || isChoosingTrim {
                        Button(action: { isChoosingTrim ? endChoosingTrim() : beginChoosingTrim() }) {
                            Image(systemName: "scissors")
                                .font(.system(size: 17, weight: .regular))
                                .foregroundStyle(isChoosingTrim ? VoicelyTheme.onColor : VoicelyTheme.textPrimary)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(isChoosingTrim ? VoicelyTheme.accent : Color.clear))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isTrimming)
                        .help("Trim Recording")
                        .accessibilityLabel("Trim Recording")
                        .accessibilityIdentifier("TrimRecordingButton")
                    }
                }
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(height: 60)
        .frame(maxWidth: Self.wideColumnWidth)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(VoicelyTheme.floatingSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(VoicelyTheme.floatingBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.10), radius: 14, x: 0, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.audioPlayerCard)
    }

    private func widePlayerIconButton(
        systemImage: String,
        label: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(VoicelyTheme.textPrimary)
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var showsCompactTranscriptActions: Bool {
        usesCompactDetailLayout && !isRecordingInProgress && !note.transcription.isEmpty
    }

    @ViewBuilder
    private var compactTranscriptActions: some View {
        Button(action: copyTranscription) {
            Label("Copy Transcript", systemImage: copyConfirmVisible ? "checkmark" : "doc.on.doc")
                .frame(minWidth: hasNavigationBar ? nil : 44, minHeight: hasNavigationBar ? nil : 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.copyTranscriptionButton)
        Button(action: shareTranscription) {
            Label("Share Transcript", systemImage: "square.and.arrow.up")
                .frame(minWidth: hasNavigationBar ? nil : 44, minHeight: hasNavigationBar ? nil : 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.shareTranscriptionButton)
        PlaybackSteadyMenu(isPlaying: audioPlayer.isPlaying, state: menuState) {
            Menu {
                editTextButton
            } label: {
                Label("More", systemImage: "ellipsis")
                    .frame(minWidth: hasNavigationBar ? nil : 44, minHeight: hasNavigationBar ? nil : 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier(AccessibilityIdentifiers.Detail.moreMenu)
        }
        .equatable()
    }

    private var detailPage: some View {
        detailBodyContent
        .accessibilityHidden(isEditing)
        .overlay {
            if isEditing { editingPage }
        }
        .background(VoicelyTheme.groupedBackground)
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.screen)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(hidesNavigationBar ? .hidden : .automatic, for: .navigationBar)
        .toolbar {
            if isEditing {
                ToolbarItem(placement: .topBarTrailing) { doneEditingButton }
            } else if showsCompactTranscriptActions {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    compactTranscriptActions
                }
            }
        }
        .alert("The transcript changed while you were editing.", isPresented: $showingEditConflict) {
            Button("Keep My Edit") { transcriptEdit?.keepOverNewerText() }
            Button("Use the New Text", role: .destructive) { transcriptEdit = nil }
        } message: {
            Text("It was updated on another device or by a new transcription. Keeping your edit replaces that text.")
        }
        .onChange(of: note.transcription) { _, _ in
            if let edit = transcriptEdit, edit.note.id == note.id, edit.isOutdated { showingEditConflict = true }
        }
        .onChange(of: scenePhase) { _, phase in
            // The app can be ended in the background without another chance to save.
            if phase != .active { transcriptEdit?.save() }
        }
        .sheet(isPresented: $showingShareSheet) {
            ShareSheet(activityItems: [transcriptForSharing])
        }
        .alert("Model Not Loaded", isPresented: $showLoadModelPrompt) {
            Button("Open Settings") { showingSettings = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Please load a model in Settings first to transcribe this recording.")
        }
        .alert("Could not start transcription", isPresented: Binding(
            get: { transcriptionRequestError != nil },
            set: { if !$0 { transcriptionRequestError = nil } }
        )) {
            Button("OK", role: .cancel) { transcriptionRequestError = nil }
        } message: {
            Text(transcriptionRequestError ?? "")
        }
        .alert("Could Not Trim", isPresented: Binding(
            get: { trimError != nil },
            set: { if !$0 { trimError = nil } }
        )) {
            Button("OK", role: .cancel) { trimError = nil }
        } message: {
            Text(trimError ?? "")
        }
        .confirmationDialog(
            "Undo Trim?",
            isPresented: Binding(
                get: { undoTrimDeletedTitles != nil },
                set: { if !$0 { undoTrimDeletedTitles = nil } }
            ),
            titleVisibility: .visible,
            presenting: undoTrimDeletedTitles
        ) { _ in
            Button("Undo Trim", role: .destructive) {
                undoTrimDeletedTitles = nil
                undoTrim()
            }
            Button("Cancel", role: .cancel) { undoTrimDeletedTitles = nil }
        } message: { titles in
            Text(Self.undoTrimDeletionMessage(titles: titles))
        }
        .task(id: trimSuggestionInput) { await findTrimSuggestions() }
        .onDisappear {
            if isChoosingTrim { endChoosingTrim() }
            endEditing()
        }
        .onChange(of: speakerPresentationInput, initial: true) { old, new in
            if old != new, isChoosingTrim, !isTrimming { endChoosingTrim() }
            if old.noteID != new.noteID {
                speakerNameEditRequest = nil
                speakerRenameError = nil
                speakerLabelsRemovalFailed = false
            }
            refreshSpeakerPresentation(input: new)
        }
        .onChange(of: canTrim) { _, can in
            if !can, isChoosingTrim, !isTrimming { endChoosingTrim() }
        }
        .onChange(of: note.audioFilePath) { _, _ in
            if !isTrimming { endChoosingTrim() }
            refreshTrimUndo()
        }
        .confirmationDialog(
            "Re-transcribe this note?",
            isPresented: $showingRetranscribeConfirmation,
            titleVisibility: .visible
        ) {
            let language = retranscribeLanguage
            Button(Self.retranscribeButtonTitle(languageKey: language.key)) {
                requestTranscription(force: true, takeOver: isRemoteTranscribing, language: language)
            }
            // English & European that was the wrong choice only makes it worse on a rerun;
            // Auto Detect also hands English passages to Parakeet, so it is the way out.
            if language.key == "english" {
                Button(Self.retranscribeButtonTitle(languageKey: "auto")) {
                    requestTranscription(force: true, takeOver: isRemoteTranscribing, language: .init(key: "auto", source: .userChoice))
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(retranscribeConfirmationMessage)
        }
        .onAppear {
            refreshRetainedAttempts()
            refreshTrimUndo()
            loadAudioFile()
            #if DEBUG
            if AppRuntime.isDemoMode,
               let seconds = ProcessInfo.processInfo.environment["VOICELY_DEMO_SEEK"].flatMap(TimeInterval.init) {
                // Screenshots of tap-to-play: the sentence at this time is highlighted.
                audioPlayer.seek(to: seconds)
            }
            if AppRuntime.isDemoMode, ProcessInfo.processInfo.environment["VOICELY_DEMO_TRIM"] == "1" {
                // Screenshots of trimming: the cut lines open, and once the suggested
                // end cut is found, the text it would remove is dimmed as on hover.
                beginChoosingTrim()
                Task { @MainActor in
                    for _ in 0..<60 {
                        if let line = cutLines.last {
                            trimHover = (line.cut, .end)
                            trimJump += 1
                            return
                        }
                        try? await Task.sleep(nanoseconds: 250_000_000)
                    }
                }
            }
            if AppRuntime.isDemoMode, ProcessInfo.processInfo.environment["VOICELY_DEMO_EDIT"] == "1" {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    beginEditing()
                }
            }
            if AppRuntime.isDemoMode, ProcessInfo.processInfo.environment["VOICELY_DEMO_COPIED"] == "1" {
                // Screenshots of copying: the copy button shows its checkmark.
                copyConfirmVisible = true
            }
            if AppRuntime.isRunningTests,
               let text = ProcessInfo.processInfo.environment["VOICELY_UI_TEST_RETAINED_ATTEMPT"] {
                let store = transcriptionService.segmentProgressStore
                store.save(.init(lastFrame: 464_000, totalFrames: 960_000,
                    accumulatedText: text, failedRanges: [], updatedAt: Date()), for: note.id)
                try? store.resetProgressPreservingAttempt(for: note.id)
                // The attempt is offered from a failed re-transcription's notice.
                note.completeTranscription()
                note.transcriptionOutcome = .failed
                note.markTranscriptionFailure("re-transcription did not complete successfully; kept previous transcript")
                refreshRetainedAttempts()
            }
            if AppRuntime.isRunningTests,
               ProcessInfo.processInfo.environment["VOICELY_UI_TEST_IMPORT_RETRY"] == "1" {
                let source = FileManager.default.temporaryDirectory.appendingPathComponent("retry-\(UUID().uuidString).wav")
                defer { try? FileManager.default.removeItem(at: source) }
                try? Data([0]).write(to: source)
                _ = try? transcriptionService.segmentProgressStore.importWorkingCopy(from: source, for: note.id)
                note.completeTranscription()
                note.transcriptionOutcome = .failed
            }
            if AppRuntime.isRunningTests,
               let preview = ProcessInfo.processInfo.environment["VOICELY_UI_TEST_TRANSCRIPT_PREVIEW"] {
                transcriptionService.beginExternalTranscription(noteID: note.id)
                transcriptionService.reportExternalPreview(preview, for: note.id)
                transcriptionService.reportExternalProgress(0.6, for: note.id)
                var sample = fallbackTelemetrySnapshot
                sample.isActive = true
                sample.metrics = TranscriptionTelemetryMetrics(
                    elapsedSeconds: 45, audioDurationSeconds: 900, processedAudioSeconds: 540)
                transcriptionService.telemetryState.update(sample, noteID: note.id)
                // Another note's update must not replace this detail's telemetry.
                transcriptionService.telemetryState.update(.inactive(modelName: "Unrelated model"), noteID: UUID())
            }
            #endif
        }
        .task(id: transcriptLanguageReadID) {
            transcriptSuitsParakeet = nil
            guard !transcriptLanguageReadID.isEmpty else { return }
            transcriptSuitsParakeet = await transcriptionService.readTranscriptLanguage(of: note)
        }
        .onChange(of: isLocallyTranscribing) { _, active in
            if !active { refreshRetainedAttempts() }
        }
        .onChange(of: note.transcriptionOutcomeRaw) { _, _ in
            refreshRetainedAttempts()
        }
        .onChange(of: audioPlaybackSelection) { _, _ in
            loadAudioFile()
        }
        .onChange(of: audioService.isRecording) { _, recording in
            // Another note's playback stops when the microphone takes the session.
            if recording { audioPlayer.pause() }
        }
        .onChange(of: note.id) { _, _ in
            showsCurrentTranscriptDuringRetranscription = false
            endEditing()
            endChoosingTrim()
            refreshTrimUndo()
            refreshRetainedAttempts()
            playerCardReachedTop = false
        }
    }

    private var editableNoteTitle: some View {
        EditableNoteTitle(note: note, compact: usesCompactDetailLayout, searchQuery: searchQuery,
                          canRename: !isChoosingTrim && !isTranscribingHere && !isTrimming,
                          isRecording: isRecordingInProgress)
            .id(note.id)
    }

    private var headerBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                editableNoteTitle
                if !hasNavigationBar, showsCompactTranscriptActions {
                    Spacer(minLength: 8)
                    compactTranscriptActions
                        .labelStyle(.iconOnly)
                        .font(.system(size: 18))
                        .tint(VoicelyTheme.accent)
                }
            }
            HStack(spacing: 8) {
                Text(note.timestamp, format: Date.FormatStyle(date: .abbreviated, time: .shortened))
                    .font(.subheadline)
                    .foregroundStyle(VoicelyTheme.textSecondary)
                Spacer(minLength: 0)
                if let duration = note.knownDuration {
                    RecordingDurationTag(duration: duration, fontSize: 14)
                }
            }
        }
    }

    @ViewBuilder
    private var metadataRow: some View {
        WrappingFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
            if isLocallyTranscribing {
                PillBadge(text: String(localized: "Processing"), systemImage: "waveform", variant: .accent)
            } else if isRecordingPaused {
                PillBadge(text: String(localized: "Paused"), systemImage: "pause.circle", variant: .warning)
            } else if isLiveUpdatingTranscript {
                PillBadge(text: String(localized: "Recording"), systemImage: "waveform", variant: .accent)
            } else if isRecordingInProgress {
                PillBadge(text: String(localized: "Recording"), systemImage: "record.circle", variant: .danger)
            } else if isFinalizingTranscription {
                PillBadge(text: String(localized: "Finalizing"), systemImage: "waveform", variant: .accent)
            } else if isAwaitingTranscription {
                PillBadge(text: waitReason?.badgeText ?? String(localized: "Queued"), systemImage: waitReason?.badgeSystemImage ?? "clock.arrow.circlepath", variant: .warning)
            } else if isRemoteTranscribing {
                PillBadge(text: String(localized: "Another device"), systemImage: "laptopcomputer.and.iphone", variant: .info)
            } else if shouldShowPendingState {
                PillBadge(text: waitReason?.badgeText ?? String(localized: "Pending"), systemImage: waitReason?.badgeSystemImage ?? "clock.arrow.circlepath", variant: .warning)
            } else if !note.transcription.isEmpty {
                PillBadge(
                    text: note.transcriptionModelDisplayName ?? String(localized: "Model Unknown"),
                    systemImage: note.transcriptionModelDisplayName == nil ? "questionmark.circle" : "cpu",
                    variant: note.transcriptionModelDisplayName == nil ? .neutral : .info
                )
                // The model badge already says Parakeet when it wrote everything.
                if note.usedParakeetForEnglish, !note.transcribedByParakeetAlone {
                    PillBadge(text: "Parakeet", systemImage: "character.bubble", variant: .info)
                }
                if let computeLabel = note.transcriptionComputeBadgeLabel {
                    PillBadge(text: computeLabel, variant: .info)
                }
                if let speedLabel = note.averageTranscriptionSpeedLabel {
                    PillBadge(text: speedLabel, variant: .info)
                }
            }
        }
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.metadata)
    }

    private struct SearchTarget: Equatable {
        let noteID: UUID
        let query: String
    }

    private var titleMatchesSearch: Bool {
        !searchQuery.isEmpty && NoteSearch.contains(note.title, searchQuery)
    }

    /// A new note or query starts at the first match; a transcript that grows
    /// while recording keeps the reader where they are.
    private func findSearchMatches(jumpToFirst: Bool) {
        searchMatches = NoteSearch.ranges(of: searchQuery, in: note.displayTranscription)
        if jumpToFirst || currentSearchMatch >= searchMatches.count {
            currentSearchMatch = 0
        }
        if jumpToFirst, !searchMatches.isEmpty {
            searchJump += 1
        }
    }

    private func stepSearchMatch(by step: Int) {
        guard !searchMatches.isEmpty else { return }
        currentSearchMatch = (currentSearchMatch + step + searchMatches.count) % searchMatches.count
        searchJump += 1
    }

    private var audioPlayerCard: some View {
        SurfaceCard(padding: Self.playerCardPadding) {
            VStack(alignment: .leading, spacing: 12) {
                playerContent
                trimUndoRow
            }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.frame(in: .named(Self.detailPageSpace)).maxY <= Self.pinnedPlayerHeight
        } action: { reachedTop in
            playerCardReachedTop = reachedTop
        }
        .opacity(playerCardReachedTop ? 0 : 1)
        .allowsHitTesting(!playerCardReachedTop)
        .accessibilityHidden(playerCardReachedTop)
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.audioPlayerCard)
    }

    /// A visible sidebar already provides navigation. Keep the system bar
    /// when the split view collapses and the live page needs a back button.
    private var hidesNavigationBar: Bool {
        usesInlineRecordingHeader
            || showsWideFinishedLayout
            || (!sidebarIsHidden && (ProcessInfo.processInfo.isMacCatalystApp
                || (isRecordingInProgress && horizontalSizeClass == .regular)))
    }

    /// iPad and Mac: a fixed top bar with copy and share, the transcript in a
    /// 680 pt column, and a one-line player along the bottom.
    private var showsWideFinishedLayout: Bool {
        !usesCompactDetailLayout && !isRecordingInProgress
    }

    private var pinnedPlayerCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(formatTime(audioPlayer.currentTime))
                RecordingScrubber(progress: waveformProgress, isScrubbing: $isScrubbingWaveform) { ratio in
                    audioPlayer.seek(to: ratio * max(0, audioPlayer.duration))
                }
                Text(AudioDurationMetadata.known(audioPlayer.duration).map(formatTime) ?? "—")
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(VoicelyTheme.textSecondary)
            .lineLimit(1)
            .frame(height: 26)
            playbackControls(pinned: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(VoicelyTheme.surface, in: RoundedRectangle(cornerRadius: 19))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(VoicelyTheme.background)
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.pinnedPlayerCard)
    }

    private func playbackControls(pinned: Bool) -> some View {
        HStack(spacing: 0) {
            playbackRateButton.frame(width: 44)
            Spacer(minLength: 0)
            transportButton(systemImage: "gobackward.15") {
                audioPlayer.seekBackward(seconds: 15)
            }
            Spacer(minLength: 0).frame(maxWidth: 18)
            playButton(pinned: pinned)
            Spacer(minLength: 0).frame(maxWidth: 18)
            transportButton(systemImage: "goforward.15") {
                audioPlayer.seekForward(seconds: 15)
            }
            Spacer(minLength: 0)
            if canTrim || isChoosingTrim {
                trimButton.frame(width: 44)
            } else {
                Color.clear.frame(width: 44)
            }
        }
        .frame(height: pinned ? 44 : 48)
    }

    private var playerContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 6) {
                WaveformBars(
                    seed: waveformSeed,
                    progress: waveformProgress,
                    levels: audioPlayer.waveformLevels,
                    activeTint: VoicelyTheme.accent,
                    inactiveTint: .secondary,
                    height: usesCompactDetailLayout ? 54 : 56,
                    onSeek: { ratio in
                        let target = ratio * max(audioPlayer.duration, 0)
                        audioPlayer.seek(to: target)
                    },
                    onScrubbingChanged: { isScrubbingWaveform = $0 }
                )

                // Elapsed and total time sit under the waveform's two ends,
                // so the control row below has room on both sides.
                HStack {
                    Text(formatTime(audioPlayer.currentTime))
                    Spacer(minLength: 8)
                    Text(AudioDurationMetadata.known(audioPlayer.duration).map(formatTime) ?? "—")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(VoicelyTheme.textSecondary)
                .lineLimit(1)
            }

            playbackControls(pinned: false)

            if audioPlayer.isPreparingAudio {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(audioPlayer.playbackStatusMessage ?? "Preparing audio…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if let msg = audioPlayer.playbackStatusMessage {
                Text(msg)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var waveformSeed: Int {
        WaveformSeedGenerator.stableSeed(for: note.id)
    }

    private var waveformProgress: Double {
        guard audioPlayer.duration > 0 else { return 0 }
        return min(max(audioPlayer.currentTime / audioPlayer.duration, 0), 1)
    }

    private func playButton(pinned: Bool) -> some View {
        Button(action: { audioPlayer.togglePlayPause() }) {
            Image(systemName: audioPlayer.isPlaying ? "pause.fill" : "play.fill")
                .font(.headline.weight(.bold))
                .foregroundStyle(VoicelyTheme.onColor)
                .frame(width: pinned ? 39 : 48, height: pinned ? 39 : 48)
                .background(Circle().fill(VoicelyTheme.accent))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Playing would take the shared audio session from the microphone.
        .disabled(audioService.isRecording && !audioPlayer.isPlaying)
        .accessibilityLabel(audioPlayer.isPlaying ? "Pause" : "Play")
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.playButton)
    }

    private var playbackRateButton: some View {
        Button(action: cyclePlaybackRate) {
            Text(String(format: "%.2g×", audioPlayer.playbackRate))
                .font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(minWidth: 34)
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(VoicelyTheme.surfaceRaised)
                )
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Playback Speed")
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.playbackRateButton)
    }

    private func transportButton(systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.weight(.regular))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func cyclePlaybackRate() {
        let current = audioPlayer.playbackRate
        let next: Float
        if current < 1.0 - 0.01 { next = 1.0 }
        else if current < 1.5 - 0.01 { next = 1.5 }
        else if current < 2.0 - 0.01 { next = 2.0 }
        else { next = 1.0 }
        audioPlayer.setPlaybackRate(next)
    }

    private var transcriptionCard: some View {
        SurfaceCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    Text("Transcription")
                        .font(.headline)
                    Spacer(minLength: 8)
                    transcriptionToolbar
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, retranscribeModelHint == nil ? 12 : 6)

                if let hint = retranscribeModelHint {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: shouldShowComputeTelemetry ? 12 : 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        speakerLabelingControls
                    }
                    if shouldShowComputeTelemetry {
                        TranscriptionTelemetryCard(
                            noteID: note.id,
                            telemetryState: transcriptionService.telemetryState,
                            fallbackSnapshot: fallbackTelemetrySnapshot
                        )
                    }
                    transcriptionBody
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(AccessibilityIdentifiers.Detail.transcriptionBody)
            }
        }
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.transcriptionCard)
    }

    private func refreshRetainedAttempts() {
        retainedAttempts = transcriptionService.segmentProgressStore.listRetainedAttempts(for: note.id)
    }

    /// The latest unfinished re-transcription, offered from the failure
    /// notice. Its text stays apart from the transcript.
    @ViewBuilder
    private var latestRetainedAttemptView: some View {
        if let attempt = retainedAttempts.first {
            let share = attempt.progress.totalFrames > 0
                ? Int(Double(attempt.progress.lastFrame) / Double(attempt.progress.totalFrames) * 100) : 0
            DisclosureGroup("View the unfinished result (\(share)% of the recording)") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(attempt.text)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("RetainedAttemptText")
                    Button("Copy unfinished result") {
                        UIPasteboard.general.string = attempt.text
                    }
                    .accessibilityIdentifier("CopyRetainedAttempt")
                }
                .padding(.top, 8)
            }
            .font(.footnote)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private var transcriptionToolbar: some View {
        HStack(spacing: 6) {
            if shouldShowTakeOverAction {
                retranscribeActionButton(title: "Take over", systemImage: "arrow.triangle.branch") {
                    takeOverTranscription()
                }
            } else if note.transcription.isEmpty {
                if !shouldShowPrimaryTranscribeActionInBody && !isTranscribingHere {
                    retranscribeActionButton(title: "Transcribe", systemImage: "wand.and.stars") {
                        requestTranscription()
                    }
                }
            } else if !isTranscribingHere {
                // Requests are refused while this note is recording or transcribing.
                retranscribeActionButton(title: "Re-transcribe", systemImage: "arrow.clockwise") {
                    showingRetranscribeConfirmation = true
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func retranscribeActionButton(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                // `title` stays English: it also picks the accessibility identifier.
                Text(LocalizedStringKey(title))
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .accessibilityIdentifier(transcriptionActionIdentifier(for: title))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(transcriptionActionIdentifier(for: title))
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(VoicelyTheme.surfaceRaised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(VoicelyTheme.hairline, lineWidth: 1)
            )
        }
        .accessibilityIdentifier(transcriptionActionIdentifier(for: title))
        .accessibilityLabel(title)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
        .buttonStyle(.plain)
        .disabled(!hasTranscribableAudio || isTranscribingHere || isTrimming
                  || (isRemoteTranscribing && !shouldShowTakeOverAction))
    }

    private func transcriptionActionIdentifier(for title: String) -> String {
        switch title {
        case "Take over":
            return AccessibilityIdentifiers.Detail.takeOverTranscriptionButton
        case "Re-transcribe":
            return AccessibilityIdentifiers.Detail.retranscribeButton
        default:
            return AccessibilityIdentifiers.Detail.transcribeButton
        }
    }

    private var transcriptTypography: TranscriptTypography {
        usesCompactDetailLayout ? .standard : .reading
    }

    @ViewBuilder
    private var transcriptionBody: some View {
        // Canonical text stays independent of the retry status and partial preview.
        transcriptionStatusBody
        if isRetranscribing {
            retranscriptionBody
        } else {
            if hasVisibleTranscript { savedTranscriptBody }
            if isLocallyTranscribing, note.transcriptionState != .cancelled {
                transcriptionPreviewBody
            }
        }
    }

    /// A finished transcript is being transcribed again. It is only replaced
    /// when the new run completes, so until then the new text is a preview.
    private var isRetranscribing: Bool {
        isLocallyTranscribing && note.transcriptionState != .cancelled && hasVisibleTranscript
            && !isRecordingInProgress && !isLiveUpdatingTranscript
    }

    @ViewBuilder
    private var retranscriptionBody: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(.secondary)
            Text(showsCurrentTranscriptDuringRetranscription
                 ? "Current transcript. It is replaced only if the new transcription finishes."
                 : "New transcript, still in progress. The current one is kept until this finishes.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button(showsCurrentTranscriptDuringRetranscription ? "Show New" : "Show Current") {
                showsCurrentTranscriptDuringRetranscription.toggle()
            }
            .font(.footnote.weight(.medium))
            .buttonStyle(.borderless)
            .accessibilityIdentifier("RetranscriptionToggle")
        }
        .padding(.bottom, 4)
        if showsCurrentTranscriptDuringRetranscription {
            SavedTranscriptText(text: note.displayTranscription)
                .equatable()
        } else if let preview = transcriptionService.transcriptionPreview(for: note.id), !preview.isEmpty {
            Text(ChineseScriptSetting.shared.display(preview))
                .font(.body)
                .lineSpacing(TranscriptTypography.standard.lineSpacing)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("TranscriptionPreview")
        } else {
            Text("The new transcript appears here as the audio is transcribed.")
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Re-transcription failures keep the previous transcript intact; their
    /// diagnostics end with this phrase.
    private var failureKeptPreviousTranscript: Bool {
        note.transcriptionLastErrorMessage?.hasSuffix("kept previous transcript") == true
    }

    @ViewBuilder
    private var transcriptionStatusBody: some View {
        if let message = transcriptionService.backgroundStatusByNoteID[note.id] {
            Text(message).font(.footnote).foregroundStyle(.secondary)
            if transcriptionService.isPausedForBackground(noteID: note.id) {
                Button("Resume Transcription") { requestTranscription() }
                    .buttonStyle(.bordered)
                    .disabled(isLocallyTranscribing)
            }
        }
        if note.transcriptionState == .cancelled {
            Label(isLocallyTranscribing ? "Cancelling transcription…" : "Transcription cancelled",
                  systemImage: "xmark.circle")
                .font(.subheadline.weight(.medium))
            Text("Automatic transcription is stopped. Saved text and recovery progress are kept.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let error = note.transcriptionLastErrorMessage {
                Text(error).font(.footnote).foregroundStyle(.orange)
                Button("Save Cancellation Again", action: cancelCurrentTranscription)
            }
            Button("Resume Transcription") { requestTranscription() }
                .buttonStyle(.bordered)
                .disabled(isLocallyTranscribing)
                .accessibilityIdentifier(AccessibilityIdentifiers.Detail.transcribeNowButton)
        } else if isLocallyTranscribing {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    ProgressView()
                    Text("Transcribing audio…")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(localTranscriptionProgress * 100))%")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: localTranscriptionProgress)
                    .tint(.accentColor)
                Button(role: .cancel, action: cancelCurrentTranscription) {
                    Label("Cancel Transcription", systemImage: "xmark.circle")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier(AccessibilityIdentifiers.Detail.cancelTranscriptionButton)

            }
        } else if isRecordingPaused && !hasVisibleTranscript {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "pause.circle.fill")
                        .foregroundStyle(.orange)
                    Text("Recording paused")
                        .font(.subheadline.weight(.medium))
                }
                Text("Resume or stop the recording from the controls at the bottom of the screen.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if isRecordingInProgress && !hasVisibleTranscript {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Recording…")
                        .font(.subheadline.weight(.medium))
                }
                Text("Transcribing what was just said… Keep speaking; text will appear here as segments finish.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if isFinalizingTranscription {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Finalizing transcription…")
                        .font(.subheadline.weight(.medium))
                }
                Text("Recording stopped. Transcribing the remaining audio before saving the transcript.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if isAwaitingTranscription {
            queuedTranscriptionSection(fallback: Text("This note is waiting in the transcription queue and will show progress once this device starts transcribing it."))
        } else if isRemoteTranscribing {
            VStack(alignment: .leading, spacing: 10) {
                if transcriptionService.remoteTranscriptionHasStalled(note) {
                    PillBadge(text: String(localized: "Transcription stopped on another device"), systemImage: "exclamationmark.triangle", variant: .warning)
                    Text("The other device has not made progress for a while. Tap Take over to transcribe this recording here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    PillBadge(text: String(localized: "Transcribing on another device"), systemImage: "laptopcomputer.and.iphone", variant: .info)
                    Text("This recording is currently being transcribed elsewhere. The transcript will appear here after sync finishes.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } else if shouldShowPendingState {
            queuedTranscriptionSection(fallback: Text("This recording is waiting for transcription to start."))
        } else if !hasVisibleTranscript, note.transcriptionOutcome == .noSpeech {
            VStack(alignment: .leading, spacing: 10) {
                PillBadge(text: String(localized: "No speech"), systemImage: "waveform.slash", variant: .neutral)
                Text("This recording is silence or background noise — nothing to transcribe.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(action: { requestTranscription() }) {
                    Label("Transcribe again", systemImage: "wand.and.stars")
                }
                .buttonStyle(.bordered)
                .tint(VoicelyTheme.accent)
                .accessibilityIdentifier(AccessibilityIdentifiers.Detail.transcribeNowButton)
            }
        } else if !hasVisibleTranscript, note.transcriptionOutcome == .failed {
            VStack(alignment: .leading, spacing: 10) {
                PillBadge(text: String(localized: "Couldn't transcribe"), systemImage: "arrow.clockwise", variant: .warning)
                Text(note.transcriptionLastErrorMessage ?? String(localized: "Something went wrong this time. Tap to try again."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(action: { requestTranscription() }) {
                    Label("Try again", systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderedProminent)
                .tint(VoicelyTheme.accent)
                .foregroundStyle(VoicelyTheme.onColor)
                .accessibilityIdentifier(AccessibilityIdentifiers.Detail.transcribeNowButton)
            }
        } else if !hasVisibleTranscript {
            VStack(alignment: .leading, spacing: 8) {
                PillBadge(text: String(localized: "No transcript yet"), systemImage: "text.badge.xmark", variant: .neutral)
                Text("Recordings without transcription can still be played back, renamed, and shared later.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var transcriptionPreviewBody: some View {
        if let preview = transcriptionService.transcriptionPreview(for: note.id), !preview.isEmpty {
            Text("Partial transcript — transcription in progress")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(ChineseScriptSetting.shared.display(preview))
                .font(.body)
                .lineSpacing(TranscriptTypography.standard.lineSpacing)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("TranscriptionPreview")
        }
    }

    @ViewBuilder
    private var savedTranscriptBody: some View {
        if note.transcriptionOutcome == .failed, failureKeptPreviousTranscript {
            Label("Re-transcription did not finish. The transcript below is unchanged.",
                  systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
                .accessibilityIdentifier("RetainedTranscriptWarning")
            latestRetainedAttemptView
        } else if note.transcriptionOutcome == .failed {
            Label("Transcription did not finish successfully. Retained text may be incomplete.",
                  systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
                .accessibilityIdentifier("RetainedTranscriptWarning")
            if let diagnostic = note.transcriptionLastErrorMessage {
                Text(diagnostic)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        if isLiveUpdatingTranscript {
            HStack(spacing: 8) {
                if isRecordingPaused {
                    Image(systemName: "pause.circle.fill")
                        .foregroundStyle(.orange)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(isRecordingPaused ? "Recording paused" : "Recording — transcribing as you speak")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 8)
        }

        if let speakerPresentation {
            TappableTranscriptView(
                text: note.displayTranscription,
                spans: [],
                speakerPresentation: speakerPresentation,
                currentTime: shouldShowAudioPlayerCard && (audioPlayer.isPlaying || audioPlayer.currentTime > 0)
                    ? audioPlayer.currentTime : nil,
                followsPlayback: !isScrubbingWaveform && !isChoosingTrim,
                searchRanges: searchMatches,
                currentSearchIndex: searchMatches.isEmpty ? nil : currentSearchMatch,
                searchJump: searchJump,
                onBeginSpeakerRename: canEditSpeakerNames && !isChoosingTrim ? startInlineSpeakerRename : nil,
                onSpeakerRenameError: { speakerRenameError = $0.localizedDescription },
                trimmedRange: trimmedDisplayRange,
                cutLines: cutLines,
                onSelectCut: selectMarker,
                pinnedHeight: usesCompactDetailLayout && trimCut == nil ? Self.pinnedPlayerHeight : 0,
                trimJump: trimJump,
                onPickTrimSentence: pickTrimSentence,
                onSeek: { time in
                    guard shouldShowAudioPlayerCard else { return }
                    audioPlayer.seek(to: time)
                    audioPlayer.play()
                },
                typography: transcriptTypography
            )
            .id(note.id)
            .padding(.top, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if shouldShowAudioPlayerCard, let spans = speakerPlaybackSpans {
            TappableTranscriptView(
                text: note.displayTranscription,
                spans: spans,
                currentTime: audioPlayer.isPlaying || audioPlayer.currentTime > 0 ? audioPlayer.currentTime : nil,
                followsPlayback: !isScrubbingWaveform && !isChoosingTrim,
                searchRanges: searchMatches,
                currentSearchIndex: searchMatches.isEmpty ? nil : currentSearchMatch,
                searchJump: searchJump,
                trimmedRange: trimmedDisplayRange,
                cutLines: cutLines,
                onSelectCut: selectMarker,
                pinnedHeight: usesCompactDetailLayout && trimCut == nil ? Self.pinnedPlayerHeight : 0,
                trimJump: trimJump,
                onPickTrimSentence: pickTrimSentence,
                onSeek: { time in
                    audioPlayer.seek(to: time)
                    audioPlayer.play()
                },
                typography: transcriptTypography
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if !searchMatches.isEmpty {
            // Plain text has no way to mark or scroll to a match.
            TappableTranscriptView(
                text: note.displayTranscription,
                spans: [],
                searchRanges: searchMatches,
                currentSearchIndex: currentSearchMatch,
                searchJump: searchJump,
                onSeek: nil, typography: transcriptTypography
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            SavedTranscriptText(text: note.displayTranscription)
                .equatable()
        }
        if isChoosingTrim, trimCut != trimAlignment?.lastWords {
            afterLastWordsButton
                .frame(maxWidth: .infinity)
        }
    }

    private func loadAudioFile() {
        let selection = audioPlaybackSelection
        guard selection != loadedAudioSelection else { return }
        loadedAudioSelection = selection
        // Loading an empty path also clears the previous player and pending asset.
        let selectedNote = note
        audioPlayer.loadAudio(from: selection?.filePath ?? "", expectedDuration: note.knownDuration) { [weak audioPlayer] duration in
            guard let selection, selection.noteID == selectedNote.id,
                  selection.filePath == selectedNote.audioFilePath,
                  !AppRuntime.isDemoMode else { return }
            selectedNote.updateDuration(duration, forAudioPath: selection.filePath)
            do {
                try selectedNote.modelContext?.save()
            } catch {
                audioPlayer?.reportMetadataSaveFailure()
            }
        }
    }

    private func formatTime(_ time: TimeInterval) -> String {
        if time >= 3600 { return NoteRowDuration.display(time.rounded(.down)) }
        let minutes = Int(time) / 60
        let seconds = Int(time) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private func copyTranscription() {
        UIPasteboard.general.string = transcriptForSharing
        copyConfirmVisible = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            copyConfirmVisible = false
        }
    }

    private func shareTranscription() {
        showingShareSheet = true
    }

    private func requestTranscription(force: Bool = false, takeOver: Bool = false, language: RunLanguageStore.Entry? = nil) {
        // A trim writing new audio for this note commits first.
        guard !isTrimming, !isEditing else { return }
        guard hasTranscribableAudio else { return }
        guard transcriptionService.isReadyToTranscribe() else {
            showLoadModelPrompt = true
            return
        }
        Task { @MainActor in
            let didStart = await transcriptionService.requestTranscription(
                for: note,
                force: force,
                takeOver: takeOver,
                language: language
            )
            refreshRetainedAttempts()
            if !didStart, let message = note.transcriptionLastErrorMessage {
                transcriptionRequestError = message
            }
        }
    }

    private func queuedTranscriptionSection(fallback: Text) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PillBadge(
                text: waitReason?.badgeText ?? String(localized: "Queued for transcription"),
                systemImage: waitReason?.badgeSystemImage ?? "clock.arrow.circlepath",
                variant: .warning
            )
            (waitReason?.explanation(activeTitle: activeTranscriptionTitle) ?? fallback)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button(role: .cancel, action: cancelCurrentTranscription) {
                Label("Cancel Transcription", systemImage: "xmark.circle")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier(AccessibilityIdentifiers.Detail.cancelTranscriptionButton)
            // Without the audio on this device a manual start can only fail.
            if waitReason != .waitingForAudio && waitReason != .waitingForNetwork {
                Button(action: { requestTranscription() }) {
                    Label("Transcribe Now", systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderedProminent)
                .tint(VoicelyTheme.accent)
                .foregroundStyle(VoicelyTheme.onColor)
                .accessibilityIdentifier(AccessibilityIdentifiers.Detail.transcribeNowButton)
            }
        }
    }

    private func cancelCurrentTranscription() {
        transcriptionService.cancelTranscription(for: note)
    }
}

// MARK: - Supporting layouts and components

/// Redraws its content when the recording clock reaches a new second, so
/// only the pieces that show the time follow it.
struct RecordingClockReader<Content: View>: View {
    @ObservedObject var clock: RecordingClock
    @ViewBuilder var content: (TimeInterval) -> Content

    var body: some View {
        content(clock.seconds)
    }
}

struct WrappingFlowLayout: Layout {
    struct Item {
        let index: Int
        let frame: CGRect
    }

    struct Cache {
        var items: [Item] = []
        var size: CGSize = .zero
        var maxWidth: CGFloat?
        var subviewCount = 0
    }

    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func makeCache(subviews: Subviews) -> Cache {
        Cache(subviewCount: subviews.count)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        updateCache(for: subviews, maxWidth: proposal.width ?? .greatestFiniteMagnitude, cache: &cache)
        return cache.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        updateCache(for: subviews, maxWidth: bounds.width, cache: &cache)
        for item in cache.items {
            subviews[item.index].place(
                at: CGPoint(x: bounds.minX + item.frame.minX, y: bounds.minY + item.frame.minY),
                proposal: ProposedViewSize(item.frame.size)
            )
        }
    }

    private func updateCache(for subviews: Subviews, maxWidth: CGFloat, cache: inout Cache) {
        if cache.maxWidth == maxWidth, cache.subviewCount == subviews.count {
            return
        }
        let layout = makeLayout(for: subviews, maxWidth: maxWidth)
        cache.items = layout.items
        cache.size = layout.size
        cache.maxWidth = maxWidth
        cache.subviewCount = subviews.count
    }

    private func makeLayout(for subviews: Subviews, maxWidth: CGFloat) -> (items: [Item], size: CGSize) {
        let availableWidth = max(maxWidth, 0)
        var items: [Item] = []
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var currentRowHeight: CGFloat = 0
        var layoutWidth: CGFloat = 0
        var layoutHeight: CGFloat = 0

        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > availableWidth {
                currentX = 0
                currentY += currentRowHeight + verticalSpacing
                currentRowHeight = 0
            }
            let frame = CGRect(origin: CGPoint(x: currentX, y: currentY), size: size)
            items.append(Item(index: index, frame: frame))
            layoutWidth = max(layoutWidth, frame.maxX)
            layoutHeight = max(layoutHeight, frame.maxY)
            currentX += size.width + horizontalSpacing
            currentRowHeight = max(currentRowHeight, size.height)
        }
        return (items, CGSize(width: layoutWidth, height: layoutHeight))
    }
}

struct SyncStatusBannerCard: View {
    let description: String
    let tint: Color
    let showsRetry: Bool
    let retryAction: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.title3)
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 2) {
                Text("Sync Status")
                    .font(.subheadline.weight(.medium))
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if showsRetry {
                Button("Retry", action: retryAction)
                    .buttonStyle(.bordered)
                    .tint(tint)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(tint.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(tint.opacity(0.22), lineWidth: 1)
        )
    }
}

struct EmptyLibraryCard: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.largeTitle)
                .foregroundStyle(Color.accentColor.opacity(0.55))
                .frame(width: 60, height: 60)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(VoicelyTheme.surface)
                )
            Text("No Recordings Yet")
                .font(.headline)
            Text("Tap the microphone to create your first voice note.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

/// Shown when notes exist but none are in the selected folder or match the search.
struct EmptyFilterCard: View {
    let isSearching: Bool

    var body: some View {
        VStack(spacing: 6) {
            Text(isSearching ? "No Matching Recordings" : "Nothing Here Yet")
                .font(.subheadline.weight(.semibold))
            Text(isSearching
                 ? "Try other words, or search All."
                 : "Drag a recording onto this folder, or record while it's selected.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
    }
}

/// With the navigation bar hidden, the Mac's title bar sits over the page
/// with nothing in it, so it needs no band to keep it readable.
private struct TopScrollEdgeEffectHidden: ViewModifier {
    let isHidden: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(isHidden, for: .top)
        } else {
            content
        }
    }
}

/// Moves a custom top bar clear of the close, minimize and resize buttons that
/// iPadOS 26 and later lay over the top leading corner of a windowed app.
/// Playback redraws the page several times a second, and a menu rebuilt that
/// often ignores taps on its items. While audio plays, this one is rebuilt
/// only when what it shows changes.
private struct PlaybackSteadyMenu<Content: View>: View, Equatable {
    let isPlaying: Bool
    let state: [AnyHashable]
    @ViewBuilder let content: () -> Content

    var body: some View { content() }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isPlaying && rhs.isPlaying && lhs.state == rhs.state
    }
}

private struct WindowControlsClearance: ViewModifier {
    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
        #else
        if #available(iOS 26.0, *) {
            content.containerCornerOffset(.leading, sizeToFit: true)
        } else {
            content
        }
        #endif
    }
}

private struct FolderEditRequest: Identifiable {
    let slot: Int
    var id: Int { slot }
}

struct DetailPlaceholderView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform")
                .font(.largeTitle)
                .foregroundStyle(.tertiary)
                .frame(width: 60, height: 60)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(VoicelyTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(VoicelyTheme.hairline, lineWidth: 1)
                )
            VStack(spacing: 4) {
                Text("Select a recording")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("Choose a note or start a new recording.")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier(AccessibilityIdentifiers.Library.detailPlaceholder)
    }
}

struct AudioWaveformView: View {
    let isAnimating: Bool
    // Not @ObservedObject: the level is pulled from the audio-thread lock at
    // the TimelineView cadence, so service publishes don't re-render this view.
    let audioService: AudioRecordingService
    var barColor: Color = VoicelyTheme.waveform
    @State private var waveHeights: [CGFloat] = Array(repeating: 0.2, count: 24)
    @State private var smoothedLevel: Float = 0

    var body: some View {
        Group {
            if isAnimating {
                TimelineView(.animation(minimumInterval: 0.08)) { timeline in
                    barsView
                        .onChange(of: timeline.date) { _, _ in
                            updateWaveHeights()
                        }
                }
            } else {
                barsView
            }
        }
    }

    private static let barWidth: CGFloat = 3
    private static let barSpacing: CGFloat = 3

    /// Draws only the newest bars that fit. With all 22 the bars need 75 pt,
    /// which pushed the recording bar past an iPad mini's 320 pt sidebar and
    /// widened the whole column beyond the screen.
    private var barsView: some View {
        GeometryReader { geometry in
            let fitting = Int((geometry.size.width + Self.barSpacing) / (Self.barWidth + Self.barSpacing))
            let shown = max(0, min(waveHeights.count, fitting))
            HStack(alignment: .center, spacing: Self.barSpacing) {
                ForEach((waveHeights.count - shown)..<waveHeights.count, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(barColor)
                        .frame(width: Self.barWidth)
                        .scaleEffect(y: waveHeights[index], anchor: .center)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    private func updateWaveHeights() {
        let normalised = min(Float(1.0), audioService.peekAudioLevel() * 10)
        var smoothed = smoothedLevel * 0.3 + normalised * 0.7
        if smoothed < 0.04 { smoothed = 0 }
        smoothedLevel = smoothed

        var newHeights = waveHeights
        newHeights.removeFirst()
        let base = CGFloat(max(0, min(1, smoothed)))
        let adjusted = pow(base, 0.6)
        let variation = CGFloat.random(in: 0.85...1.1)
        let level = adjusted * variation
        let minH: CGFloat = 0.2
        let maxH: CGFloat = 1.35
        let newH = minH + (maxH - minH) * level
        newHeights.append(max(minH, min(maxH, newH)))
        waveHeights = newHeights
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]
    let applicationActivities: [UIActivity]? = nil

    func makeUIViewController(context: UIViewControllerRepresentableContext<ShareSheet>) -> UIActivityViewController {
        let controller = UIActivityViewController(
            activityItems: activityItems, applicationActivities: applicationActivities)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = UIView()
            popover.sourceRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        return controller
    }

    func updateUIViewController(
        _ uiViewController: UIActivityViewController,
        context: UIViewControllerRepresentableContext<ShareSheet>
    ) {}
}

#Preview {
    ContentView()
        .modelContainer(for: [VoiceNote.self, NoteFolder.self], inMemory: true)
}

private struct TranscriptionTelemetryCard: View {
    let noteID: UUID
    @ObservedObject var telemetryState: TranscriptionTelemetryState
    let fallbackSnapshot: TranscriptionTelemetrySnapshot

    var body: some View {
        let snapshot = telemetryState.snapshot(for: noteID) ?? fallbackSnapshot
        return VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Average speed").font(.subheadline.weight(.medium))
                    Spacer(minLength: 8)
                    Text(snapshot.metrics.speedLabel).font(.subheadline.weight(.semibold))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Average speed").font(.subheadline.weight(.medium))
                    Text(snapshot.metrics.speedLabel).font(.subheadline.weight(.semibold))
                }
            }
            .monospacedDigit()

            Text("\(snapshot.metrics.processedDurationLabel) processed · \(snapshot.metrics.elapsedDurationLabel) elapsed")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Text("\(snapshot.modelName) · Compute: \(snapshot.computeRoute.compactDescription)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if snapshot.isActive && (snapshot.thermalState == .serious || snapshot.thermalState == .critical) {
                Label("Device is warm; transcription may slow down.", systemImage: "thermometer.high")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: VoicelyTheme.cornerSmall, style: .continuous)
                .fill(VoicelyTheme.accentTint(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: VoicelyTheme.cornerSmall, style: .continuous)
                .stroke(VoicelyTheme.accentTint(0.20), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.computeTelemetryCard)
    }


}

/// Preserve the long text subtree when unrelated progress or playback state changes.
struct SavedTranscriptText: View, Equatable {
    let text: String

    var body: some View {
        Text(text)
            .font(.body)
            .lineSpacing(TranscriptTypography.standard.lineSpacing)
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier(AccessibilityIdentifiers.Detail.transcriptionBody)
    }
}
