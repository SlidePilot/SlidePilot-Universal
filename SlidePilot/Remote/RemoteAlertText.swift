import Foundation

// The texts of the pairing alerts (REM-02), shared by `remoteAlerts()` and the fallback's
// system alerts, so both show the same question.

extension RemoteService.PairingRequest {
    var alertTitle: String {
        String(localized: "Pair with “\(deviceName)”?")
    }

    var alertMessage: String {
        String(localized: "Code: \(formattedCode)\n\nPair only if “\(deviceName)” shows the same code.")
    }
}

extension RemoteService.Problem {
    var alertTitle: String {
        switch kind {
        case .declined: String(localized: "Pairing with “\(deviceName)” Cancelled")
        case .incompatibleVersion, .unreachable: String(localized: "Can’t Connect to “\(deviceName)”")
        case .notVerified: String(localized: "Pairing with “\(deviceName)” Failed")
        }
    }

    var alertMessage: String {
        switch kind {
        case .declined:
            String(localized: "The pairing was cancelled. To pair, try again and confirm the same code on both devices.")
        case .incompatibleVersion(let peerNeedsUpdate):
            peerNeedsUpdate
                ? String(localized: "Update SlidePilot on “\(deviceName)” to the latest version.")
                : String(localized: "Update SlidePilot on this device to the latest version.")
        case .notVerified:
            String(localized: "The devices could not verify each other. Try again.")
        case .unreachable:
            String(localized: "Check that both devices are on the same network and SlidePilot is open on “\(deviceName)”.")
        }
    }
}
