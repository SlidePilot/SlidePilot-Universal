#if os(macOS)
import Darwin
import Foundation

/// The user's home folder, for the place of PDFs on the Desktop and in Documents in iCloud
/// (ADR 0025). The sandbox's home folder is the app's container, so the account's is read.
nonisolated enum SyncHomeDirectory {
    static let user: URL? = {
        guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { return nil }
        return URL(filePath: String(cString: directory), directoryHint: .isDirectory)
    }()
}
#endif
