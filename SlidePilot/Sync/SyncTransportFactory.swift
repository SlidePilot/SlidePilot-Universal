import Foundation
import SlidePilotCloudSync
import SlidePilotCore

/// Creates the transport of iCloud sync (ADR 0025): the CloudKit one only in a build that carries
/// the iCloud entitlement (the Info.plist key holds the container ID, see SLIDEPILOT_ICLOUD_SYNC)
/// and never in a test run or the Mac test host build. Otherwise the unavailable one, and no
/// CKContainer is ever created.
enum SyncTransportFactory {
    static func makeTransport(stateFolder: URL) -> any SyncTransport {
        #if DEBUG
        if let folder = debugServerFolder() {
            return FolderSyncTransport(folder: folder, accountID: debugAccountID() ?? FolderSyncTransport.accountID)
        }
        #endif
        guard let container = containerIdentifier() else { return UnavailableSyncTransport() }
        return CloudSyncTransport(backend: CloudKitBackend(containerIdentifier: container), folder: stateFolder)
    }

    static func containerIdentifier(
        bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        guard let identifier = bundle.object(forInfoDictionaryKey: "SlidePilotICloudContainer") as? String,
              !identifier.isEmpty, !identifier.contains("$(")
        else { return nil }
        // xcodebuild sets this for app-hosted tests and the Mac snapshots.
        guard environment["XCTestConfigurationFilePath"] == nil else { return nil }
        guard bundle.bundleIdentifier?.hasSuffix(".testhost") != true else { return nil }
        return identifier
    }

    #if DEBUG
    /// The folder of the debug transport, from the launch argument
    /// `-SlidePilotSyncDebugServer <absolute folder>`: several debug builds on one folder sync
    /// with each other without CloudKit.
    static func debugServerFolder(arguments: [String] = ProcessInfo.processInfo.arguments) -> URL? {
        guard let index = arguments.firstIndex(of: "-SlidePilotSyncDebugServer"), arguments.indices.contains(index + 1) else {
            return nil
        }
        let path = arguments[index + 1]
        guard path.hasPrefix("/") else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// Another account for the debug transport, from `-SlidePilotSyncDebugAccount <name>`, to test
    /// an account change (SYNC-08); give it a server folder of its own.
    static func debugAccountID(arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
        guard let index = arguments.firstIndex(of: "-SlidePilotSyncDebugAccount"), arguments.indices.contains(index + 1),
              !arguments[index + 1].isEmpty
        else { return nil }
        return arguments[index + 1]
    }
    #endif
}
