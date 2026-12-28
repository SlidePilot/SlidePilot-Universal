import SlidePilotCore
import SwiftUI

/// What the app does at launch on every platform, called by the Mac's and the iPad's app
/// delegate and app.
enum AppLaunch {
    /// Removes what earlier runs left behind.
    static func cleanUp(after sync: SyncService) {
        CompanionStore.cleanUpAtLaunch(after: sync)
        // Copies of embedded videos that a crash or force quit left behind (#142).
        EmbeddedFileStore.removeLeftovers()
    }

    /// Pushes tell CKSyncEngine about changes on other devices; only its transport needs them.
    /// The app delegate passes the result to `SyncService.pushRegistration`.
    static func registerForPushes(_ sync: SyncService) {
        guard sync.usesCloudKit else { return }
        #if os(macOS)
        NSApplication.shared.registerForRemoteNotifications()
        #else
        UIApplication.shared.registerForRemoteNotifications()
        #endif
    }
}
