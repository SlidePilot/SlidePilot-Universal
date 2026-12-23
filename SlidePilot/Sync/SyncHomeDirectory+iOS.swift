#if os(iOS)
import Foundation

/// iPad and iPhone see iCloud files under "Library/Mobile Documents" only, so no home folder
/// maps a place (ADR 0025).
nonisolated enum SyncHomeDirectory {
    static let user: URL? = nil
}
#endif
