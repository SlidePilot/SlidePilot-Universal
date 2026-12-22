import CryptoKit
import Foundation

/// The opaque account ID of sync: the SHA-256 of the container's user record name, as hex. Stable
/// for one iCloud account; the user record name itself is never stored or logged.
public enum CloudAccountID {
    public static func make(userRecordName: String) -> String {
        SHA256.hash(data: Data(userRecordName.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The transport's own files in the folder the app passes in: the last known account, and one
/// subfolder per account with the serialized `CKSyncEngine` state, so switching back to an
/// earlier account resumes where it was.
struct TransportStateStore: Sendable {
    let folder: URL

    private var accountFile: URL { folder.appending(path: "transport.json") }

    private struct Stored: Codable {
        var lastAccountID: String?
    }

    var lastAccountID: String? {
        guard let data = try? Data(contentsOf: accountFile) else { return nil }
        return (try? JSONDecoder().decode(Stored.self, from: data))?.lastAccountID
    }

    func setLastAccountID(_ accountID: String) {
        guard lastAccountID != accountID, let data = try? JSONEncoder().encode(Stored(lastAccountID: accountID)) else { return }
        write(data, to: accountFile)
    }

    func engineState(accountID: String) -> Data? {
        try? Data(contentsOf: engineStateFile(accountID))
    }

    func saveEngineState(_ data: Data, accountID: String) {
        write(data, to: engineStateFile(accountID))
    }

    private func engineStateFile(_ accountID: String) -> URL {
        // The ID is hex, so it is a safe folder name.
        folder.appending(path: accountID).appending(path: "engine-state")
    }

    /// A state that cannot be written is fetched again later; nothing is lost.
    private func write(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
