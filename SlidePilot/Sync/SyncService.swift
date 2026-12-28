import Foundation
import Observation
import OSLog
import SlidePilotCloudSync
import SlidePilotCore
import SlidePilotRendering

/// iCloud sync in the app (SYNC-02, ADR 0025): owns the one `SyncEngine`, created at launch next
/// to the other app-wide objects and handed to the views through the environment.
///
/// Without a companion store there is no engine and documents work as without sync. The engine
/// exists in every other build, also while the switch is off; a build without the iCloud
/// container gets the unavailable transport, so nothing leaves the device.
@MainActor
@Observable
final class SyncService {
    /// The latest status of the engine (SYNC-02); `nil` until it reported one.
    private(set) var status: SyncStatus?
    /// The open questions about joining a PDF's data with a synced deck (SYNC-04).
    private(set) var questions: [SyncJoinQuestion] = []
    /// The windows that can show the question about another account's documents (SYNC-08).
    let accountQuestionHosts = AccountQuestionHosts()

    @ObservationIgnored let engine: SyncEngine?
    /// The factory made the CloudKit transport: only then does the app register for pushes.
    @ObservationIgnored let usesCloudKit: Bool
    /// The CloudKit transport, told whether pushes reach it.
    @ObservationIgnored private let cloudTransport: CloudSyncTransport?
    @ObservationIgnored private var pushReport: Task<Void, Never>?
    /// The build has a transport that syncs: not the unavailable one (ADR 0025).
    @ObservationIgnored let canSync: Bool
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let companions: CompanionStore?
    /// The open documents, saved before the engine sends as the app leaves the foreground.
    @ObservationIgnored private let openCompanions: OpenCompanions?
    @ObservationIgnored private var start: Task<Void, Never>?
    @ObservationIgnored private var listeners: [Task<Void, Never>] = []

    init(settings: AppSettings, openCompanions: OpenCompanions?, companions: CompanionStore? = .app) {
        self.settings = settings
        self.companions = companions
        self.openCompanions = openCompanions
        guard let companions, let state = try? SyncStateStore.appContainer(), let transportFolder = Self.transportFolder() else {
            engine = nil
            usesCloudKit = false
            cloudTransport = nil
            canSync = false
            return
        }
        let transport = SyncTransportFactory.makeTransport(stateFolder: transportFolder)
        cloudTransport = transport as? CloudSyncTransport
        usesCloudKit = cloudTransport != nil
        canSync = !(transport is UnavailableSyncTransport)
        let engine = SyncEngine(
            companions: companions, state: state, transport: transport,
            isEnabled: settings.syncsWithICloud, carriesDrawings: settings.savesDrawings,
            joiningNotes: { first, second in TextNotes.joined(first: first, second: second) },
            fingerprints: { entry in await SyncFingerprints.unopened(entry) }
        )
        self.engine = engine
        let statusUpdates = engine.statusUpdates
        let questionUpdates = engine.questionUpdates
        listeners = [
            Task { [weak self] in
                for await status in statusUpdates {
                    self?.engineReported(status)
                }
            },
            Task { [weak self] in
                for await questions in questionUpdates {
                    self?.questions = questions
                }
                // The stream ends when the engine stops: nothing is left that could take an answer.
                self?.questions = []
            },
        ]
        // From launch on, so changes made before the first document opens are synced too.
        start = Task { await engine.start() }
    }

    #if DEBUG
    /// A service without an engine that shows a fixed status, for the Mac snapshots: its actions
    /// do nothing.
    convenience init(fixedStatus: SyncStatus, settings: AppSettings) {
        self.init(settings: settings, openCompanions: nil, companions: nil)
        status = fixedStatus
    }

    /// A fixed state of the Debug menu or a launch argument (`SyncDebugState`): its status
    /// replaces the engine's until it is cleared; the engine's latest one shows again then.
    var debugOverride: SyncDebugOverride? {
        didSet { status = debugOverride?.status ?? engineStatus }
    }
    @ObservationIgnored private var engineStatus: SyncStatus?
    #endif

    private func engineReported(_ status: SyncStatus) {
        #if DEBUG
        engineStatus = status
        guard debugOverride?.status == nil else { return }
        #endif
        self.status = status
    }

    isolated deinit {
        listeners.forEach { $0.cancel() }
    }

    /// Whether open documents are connected to the engine: there is an engine and the switch is
    /// on. Also in builds that cannot sync (the free download, the test build), so fingerprints
    /// are kept, the NOTES-12 offer waits for the engine and a lost entry is still taken over on a
    /// strong match.
    var connectsDocuments: Bool { engine != nil && settings.syncsWithICloud }

    /// Whether changes can reach other devices: documents are connected and the build has a
    /// transport that syncs. Only for what the user is told (the deletion reach), never for
    /// whether documents connect or hold the NOTES-12 offer.
    var reachesOtherDevices: Bool { connectsDocuments && canSync }

    /// Returns once documents may open their entry: the engine hears every change of the store.
    /// Its state may still be loading.
    func readyForDocuments() async {
        await engine?.waitUntilObserving()
    }

    /// Returns once the engine loaded its state and its transport started.
    func ready() async {
        await start?.value
    }

    /// The user's switch: stores it, then tells the engine.
    func setEnabled(_ isEnabled: Bool) async {
        settings.syncsWithICloud = isEnabled
        await ready()
        await engine?.setEnabled(isEnabled)
    }

    /// Save drawings (DRAW-06). Off: the engine first strips the drawings from its bases and
    /// removes them from every entry in one step, so no send in between deletes them in iCloud;
    /// only then the setting turns off and the open documents drop theirs. On: the setting
    /// first, then the engine.
    func setSavesDrawings(_ savesDrawings: Bool) async {
        if savesDrawings {
            settings.savesDrawings = true
            await ready()
            await engine?.setCarriesDrawings(true)
        } else {
            if let engine {
                await ready()
                await engine.setCarriesDrawings(false)
            } else {
                await companions?.removeAllDrawings()
            }
            settings.savesDrawings = false
        }
    }

    /// The app leaves the foreground or quits: the open documents save first, the engine hears
    /// of those saves (its queue is idle after them) and makes a changed fingerprint due, then
    /// one send goes out and is awaited, outside the engine's queue. The callers limit the time.
    func appDidEnterBackground() async {
        await openCompanions?.flushAll()
        await sendPendingChanges()
    }

    /// Sends what the saved documents changed, once the engine took every save in. The caller
    /// saved the open documents before.
    func sendPendingChanges() async {
        await ready()
        guard let engine else { return }
        await engine.waitForStoredChanges()
        await engine.appDidEnterBackground()
        await engine.sendNow()
    }

    /// The registration for pushes worked, or failed with `error`. Without pushes, changes of
    /// other devices arrive when the app becomes active and every few minutes while it is
    /// (SYNC-02).
    func pushRegistration(failedWith error: (any Error)?) {
        if let error {
            syncLog.error("Registering for pushes failed: \(error.localizedDescription, privacy: .private)")
        }
        let succeeded = error == nil
        guard let cloudTransport else { return }
        // One after another, so the transport learns the last result last.
        let previous = pushReport
        pushReport = Task {
            await previous?.value
            await cloudTransport.pushRegistration(succeeded: succeeded)
        }
    }

    /// The document of `entry` closed and released its entry.
    func documentDidClose(entry id: UUID) async {
        await ready()
        await engine?.documentDidClose(entry: id)
    }

    /// Next to the companion files, like the engine's sync state.
    private static func transportFolder() -> URL? {
        guard let support = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ) else { return nil }
        return support.appending(path: "SyncTransport", directoryHint: .isDirectory)
    }
}
