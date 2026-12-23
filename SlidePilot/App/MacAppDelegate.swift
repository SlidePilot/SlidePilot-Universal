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
        Task { [sync] in
            await companions.flushAll()
            // After the flush, so the engine sends what the last saves changed.
            await sync?.appDidEnterBackground()
            sender.reply(toApplicationShouldTerminate: true)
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
#endif
