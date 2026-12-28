import SlidePilotCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

extension CompanionStore {
    /// The app's companion entries in Application Support (ADR 0012). `nil` if the folder
    /// cannot be created; documents then open without stored data.
    static let app: CompanionStore? = {
        #if DEBUG
        try? CompanionStore.appContainer(writeError: SaveProblemDebug.start())
        #else
        try? CompanionStore.appContainer()
        #endif
    }()

    /// Removes settings-only entries that were not opened for 12 months (SET-03), once iCloud
    /// sync listens, so it hears of each one (SYNC-02).
    static func cleanUpAtLaunch(after sync: SyncService) {
        guard let app else { return }
        Task {
            await sync.ready()
            await app.removeExpiredEntries()
        }
    }
}

/// The companions of the open documents, so the Mac can save them before the app quits and
/// the stored data overview (SET-07) can delete an open document's data. One per app.
@MainActor
@Observable
final class OpenCompanions {
    @ObservationIgnored private var companions: [ObjectIdentifier: DocumentCompanion] = [:]
    /// Tells the windows when notes or drawings cannot be saved (NOTES-16).
    let saveNotice = SaveProblemNotice()

    init() {
        guard let store = CompanionStore.app else { return }
        // Runs as long as the app, like the store and this object.
        Task { [saveNotice] in await saveNotice.follow(store) }
    }

    func add(_ companion: DocumentCompanion) {
        companions[ObjectIdentifier(companion)] = companion
    }

    func remove(_ companion: DocumentCompanion) {
        companions[ObjectIdentifier(companion)] = nil
    }

    var all: [DocumentCompanion] { Array(companions.values) }

    /// Also what the store could not write for documents that closed before.
    func flushAll() async {
        for companion in companions.values {
            await companion.flush()
        }
        await CompanionStore.app?.retryFailedWrites()
    }
}

extension View {
    /// Loads and saves the document's companion entry: per-document settings (SET-02), the
    /// orphaned data hint (NOTES-12), the question before joining synced data (SYNC-04) and the
    /// document-edited indicator (DOC-09).
    func companionFile(_ session: PresentationSession, fileURL: URL?) -> some View {
        modifier(CompanionFileModifier(session: session, fileURL: fileURL))
    }
}

private struct CompanionFileModifier: ViewModifier {
    let session: PresentationSession
    let fileURL: URL?
    @Environment(\.scenePhase) private var scenePhase
    /// The Mac saves these before quitting; iPadOS saves when the app leaves the foreground.
    @Environment(OpenCompanions.self) private var openCompanions: OpenCompanions?
    /// iCloud sync (SYNC-02); missing in snapshots and previews, which then work without it.
    @Environment(SyncService.self) private var sync: SyncService?
    @Environment(AppSettings.self) private var settings: AppSettings?
    #if os(macOS)
    /// A reference, not a value: storing the window must not redraw the document window.
    @State private var windowReference = WindowReference()
    #endif

    private var companion: DocumentCompanion { session.companion }

