#if os(macOS)
import AppKit
import SlidePilotCore

/// Saves the documents' companion entries before the app quits (SET-02, NOTES-07): a
/// change from the last half second would otherwise still wait for its delayed save.
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    let companions = OpenCompanions()
    /// The donation hint; only the free download has one (SET-08, ADR 0011).
    let donationHint: DonationHint? = ProductEdition.showsDonationHint
        ? DonationHint(store: UserDefaults.standard) : nil

    /// Set by the app at launch (SYNC-02).
    var sync: SyncService?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reply = TerminateReply(sender)
        Task { [sync] in
            await companions.flushAll()
            guard let sync else { return reply.send() }
            // After the flush, so the engine sends what the last saves changed. Limited, so a
            // slow network never holds up quitting: what is not sent yet goes at the next launch.
            Task {
                try? await Task.sleep(for: .seconds(5))
                reply.send()
            }
            await sync.appDidEnterBackground()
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
        if sync?.usesCloudKit == true {
            NSApplication.shared.registerForRemoteNotifications()
        }
    }
}

/// Answers `applicationShouldTerminate` once, whichever comes first.
private final class TerminateReply {
    private var sender: NSApplication?

    init(_ sender: NSApplication) { self.sender = sender }

    func send() {
        sender?.reply(toApplicationShouldTerminate: true)
        sender = nil
    }
}
#endif
