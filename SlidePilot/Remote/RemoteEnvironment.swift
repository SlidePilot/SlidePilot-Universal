import Foundation
import SlidePilotCore
import SlidePilotRemoteProtocol
#if os(iOS)
import UIKit
#endif

extension RemoteService {
    /// The service of the running app: its stored instance ID, the device name, the
    /// Keychain trust store, the open documents and the Pro status.
    static func live(settings: AppSettings, registry: SessionRegistry, pro: ProStore) -> RemoteService {
        let identity = liveIdentity()
        #if DEBUG
        // The demo device of the App Store screenshots, with trust kept in memory (STORE-03).
        let demoTrust = InMemoryTrustStore()
        if let demoHost = RemoteDemoHost.fromLaunchArguments(appIdentity: identity, appTrustStore: demoTrust) {
            let service = RemoteService(settings: settings, identity: identity, trustStore: demoTrust, registry: registry, pro: pro)
            service.demoHost = demoHost
            service.fallbackAlerts = RemoteFallbackAlertPresenter(remote: service)
            return service
        }
        #endif
        let service = RemoteService(
            settings: settings, identity: identity, trustStore: liveTrustStore(), registry: registry, pro: pro
        )
        service.fallbackAlerts = RemoteFallbackAlertPresenter(remote: service)
        return service
    }

    /// Not a secret (it is in the Bonjour TXT record), so user defaults are fine.
    private static let instanceIDKey = "remoteInstanceID"

    private static func liveIdentity() -> LocalIdentity {
        let defaults = UserDefaults.standard
        let instanceID: InstanceID
        if let stored = defaults.string(forKey: instanceIDKey).flatMap(InstanceID.init(string:)) {
            instanceID = stored
        } else {
            instanceID = InstanceID()
            defaults.set(instanceID.description, forKey: instanceIDKey)
        }
        return LocalIdentity(instanceID: instanceID, deviceName: deviceName)
    }

    private static var deviceName: String {
        if isTestHostBuild {
            // Screenshots of the test build must not show the real computer name.
            return "SlidePilot Test Mac"
        }
        #if os(macOS)
        return Host.current().localizedName ?? "Mac"
        #else
        return UIDevice.current.name
        #endif
    }

    private static func liveTrustStore() -> any TrustStore {
        if isTestHostBuild || isHostingTests {
            // These builds are rebuilt and re-signed often; Keychain items of an earlier
            // build would ask for the login password. Their trust lasts until they quit.
            return InMemoryTrustStore()
        }
        // Derived from the bundle ID, so builds with other IDs keep their own trust.
        return KeychainTrustStore(service: "\(Bundle.main.bundleIdentifier ?? "SlidePilot").remote-trust")
    }

    private static var isTestHostBuild: Bool {
        #if DEBUG
        Bundle.main.bundleIdentifier?.hasSuffix(".testhost") == true
        #else
        false
        #endif
    }

    /// True while the app runs as the host of app tests or Mac snapshots: xcodebuild sets
    /// this variable for the hosted test bundle.
    private static var isHostingTests: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #else
        false
        #endif
    }
}
