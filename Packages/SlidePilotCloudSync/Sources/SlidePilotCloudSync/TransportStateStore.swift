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
/// earlier account resumes where it was. Writes tell whether they reached the disk: the
/// transport keeps what was not written and tries again.
struct TransportStateStore: Sendable {
    let folder: URL
    #if DEBUG
    /// For tests: a write to a file this answers true for fails, as on a full disk.
    var refusesWrite: @Sendable (URL) -> Bool = { _ in false }
    #endif

    init(folder: URL) {
        self.folder = folder
    }

    private var accountFile: URL { folder.appending(path: "transport.json") }

    private struct Stored: Codable {
        var lastAccountID: String?
    }

    var lastAccountID: String? {
        guard let data = try? Data(contentsOf: accountFile) else { return nil }
        return (try? JSONDecoder().decode(Stored.self, from: data))?.lastAccountID
    }

    /// Not written is harmless: the next available status writes it again.
    @discardableResult
    func setLastAccountID(_ accountID: String) -> Bool {
        guard lastAccountID != accountID else { return true }
        guard let data = try? JSONEncoder().encode(Stored(lastAccountID: accountID)) else { return false }
        return write(data, to: accountFile)
    }

    func engineState(accountID: String) -> Data? {
        try? Data(contentsOf: engineStateFile(accountID))
    }

    @discardableResult
    func saveEngineState(_ data: Data, accountID: String) -> Bool {
        write(data, to: engineStateFile(accountID))
    }

    /// Removes the account's engine state; `true` when none is left. Removing works also where a
    /// write fails (a full disk).
    @discardableResult
    func removeEngineState(accountID: String) -> Bool {
        do {
            try FileManager.default.removeItem(at: engineStateFile(accountID))
            return true
        } catch {
            return engineState(accountID: accountID) == nil
        }
    }

    /// The account's next session starts from no state, until a fetch of it finished
    /// (`SyncTransport.refetchAll`); kept on disk so a relaunch before that still does.
    func needsFullRefetch(accountID: String) -> Bool {
        FileManager.default.fileExists(atPath: fullRefetchFile(accountID).path(percentEncoded: false))
    }

    @discardableResult
    func setNeedsFullRefetch(_ needs: Bool, accountID: String) -> Bool {
        let url = fullRefetchFile(accountID)
        guard !needs else { return write(Data(), to: url) }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return !needsFullRefetch(accountID: accountID)
        }
    }

    private func accountFolder(_ accountID: String) -> URL {
        // The ID is hex, so it is a safe folder name.
        folder.appending(path: accountID)
    }

    private func engineStateFile(_ accountID: String) -> URL {
        accountFolder(accountID).appending(path: "engine-state")
    }

    private func fullRefetchFile(_ accountID: String) -> URL {
        accountFolder(accountID).appending(path: "refetch-all")
    }

    private func write(_ data: Data, to url: URL) -> Bool {
        #if DEBUG
        guard !refusesWrite(url) else { return false }
        #endif
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