    func body(content: Content) -> some View {
        content
            // Settings are applied at the end of opening (SET-02). Layout changes are stored
            // only from then on: while the window builds up, the Mac split view reports its
            // separator position, which would save the last-used layout over the stored one.
            .task(id: fileURL) {
                guard let fileURL else { return }
                if sync == nil { MissingService.report(SyncService.self, in: CompanionFileModifier.self) }
                // The engine observes the store before the entry opens, but the document does not
                // wait for the engine's state (`startConnecting` does). While documents connect,
                // the NOTES-12 offer waits for what the engine finds for the PDF (a strong
                // fingerprint match is taken over without asking), also in builds that cannot sync.
                await sync?.readyForDocuments()
                companion.holdsOrphanOfferForSync = sync?.connectsDocuments == true
                connectToSync()
                let settings = await companion.open(pdfAt: fileURL, pageCount: session.cache.info.pageCount)
                guard !Task.isCancelled else { return }
                if let settings {
                    session.applyStoredSettings(settings)
                    // An end time that passed while the document was closed is gone for
                    // good (TIME-10).
                    if settings.timerEndTime != nil, session.timer.endTime == nil {
                        companion.updateSettings { $0.timerEndTime = nil }
                    }
                } else {
                    // Text notes stay in view over embedded ones (NOTES-15).
                    session.applyStoredNotesDisplay(mode: nil, position: nil)
                    // Shown again after its window closed during a talk: nothing saw the talk end.
                    session.talkEnded()
                }
                session.layout.onChange = { [companion] layout in
                    companion.updateSettings { $0.layout = layout }
                }
                // Also when sync turned on while the entry opened: the switch's own change
                // came before there was an entry to connect.
                sync?.startConnecting(session, at: fileURL)
            }
            .background { SyncedChangeRetry(session: session) }
            // Turned on while the document is open: the same step as at open (SYNC-02).
            .onChange(of: sync?.connectsDocuments == true) { _, connects in
                guard connects, let sync, let fileURL, companion.entry != nil else { return }
                sync.startConnecting(session, at: fileURL)
            }
            // The navigator is a per-document setting (SET-02, LAY-06). The compact sheet is
            // not: it would cover the slides when the document opens, and the sidebar keeps
            // its own stored state.
            .onChange(of: session.isNavigatorDisplayed) { _, isDisplayed in
                guard !session.navigatorUsesSheet else { return }
                companion.updateSettings { $0.isNavigatorDisplayed = isDisplayed }
            }
            // So are the pointer's display state and appearance (PTR-07).
            .onChange(of: session.pointer.isShown) { _, isShown in
                companion.updateSettings { $0.isPointerDisplayed = isShown }
            }
            .onChange(of: session.pointer.appearance) { _, appearance in
                companion.updateSettings { $0.pointerAppearance = appearance }
            }
            // Stored only once changed, so the PDF's keywords keep applying until then (NOTES-03).
            .onChange(of: session.notesDisplay) { _, display in
                companion.updateSettings {
                    $0.notesMode = display.mode
                    $0.notesPosition = display.position
                }
            }
            // The timer's mode, set time and end time (TIME-03, TIME-04, TIME-10): every way
            // of setting or turning off the timer, the remote's commands included, changes
            // these values. Elapsed time and running state are not stored.
            .onChange(of: session.timer.mode) { storeTimer() }
            .onChange(of: session.timer.timerDuration) { storeTimer() }
            .onChange(of: session.timer.endTime) { storeTimer() }
            // Set Timer to the time already shown, instead of the synced one that waited.
            .onChange(of: session.timer.waitingSetting) { storeTimer() }
            .onChange(of: session.isTalkRunning) { _, isRunning in
                if !isRunning { session.talkEnded() }
            }
            // With sync the offer can come late; it waits like the questions of sync.
            .queuedPresentation(Binding(get: { companion.orphan != nil && session.mayAskQuestions }, set: { _ in })) { view, isPresented in
                view.alert(
                    Text("Use Data from a Missing PDF?"),
                    isPresented: isPresented,
                    presenting: companion.orphan
                ) { _ in
                    Button("Use Data") {
                        Task {
                            if let settings = await companion.takeOverOrphan() {
                                session.applyStoredSettings(settings)
                            }
                        }
                    }
                    Button("Don’t Use", role: .cancel) {
                        Task { await companion.declineOrphan() }
                    }
                } message: { orphan in
                    Text("A PDF named “\(orphan.pdf.fileName)” with the same number of pages can no longer be found. You can use its stored data for this PDF.")
                }
            }
            // Joining with a synced deck (SYNC-04), through the same queue.
            .syncQuestionAlert(session)
            // Documents of another iCloud account (SYNC-08), if no other window asks.
            .accountQuestionAlert()
            // Notes or drawings that cannot be saved (NOTES-16).
            .saveProblemAlert()
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    saveInBackground(companion)
                }
            }
            .onAppear { openCompanions?.add(companion) }
            .onDisappear {
                // Removed only after the save, so quitting right after closing still waits for it.
                saveInBackground(companion) { [openCompanions] in
                    openCompanions?.remove(companion)
                }
            }
            #if os(macOS)
            // The presenter window shows the system's edited dot in its close button (DOC-09).
            .background(WindowBridge { newWindow in
                windowReference.window = newWindow
                newWindow.isDocumentEdited = companion.isEdited
            })
            .onChange(of: companion.isEdited) { _, isEdited in
                windowReference.window?.isDocumentEdited = isEdited
            }
            #endif
    }

    /// Changes from iCloud sync show in the window, and closing the document releases its
    /// entry to the engine (SYNC-02).
    private func connectToSync() {
        guard let sync else { return }
        if settings == nil { MissingService.report(AppSettings.self, in: CompanionFileModifier.self) }
        // Without the settings the drawings on screen stay as they are; nothing stores them
        // then either (`savedDrawings(_:)`), so the synced ones are not overwritten.
        companion.onStoredChange = { [weak session, settings] source in
            session?.applyStoredChange(from: source, savesDrawings: settings?.savesDrawings ?? false)
        }
        companion.acceptsSyncedChange = { [weak session] change in
            session?.acceptsSyncedChange(change) ?? true
        }
        session.onCompanionReleased = { [sync] id in
            await sync.documentDidClose(entry: id)
        }
    }

    private func storeTimer() {
        let timer = session.timer
        companion.updateSettings { $0.storeTimer(of: timer) }
    }

    /// Saves pending changes. On iPadOS the system keeps the app running until the write
    /// finished, also when it moves to the background.
    private func saveInBackground(_ companion: DocumentCompanion, then completion: @escaping @MainActor () -> Void = {}) {
        #if os(iOS)
        let application = UIApplication.shared
        let backgroundTask = BackgroundTask()
        backgroundTask.id = application.beginBackgroundTask(withName: "Save document data") {
            // Out of time: end the task, so the system suspends the app instead of ending it.
            backgroundTask.end()
        }
        Task {
            await companion.flush()
            completion()
            backgroundTask.end()
        }
        #else
        Task {
            await companion.flush()
            completion()
        }
        #endif
    }
}

