import Foundation
import SlidePilotCloudSync
import SlidePilotCore

/// Creates the transport of iCloud sync (ADR 0025): the CloudKit one only in a build that carries
/// the iCloud entitlement (the Info.plist key holds the container ID, see SLIDEPILOT_ICLOUD_SYNC)
/// and never in a test run or the Mac test host build. Otherwise the unavailable one, and no
/// CKContainer is ever created.
enum SyncTransportFactory {
    static func makeTransport(stateFolder: URL, isActive: Bool) -> any SyncTransport {
        guard let container = containerIdentifier() else { return UnavailableSyncTransport() }
        return CloudSyncTransport(backend: CloudKitBackend(containerIdentifier: container), folder: stateFolder, isActive: isActive)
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
}
