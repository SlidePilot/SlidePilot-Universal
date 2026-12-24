import OSLog
import SlidePilotCore
import SwiftUI

/// The app-wide objects that views read from the environment, in one value.
///
/// Many views read them as optional environment values, so a root view that misses one shows
/// a wrong state instead of failing (the launch screen's Settings showed a build without sync).
/// Every scene and every SwiftUI root hosted from UIKit therefore applies all of them with
/// `appServices(_:)`, and UIKit presenters take this value as a parameter, so a new path
/// cannot forget one.
struct AppServices {
    let registry: SessionRegistry
    let settings: AppSettings
    let remote: RemoteService
    let pro: ProStore
    let sync: SyncService
    /// The open documents' companions, for the stored data overview (SET-07).
    let companions: OpenCompanions
    #if os(iOS)
    let externalDisplays: ExternalDisplayStatus
    let audienceTrial: AudienceOutputTrial
    #else
    let presentationWindows: MacPresentationWindows
    #endif
}

extension View {
    /// Puts all app-wide objects into the environment.
    func appServices(_ services: AppServices) -> some View {
        environment(services.registry)
            .environment(services.settings)
            .environment(services.remote)
            .environment(services.pro)
            .environment(services.sync)
            .environment(services.companions)
            #if os(iOS)
            .environment(services.externalDisplays)
            .environment(services.audienceTrial)
            #else
            .environment(services.presentationWindows)
            #endif
    }
}

#if os(iOS)
extension AppDelegate {
    var services: AppServices {
        AppServices(
            registry: registry, settings: settings, remote: remote, pro: pro, sync: sync,
            companions: companions, externalDisplays: externalDisplays, audienceTrial: audienceTrial
        )
    }
}
#endif

/// Makes a missing app-wide object visible where the app always has one: the view would
/// otherwise show a wrong state (e.g. "This build does not sync" in a build that syncs).
/// Debug builds stop; previews and the snapshot tests host views without them on purpose.
enum MissingService {
    static func report(_ service: Any.Type, in view: Any.Type) {
        let message = "\(view) got no \(service) from the environment; apply appServices(_:) to its root."
        appServicesLog.fault("\(message, privacy: .public)")
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        let isHostedOnPurpose = environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
            || environment["XCTestConfigurationFilePath"] != nil
        if !isHostedOnPurpose { assertionFailure(message) }
        #endif
    }
}

nonisolated private let appServicesLog = Logger(subsystem: "SlidePilot", category: "AppServices")