extension PresentationSession {
    /// Shows the stored per-document settings (SET-02): at the end of opening, after taking
    /// over orphaned data (NOTES-12), after importing a `.slidepilot` file (NOTES-11) and
    /// after iCloud sync changed them (SYNC-02, which applies the timer on its own).
    func applyStoredSettings(_ settings: DocumentSettings, appliesTimer: Bool = true) {
        if let layout = settings.layout {
            self.layout.applyStoredLayout(layout)
        }
        // Only for the sidebar: a sheet over the slides right after opening helps nobody.
        if let isNavigatorDisplayed = settings.isNavigatorDisplayed, !navigatorUsesSheet {
            self.isNavigatorDisplayed = isNavigatorDisplayed
        }
        if let isPointerDisplayed = settings.isPointerDisplayed {
            pointer.isShown = isPointerDisplayed
        }
        if let pointerAppearance = settings.pointerAppearance {
            pointer.appearance = pointerAppearance
        }
        if let groupsBuildSteps = settings.groupsBuildSteps {
            frameModel.groupsBuildSteps = groupsBuildSteps
        }
        applyStoredNotesDisplay(mode: settings.notesMode, position: settings.notesPosition)
        // Unchanged values leave a running time alone (TIME-03, TIME-04).
        if appliesTimer {
            timer.applyStoredTimer(from: settings)
        }
    }
}


#if os(iOS)
/// The identifier of a background task, shared by the save and the expiration handler.
final class BackgroundTask {
    var id = UIBackgroundTaskIdentifier.invalid

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif

#if os(macOS)
/// The presenter window of a document, for the edited dot (DOC-09).
private final class WindowReference {
    weak var window: NSWindow?
}
#endif

/// Tries a change that iCloud sync could not make during a stroke, marked text or the talk again
/// once that ends, also when the stroke is cancelled (SYNC-02). A leaf of its own: the stroke in
/// progress changes with every point, which must not rebuild the document's modifier.
private struct SyncedChangeRetry: View {
    let session: PresentationSession

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: session.acceptsSyncedChange(.newContent)) { _, accepts in retry(if: accepts) }
            .onChange(of: session.acceptsSyncedChange(.deletion)) { _, accepts in retry(if: accepts) }
    }

    private func retry(if accepts: Bool) {
        guard accepts else { return }
        let companion = session.companion
        Task { await companion.syncedChangesMayFollow() }
    }
}
