import SlidePilotRemoteProtocol
import SwiftUI

/// The Remote pane (REM-02, REM-03): remote control on/off and the trusted devices.
/// Devices are paired in remote mode (REM-07) on the controlling device.
///
/// The pairing code and problem alerts come from `remoteAlerts()`: on the Mac on the pane and
/// the Trusted Devices sheet, on iPad on the settings sheet's navigation stack, so they show
/// wherever the user is in Settings.
struct RemoteSettingsPane: View {
    @Environment(RemoteService.self) private var remote
    @State private var isShowingTrustedDevices = false

    var body: some View {
        content
    }

    @ViewBuilder private var content: some View {
        #if os(macOS)
        SettingsPane { sections }
            .remoteAlerts()
            .sheet(isPresented: $isShowingTrustedDevices) {
                NavigationStack {
                    TrustedDevicesList()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { isShowingTrustedDevices = false }
                            }
                        }
                }
                .frame(minWidth: 380, minHeight: 280)
                .onExitCommand { isShowingTrustedDevices = false }
                .remoteAlerts()
            }
        #else
        Form { sections }
            .navigationTitle("Remote")
        #endif
    }

    @ViewBuilder private var sections: some View {
        @Bindable var remote = remote
        Section {
            Toggle(isOn: $remote.allowsRemoteControl) {
                Text("Allow remote control")
                Text("Other devices can find this device, pair with it and control its presentations.")
            }
        } footer: {
            #if os(macOS)
            Text("To control another device from this one, choose File ▸ Control Another Device.")
            #else
            Text("To control another device from this one, choose “Control Another Device…” in the document browser.")
            #endif
        }
        if remote.allowsRemoteControl, remote.isLocalNetworkDenied {
            #if os(macOS)
            Section {
                LabeledContent {
                    OpenLocalNetworkSettingsButton()
                } label: {
                    Text("Local Network Access Is Off")
                    localNetworkDeniedExplanation
                }
            }
            #else
            // Like in Settings: the button in a row of its own and the explanation below,
            // since beside the text it would leave too little room on an iPhone.
            Section {
                Label("Local Network Access Is Off", systemImage: LocalNetworkSettings.symbolName)
                OpenLocalNetworkSettingsButton()
            } footer: {
                localNetworkDeniedExplanation
            }
            #endif
        }
        Section {
            #if os(macOS)
            Button("Trusted Devices…") {
                isShowingTrustedDevices = true
            }
            #else
            NavigationLink("Trusted Devices") {
                TrustedDevicesList()
            }
            #endif
        }
    }
}

/// Two sentences as one text, so a form shows them as one description.
private var localNetworkDeniedExplanation: Text {
    Text("\(Text("Other devices can’t find this device without it.")) \(LocalNetworkSettings.instructions)")
}

/// The trusted devices (REM-03): list and remove, each after a confirmation.
struct TrustedDevicesList: View {
    @Environment(RemoteService.self) private var remote
    @State private var deviceToRemove: TrustedDevice?

    var body: some View {
        List {
            ForEach(remote.trustedDevices) { device in
                row(for: device)
            }
            .onDelete { offsets in
                deviceToRemove = offsets.first.map { remote.trustedDevices[$0] }
            }
        }
        .overlay {
            if remote.trustedDevices.isEmpty {
                ContentUnavailableView(
                    "No Trusted Devices",
                    systemImage: "lock.shield",
                    description: Text("Devices you pair with appear here.")
                )
            }
        }
        .navigationTitle("Trusted Devices")
        #if os(iOS)
        .toolbar {
            if !remote.trustedDevices.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                }
            }
        }
        #endif
        .queuedPresentation($deviceToRemove.isPresented) { view, isPresented in
            view.alert(
                Text("Remove “\(deviceToRemove?.deviceName ?? "")”?"),
                isPresented: isPresented,
                presenting: deviceToRemove
            ) { device in
                Button("Remove", role: .destructive) { remote.removeTrust(for: device.instanceID) }
                Button("Cancel", role: .cancel) {}
            } message: { device in
                Text("“\(device.deviceName)” has to be paired again before either device can control the other.")
            }
        }
    }

    private func row(for device: TrustedDevice) -> some View {
        LabeledContent {
            #if os(macOS)
            Button("Remove") { deviceToRemove = device }
                .accessibilityLabel(Text("Remove \(device.deviceName)"))
                .accessibilityInputLabels([Text("Remove"), Text("Remove \(device.deviceName)")])
            #endif
        } label: {
            Text(device.deviceName)
            Text("Paired \(device.pairedAt, format: .dateTime.day().month().year())")
        }
        .contextMenu {
            Button("Remove", systemImage: "trash", role: .destructive) { deviceToRemove = device }
        }
    }
}

extension View {
    /// The pairing code and pairing problem alerts of the remote (REM-02), and the purchase
    /// offer when this device is controlled without Pro (PRO-04).
    func remoteAlerts() -> some View {
        modifier(RemoteAlertsModifier())
    }
}

private struct RemoteAlertsModifier: ViewModifier {
    @Environment(RemoteService.self) private var remote
    @State private var id = UUID()
    @State private var codeIsGone = true

    private var showsAlerts: Bool { remote.showsAlerts(inView: id) }

    /// A problem waits for the pairing code to go. SwiftUI drops an alert that becomes
    /// presented while another one is up or in the update that takes it away, and then only
    /// shows it when something else updates the window (macOS).
    private var showsProblems: Bool { codeIsGone && remote.pairingRequests.isEmpty }

    func body(content: Content) -> some View {
        content
            .onAppear { remote.alertPresenterAppeared(id) }
            .onDisappear { remote.alertPresenterWentAway(id) }
            // Being controlled without Pro: the trial's start and end (PRO-04).
            .proOffer(reason: Binding(
                get: { showsAlerts ? remote.offer : nil },
                set: { remote.offer = $0 }
            ))
            .queuedPresentation(Binding(
                get: { showsAlerts && remote.pairingRequests.first != nil },
                set: { _ in }
            )) { view, isPresented in
                view.alert(
                    Text(remote.pairingRequests.first?.alertTitle ?? ""),
                    isPresented: isPresented,
                    presenting: remote.pairingRequests.first
                ) { request in
                    Button("Pair") { remote.confirm(request) }
                        .keyboardShortcut(.defaultAction)
                    Button("Cancel", role: .cancel) { remote.reject(request) }
                } message: { request in
                    Text(request.alertMessage)
                }
            }
            .queuedPresentation(Binding(
                get: { showsAlerts && showsProblems && remote.problem != nil },
                set: { if !$0 { remote.problem = nil } }
            )) { view, isPresented in
                view.alert(
                    Text(remote.problem?.alertTitle ?? ""),
                    isPresented: isPresented,
                    presenting: remote.problem
                ) { _ in
                    Button("OK") {}
                } message: { problem in
                    Text(problem.alertMessage)
                }
            }
            .task(id: remote.pairingRequests.isEmpty) {
                // In a later update than the one that takes the code away; `onChange` would
                // still run in that one.
                if remote.pairingRequests.isEmpty { await Task.yield() }
                codeIsGone = remote.pairingRequests.isEmpty
            }
    }
}
