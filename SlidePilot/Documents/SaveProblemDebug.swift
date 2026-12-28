#if DEBUG
import Foundation

/// Makes every write of notes and drawings fail (NOTES-16), for checking and screenshots: chosen in
/// the Debug menu on the Mac or with `-SlidePilotDebugSaveProblem storageFull` on iPad and iPhone.
nonisolated enum SaveProblemDebug {
    static let key = "SlidePilotDebugSaveProblem"
    static let storageFull = "storageFull"
    static let cannotWrite = "cannotWrite"

    /// The error for the companion store. Ends a choice of the launch before, so no run starts
    /// with a broken disk by accident; a launch argument stays.
    static func start() -> @Sendable (URL) -> (any Error)? {
        UserDefaults.standard.removeObject(forKey: key)
        return { _ in
            switch UserDefaults.standard.string(forKey: key) {
            case storageFull: CocoaError(.fileWriteOutOfSpace)
            case cannotWrite: CocoaError(.fileWriteNoPermission)
            default: nil
            }
        }
    }
}
#endif
