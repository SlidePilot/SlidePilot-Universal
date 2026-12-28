#if os(macOS)
import AppKit
import OSLog
import SlidePilotCore

/// Saves the documents' companion entries before the app quits (SET-02, NOTES-07): a
/// change from the last half second would otherwise still wait for its delayed save.
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    let companions = OpenCompanions()
    /// The donation hint; only the free download has one (SET-08, ADR 0011).
    let donationHint: DonationHint? = ProductEdition.showsDonationHint
        ? DonationHint(store: UserDefaults.standard) : nil

    /// The app-wide settings (SET-01), here so iCloud sync can be created with them.
    let settings = AppSettings(store: UserDefaults.standard)
    /// iCloud sync (SYNC-02); one per app, as on iPadOS.
    private(set) lazy var sync: SyncService = {
        #if DEBUG
        Self.syncServices += 1
        assert(Self.syncServices == 1, "A second MacAppDelegate made a second SyncService")
        #endif
        return SyncService(settings: settings, openCompanions: companions)
    }()

    #if DEBUG
    private static var syncServices = 0
    #endif

    /// How long quitting waits for the upload of the last changes.
    private static let quitSendLimit = Duration.seconds(3)

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reply = TerminateReply(sender)
        Task { [sync, companions] in
            // Saving is local and never cut short.
            await companions.flushAll()
            // What could not be saved is lost with the app (NOTES-16).
            if let problem = await CompanionStore.app?.saveProblem {
                guard await SaveProblemText.confirmsQuit(despite: problem) else {
                    reply.send(false)
                    return
                }
                // There may be space again since the question came up.
                await companions.flushAll()
            }
            // Then the send, limited so a slow network never holds up quitting: what is not
            // sent yet goes at the next launch. Whichever ends first replies; the other finds
            // the reply sent.
            Task {
                try? await Task.sleep(for: Self.quitSendLimit)
                reply.send()
            }
            await sync.sendPendingChanges()
            reply.send()
        }
        return .terminateLater
    }

    /// Keeps Save and the other saving items out of the File menu (#136).
    private let fileMenu = ViewerFileMenu()

    func applicationWillFinishLaunching(_ notification: Notification) {
        fileMenu.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        donationHint?.recordLaunch()
        // Pushes tell CKSyncEngine about changes on other devices; only its transport needs them.
        if sync.usesCloudKit {
            NSApplication.shared.registerForRemoteNotifications()
        }
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        sync.pushRegistration(succeeded: true)
    }

    /// Without pushes, changes of other devices arrive when the app becomes active and every few
    /// minutes while it is (SYNC-02).
    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        pushLog.error("Registering for pushes failed: \(error.localizedDescription, privacy: .private)")
        sync.pushRegistration(succeeded: false)
    }
}

private let pushLog = Logger(subsystem: "SlidePilot", category: "Sync")

/// Answers `applicationShouldTerminate` once, whichever comes first.
private final class TerminateReply {
    private var sender: NSApplication?

    init(_ sender: NSApplication) { self.sender = sender }

    func send(_ quits: Bool = true) {
        sender?.reply(toApplicationShouldTerminate: quits)
        sender = nil
    }
}
#endif
