#if DEBUG
import Foundation
import SlidePilotCore
import SlidePilotRemoteProtocol
import SlidePilotRendering

/// Debug builds only, for the App Store screenshot of the remote (STORE-03): with
/// `-SlidePilotDemoRemote <path of a PDF>`, remote mode lists a trusted device named
/// `deviceName` that presents that PDF inside this app, on slide 3 with a 23-minute timer.
/// The real protocol runs over an in-memory connection; nothing goes over the network or into
/// the Keychain, and the app's own trust store is replaced by one in memory.
@MainActor
final class RemoteDemoHost {
    static let deviceName = "iPad Pro 13-inch (M5)"
    /// Fixed, so a reconnecting window finds the device again.
    static let instanceID = InstanceID(string: "5D3E0A1C-7B2F-4C9E-8A61-2F4B7C9D0E13")!

    /// The demo host of the launch arguments, if any. Its trust store and `appTrustStore`
    /// trust each other with one key.
    static func fromLaunchArguments(appIdentity: LocalIdentity, appTrustStore: InMemoryTrustStore) -> RemoteDemoHost? {
        guard let path = UserDefaults.standard.string(forKey: "SlidePilotDemoRemote"),
              let data = FileManager.default.contents(atPath: path),
              let document = try? PDFFileDocument(data: data) else { return nil }
        let info = document.info
        let title = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let presentation = PresentationSession(
            data: data, title: title, info: info, page: min(2, info.pageCount - 1),
            layoutStore: InMemoryPresenterLayoutStore(), companionStore: nil
        )
        presentation.timer.setTimer(seconds: 23 * 60)
        let host = RemoteDemoHost(presentation: presentation)
        let key = PairingKey(rawRepresentation: Data(repeating: 7, count: PairingKey.byteCount))!
        try? appTrustStore.trust(TrustedDevice(instanceID: instanceID, deviceName: deviceName, pairedAt: .now), key: key)
        try? host.trustStore.trust(
            TrustedDevice(instanceID: appIdentity.instanceID, deviceName: appIdentity.deviceName, pairedAt: .now), key: key
        )
        return host
    }

    /// The only controller, which draws like one of a real host (REM-08).
    private static let drawingSource = DrawingSource.remote(UUID())

    private let presentation: PresentationSession
    private let identity = LocalIdentity(instanceID: RemoteDemoHost.instanceID, deviceName: RemoteDemoHost.deviceName)
    private let trustStore = InMemoryTrustStore()
    /// The connection being served; the next one replaces it. The host lives as long as the
    /// app's `RemoteService`.
    private var serveTask: Task<Void, Never>?

    private init(presentation: PresentationSession) {
        self.presentation = presentation
    }

    var device: RemoteService.Device {
        RemoteService.Device(id: Self.instanceID, name: Self.deviceName, status: .trusted)
    }

    /// A controller session connected to this host; the host side starts serving it.
    func controllerSession(local: LocalIdentity, trustStore appTrustStore: any TrustStore) -> ControllerSession {
        // Trust the controller as it connects, in case its identity changed since launch.
        let key = PairingKey(rawRepresentation: Data(repeating: 7, count: PairingKey.byteCount))!
        try? trustStore.trust(TrustedDevice(instanceID: local.instanceID, deviceName: local.deviceName, pairedAt: .now), key: key)
        try? appTrustStore.trust(TrustedDevice(instanceID: Self.instanceID, deviceName: Self.deviceName, pairedAt: .now), key: key)
        let toHost = DemoChannel()
        let toController = DemoChannel()
        let hostSession = HostSession(
            local: identity, transport: DemoPipeEnd(inbox: toHost, outbox: toController), trustStore: trustStore
        )
        serveTask?.cancel()
        serveTask = Task { await serve(hostSession, closing: toController) }
        return ControllerSession(
            local: local, transport: DemoPipeEnd(inbox: toController, outbox: toHost), trustStore: appTrustStore
        )
    }

    private func serve(_ session: HostSession, closing outbox: DemoChannel) async {
        var state = RemoteHostState<Int>()
        let controller = 0
        _ = state.update([hosted])
        async let run: Void = { try? await session.run() }()
        for await event in session.events {
            switch event {
            case .pairingCode:
                // The demo device accepts at once; the controller confirms the code itself.
                try? await session.confirmPairingCode()
            case .verified:
                await carryOut(state.controllerVerified(controller, drawingSource: Self.drawingSource), over: session)
            case .message(let message):
                await carryOut(state.receive(message, from: controller), over: session)
                await carryOut(state.update([hosted]), over: session)
            default:
                break
            }
        }
        await outbox.close()
        await run
    }

    private var hosted: HostedPresentation {
        presentation.hostedPresentation(timerWarnings: .default)
    }

    private func carryOut(_ actions: [HostAction<Int>], over session: HostSession) async {
        for action in actions {
            switch action {
            case .send(let message, to: _):
                try? await session.send(message)
            case .sendImages(let request, to: _):
                guard let images = await RemoteSlideImages.render(
                    request, from: presentation.cache,
                    audience: presentation.audienceRegion, notes: presentation.splitNotesRegion
                ) else { continue }
                try? await session.send(.slideImages(images))
            case .sendTime(let timer, warnings: let warnings, of: let id, to: _):
                try? await session.send(.time(id, RemoteTime(timer, warnings: warnings, at: Date())))
            case .perform(let command, on: _):
                presentation.perform(command)
            case .performDrawing(let command, from: _, on: _):
                presentation.drawing.drawings.perform(command, from: Self.drawingSource)
            }
        }
    }
}

/// One direction of the in-memory connection.
private actor DemoChannel {
    private var buffer: [Data] = []
    private var isClosed = false
    private var waiter: CheckedContinuation<Data?, Never>?

    func push(_ bytes: Data) {
        guard !isClosed else { return }
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: bytes)
        } else {
            buffer.append(bytes)
        }
    }

    func close() {
        isClosed = true
        waiter?.resume(returning: nil)
        waiter = nil
    }

    func pop() async -> Data? {
        if !buffer.isEmpty { return buffer.removeFirst() }
        if isClosed { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter = $0 }
        } onCancel: {
            Task { await self.close() }
        }
    }
}

/// One end of the in-memory connection.
private nonisolated struct DemoPipeEnd: RemoteTransport {
    let inbox: DemoChannel
    let outbox: DemoChannel

    func send(_ bytes: Data) async throws { await outbox.push(bytes) }
    /// When this end's input closes (its reader was cancelled or the peer left), close the
    /// output too, so the other side ends as with a dropped socket.
    func receive() async throws -> Data? {
        guard let bytes = await inbox.pop() else {
            await outbox.close()
            return nil
        }
        return bytes
    }
}
#endif
