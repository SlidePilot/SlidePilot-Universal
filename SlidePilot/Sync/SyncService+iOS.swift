#if os(iOS)
import UIKit

extension SyncService {
    /// The app left the foreground: the engine sends what it held back, inside a background
    /// task, so iPadOS keeps the app running until it is done.
    func appLeftForeground() {
        let backgroundTask = BackgroundTask()
        backgroundTask.id = UIApplication.shared.beginBackgroundTask(withName: "Sync document data") {
            // Out of time: end the task, so the system suspends the app instead of ending it.
            backgroundTask.end()
        }
        Task {
            await appDidEnterBackground()
            backgroundTask.end()
        }
    }
}
#endif
