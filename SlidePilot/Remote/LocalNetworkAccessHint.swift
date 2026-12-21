import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Where the user turns the app's local network access back on (REM-02). The system asks
/// only once, so after a "Don't Allow" the remote finds no device until it is changed there.
enum LocalNetworkSettings {
    static var url: URL? {
        #if os(macOS)
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")
        #else
        // The app's own page in Settings, which has the Local Network switch.
        URL(string: UIApplication.openSettingsURLString)
        #endif
    }

    static let symbolName = "network.slash"

    /// How to turn it on, for the end of a hint.
    static var instructions: Text {
        #if os(macOS)
        Text("Turn on SlidePilot in System Settings ▸ Privacy & Security ▸ Local Network.")
        #else
        Text("Turn on Local Network for SlidePilot in Settings.")
        #endif
    }
}

/// Opens the system's settings for the app's local network access.
struct OpenLocalNetworkSettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            if let url = LocalNetworkSettings.url {
                openURL(url)
            }
        } label: {
            #if os(macOS)
            Text("Open System Settings")
            #else
            Text("Open Settings")
            #endif
        }
    }
}

/// The empty state of the device list while the system keeps the app off the local network.
struct LocalNetworkDeniedView: View {
    var body: some View {
        ContentUnavailableView {
            Label("Local Network Access Is Off", systemImage: LocalNetworkSettings.symbolName)
        } description: {
            Text("SlidePilot can’t find other devices without it.")
            LocalNetworkSettings.instructions
        } actions: {
            OpenLocalNetworkSettingsButton()
        }
    }
}
