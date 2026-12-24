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
    /// Turns on the debug transport in the app's own container at the next launch: the Debug
    /// menu's way for the Mac test build, which always launches with the same arguments.
    static let debugFolderTransportKey = "SlidePilotDebugFolderTransport"
    /// The account of that transport (`debugAccountID`), set by the Debug menu.
    static let debugFolderAccountKey = "SlidePilotDebugFolderAccount"

    /// The folder of the debug transport, from the launch argument
    /// `-SlidePilotSyncDebugServer <absolute folder>`: several debug builds on one folder sync
    /// with each other without CloudKit. Else, if the Debug menu turned it on, a folder per
    /// account in the app's own container.
    static func debugServerFolder(
        arguments: [String] = ProcessInfo.processInfo.arguments, defaults: UserDefaults = .standard
    ) -> URL? {
        if let index = arguments.firstIndex(of: "-SlidePilotSyncDebugServer"), arguments.indices.contains(index + 1) {
            let path = arguments[index + 1]
            guard path.hasPrefix("/") else { return nil }
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        guard defaults.bool(forKey: debugFolderTransportKey),
              let support = try? FileManager.default.url(
                  for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
              )
        else { return nil }
        // One folder per account: the folder transport keeps no accounts apart itself.
        let account = debugAccountID(arguments: [], defaults: defaults) ?? "default"
        return support.appending(path: "DebugSyncServer/\(account)", directoryHint: .isDirectory)
    }

    /// Another account for the debug transport, from `-SlidePilotSyncDebugAccount <name>` or the
    /// Debug menu, to test an account change (SYNC-08); give it a server folder of its own.
    static func debugAccountID(
        arguments: [String] = ProcessInfo.processInfo.arguments, defaults: UserDefaults = .standard
    ) -> String? {
        if let index = arguments.firstIndex(of: "-SlidePilotSyncDebugAccount"), arguments.indices.contains(index + 1),
           !arguments[index + 1].isEmpty {
            return arguments[index + 1]
        }
        return defaults.string(forKey: debugFolderAccountKey).flatMap { $0.isEmpty ? nil : $0 }
    }
    #endif
}
