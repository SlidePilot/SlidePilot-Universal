import Foundation
import Network
import Observation
import SlidePilotCore
import SlidePilotRemoteProtocol

/// The remote host and pairing state of this instance (REM-02, REM-03, REM-06).
///
/// Every instance advertises itself while remote control is allowed and accepts
/// connections from controllers; only paired devices get past the handshake (ADR 0017).
/// Pairing starts in remote mode (REM-07, `RemoteControl`) on the controlling device and
/// creates trust in both directions (ADR 0015); it uses the nearby devices and controller
/// sessions of this service.
///
/// Verified controllers get the open presentations and their slides and may control them
/// (REM-04, REM-05); `RemoteHostState` decides what to send and which commands to apply.
/// The protocol and socket I/O run in `RemoteSession` actors; this class keeps the state
/// the UI shows and carries out the host state's actions.
///
/// Without Pro, being controlled is a 5-minute trial per controller (PRO-04): `hostTrials`
/// decides which connection continues a trial and which one must close.
@MainActor
@Observable
final class RemoteService {
    /// A nearby device that remote mode can control.
    struct Device: Identifiable, Hashable {
        enum Status: Hashable {
            /// Not paired.
            case available
            /// Paired.
            case trusted
        }

        let id: InstanceID
        let name: String
        let status: Status
    }

    /// A pairing code waiting for the local user's answer.
    struct PairingRequest: Identifiable {
        let id = UUID()
        let deviceName: String
        /// Six digits, as the protocol derives them.
        let code: String
        fileprivate let session: SessionToken
        fileprivate let confirm: @Sendable () async throws -> Void
        fileprivate let reject: @Sendable () async -> Void

        /// "123 456", easier to compare at a glance.
        var formattedCode: String {
            guard code.count == 6 else { return code }
            return "\(code.prefix(3)) \(code.suffix(3))"
        }
    }

    /// Why a pairing did not work, for an alert.
    struct Problem: Identifiable {
        enum Kind {
            case declined, incompatibleVersion(peerNeedsUpdate: Bool), notVerified, unreachable
        }

        let id = UUID()
        let deviceName: String
        let kind: Kind
    }

    /// What the fallback shows while no view shows the alerts.
    enum FallbackAlert: Identifiable {
        case pairing(PairingRequest)
        case problem(Problem)

        var id: UUID {
            switch self {
            case .pairing(let request): request.id
            case .problem(let problem): problem.id
            }
        }
    }

    fileprivate typealias SessionToken = UUID

    /// What goes to one controller, in order.
    private enum Delivery {
        case message(HostMessage)
        /// `sequence` tells a request from an equal one queued later.
        case images(SlideImageRequest, sequence: Int)
        /// Measured when it is sent (TIME-07).
        case time(PresentationTimer, warnings: TimerWarningThresholds, of: PresentationID)
    }

    let identity: LocalIdentity
    private let settings: AppSettings
    private let trustStore: any TrustStore
    /// The open documents, which verified controllers see and control.
    private let registry: SessionRegistry

    private(set) var trustedDevices: [TrustedDevice] = []
    private(set) var pairingRequests: [PairingRequest] = []
    var problem: Problem?
    /// The purchase offer that `remoteAlerts()` shows when a controller's trial on this
    /// device ends (PRO-04). Its start shows none: the presenter's trial hint says it.
    var offer: ProOfferReason?
    /// The start offer of this launch for remote mode windows (PRO-04), shared by all of them.
    let controllerStartOffers = TrialStartOffers()

    /// The system keeps this app off the local network, because the user declined the
    /// permission or turned it off: no device is found and none finds this one (REM-02).
    var isLocalNetworkDenied: Bool { localNetworkAccess.isDenied }
    private var localNetworkAccess = LocalNetworkAccessTracker()
    /// Longer than the system takes to deny a browser or listener that just became ready.
    private static let localNetworkRecoveryDelay = Duration.seconds(1)

    /// Hosts found by the browsers of the open remote mode windows.
    private var nearbyHosts: [NearbyHost] = []
    /// Controllers verified on this host, by session.
    private var connectedControllers: [SessionToken: PeerIdentity] = [:]
    /// All host sessions, verified or not, by session.
    @ObservationIgnored private var hostSessions: [SessionToken: HostSession] = [:]
    /// The visible views that show the pairing alerts (`remoteAlerts()`); the one that
    /// appeared last shows them, and `fallbackAlerts` while there is none. Pairing requests
    /// are only accepted while one of them can show the code, so it never waits unseen (REM-02).
    private var alertPresenters = RemoteAlertPresenters<UUID>()
    /// Shows the alerts in a system alert while no view does: over the document browser
    /// (iPad, iPhone) and on a Mac without a window. `nil` only where no app runs (tests).
    @ObservationIgnored var fallbackAlerts: RemoteFallbackAlertPresenter?
    /// Running `browse()` calls; the nearby hosts are kept while there is one.
    @ObservationIgnored private var browsers = 0
    @ObservationIgnored private var listenerTask: Task<Void, Never>?
    @ObservationIgnored private var stoppingListenerTask: Task<Void, Never>?
    /// What verified controllers were sent and selected (REM-04 to REM-06).
    @ObservationIgnored private var hostState = RemoteHostState<SessionToken>()
    /// The ordered queue of each host session.
    @ObservationIgnored private var deliveries: [SessionToken: AsyncStream<Delivery>.Continuation] = [:]
    /// The newest images each controller needs; older requests still queued are skipped.
    @ObservationIgnored private var latestImages: [SessionToken: Int] = [:]
    @ObservationIgnored private var nextImageSequence = 0
    /// Watches the open presentations for changes the controllers need.
    @ObservationIgnored private var contentTask: Task<Void, Never>?
    /// The trial of each controller, by device (PRO-04).
    @ObservationIgnored private let hostTrials: RemoteTrials<InstanceID>
    /// Applies the Pro status to the trials and ends them in time.
    @ObservationIgnored private var trialTask: Task<Void, Never>?
    /// Controllers whose trial ended while they were away; their next attempt shows the end.
    @ObservationIgnored private var unannouncedTrialEnds: Set<InstanceID> = []
    #if DEBUG
    /// The demo device of the App Store screenshots (STORE-03), from the launch arguments.
    @ObservationIgnored var demoHost: RemoteDemoHost?
    /// Debug builds only: with `-SlidePilotLocalNetworkDenied YES` the hints for a denied
    /// local network access show, for the simulator, which never denies it.
    private static var showsLocalNetworkDenied: Bool {
        UserDefaults.standard.bool(forKey: "SlidePilotLocalNetworkDenied")
    }
    #endif

    init(settings: AppSettings, identity: LocalIdentity, trustStore: any TrustStore, registry: SessionRegistry, pro: ProStore) {
        hostTrials = RemoteTrials(reconnects: .within(RemoteTrialBook<InstanceID>.hostReconnectGap), status: pro.status)
        self.settings = settings
        self.identity = identity
        self.trustStore = trustStore
        self.registry = registry
        trustedDevices = trustStore.devices()
        #if DEBUG
        localNetworkAccess = LocalNetworkAccessTracker(isDenied: Self.showsLocalNetworkDenied)
        #endif
        updateHosting()
        contentTask = Task { [weak self, registry, settings] in
            let presentations = Observations {
                let warnings = settings.timerWarnings
                return registry.sessions.map { $0.hostedPresentation(timerWarnings: warnings) }
            }
            for await presentations in presentations {
                do {
                    // Not kept alive while the loop waits.
                    guard let self else { return }
                    carryOut(hostState.update(presentations))
                }
                // A pinch or zoom animation changes the zoom with every frame. Waiting a
                // moment limits the updates to about 20 a second; `Observations` then
                // yields the newest state, so the last value is always sent.
                try? await Task.sleep(for: Self.contentUpdateInterval)
            }
        }
        trialTask = Task { [weak self, hostTrials] in
            async let enforced: Void = hostTrials.run { ended in self?.hostTrialsEnded(ended) }
            for await status in Observations({ pro.status }) {
                hostTrials.statusChanged(status)
            }
            await enforced
        }
    }

    /// The shortest time between two updates of the controllers.
    private static let contentUpdateInterval = Duration.milliseconds(50)

    isolated deinit {
        contentTask?.cancel()
        trialTask?.cancel()
        listenerTask?.cancel()
    }

    /// Other devices may find this one and control it once paired.
    var allowsRemoteControl: Bool {
        get { settings.allowsRemoteControl }
        set {
            settings.allowsRemoteControl = newValue
            updateHosting()
        }
    }

    // MARK: - Pairing alerts

    /// A view that shows the pairing alerts appeared; it shows them from now on.
    func alertPresenterAppeared(_ id: UUID) {
        alertPresenters.viewAppeared(id)
    }

    /// A view that showed the pairing alerts went away.
    func alertPresenterWentAway(_ id: UUID) {
        alertPresenters.viewWentAway(id)
        // When one view replaces another, the old one may go before the new one appears;
        // only reject the codes if nobody can show them by the next turn.
        Task { [weak self] in
            guard let self, !canShowAlerts else { return }
            rejectPendingHostRequests()
        }
    }

    /// Whether the view with this ID shows the alerts: only the one that appeared last, so
    /// a code shows once. Views shown over others (sheets, remote mode) appear after them.
    func showsAlerts(inView id: UUID) -> Bool {
        alertPresenters.views.last == id
    }

    /// The alert the fallback shows: the first pairing code, then a pairing problem, while
    /// no view shows them.
    var fallbackAlert: FallbackAlert? {
        guard alertPresenters.views.isEmpty else { return nil }
        if let request = pairingRequests.first { return .pairing(request) }
        return problem.map { .problem($0) }
    }

    /// The fallback could not show this alert (e.g. the app left the foreground): nobody
    /// can answer the code, and a problem must not come up later out of context.
    func dropFallbackAlert(_ alert: FallbackAlert) {
        switch alert {
        case .pairing(let request): reject(request)
        case .problem(let shown): if problem?.id == shown.id { problem = nil }
        }
    }

    /// Whether a view or the fallback can show a pairing code now.
    private var canShowAlerts: Bool {
        alertPresenters.presenter(fallbackIsAvailable: fallbackAlerts?.canPresent ?? false) != nil
    }

    // MARK: - Browsing

    /// Browses for nearby devices while a remote mode window is visible. Runs until the
    /// calling task is cancelled.
    func browse() async {
        browsers += 1
        defer {
            browsers -= 1
            if browsers == 0 {
                nearbyHosts = []
                forgetLocalNetworkAccessIfIdle()
            }
        }
        #if DEBUG
        // Like the real denial: nothing is found, until the window closes.
        while Self.showsLocalNetworkDenied, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
        }
        #endif
        while !Task.isCancelled {
            try? await RemoteNetwork.browse(excluding: identity.instanceID) { [weak self] access in
                self?.localNetworkAccessChanged(access)
            } onChange: { @MainActor [weak self] hosts in
                self?.nearbyHosts = hosts
            }
            // Browsing failed (e.g. no network, no local network access); try again shortly.
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func localNetworkAccessChanged(_ access: LocalNetworkAccess) {
        #if DEBUG
        if Self.showsLocalNetworkDenied { return }
        #endif
        guard let recovery = localNetworkAccess.report(access) else { return }
        // Only a browser or listener that keeps working takes the hint away; a later
        // report makes this recovery stale.
        Task { [weak self] in
            try? await Task.sleep(for: Self.localNetworkRecoveryDelay)
            self?.localNetworkAccess.confirm(recovery)
        }
    }

    /// Nothing browses or advertises any more: the next attempt finds out anew, so a hint
    /// never shows from a state the user changed in the meantime.
    private func forgetLocalNetworkAccessIfIdle() {
        #if DEBUG
        if Self.showsLocalNetworkDenied { return }
        #endif
        if browsers == 0, listenerTask == nil {
            localNetworkAccess.reset()
        }
    }

    /// Forgets a trusted device (REM-03). A connected controller is told and disconnected.
    func removeTrust(for id: InstanceID) {
        try? trustStore.removeTrust(for: id)
        for (token, peer) in connectedControllers where peer.instanceID == id {
            // No more content or commands, also for messages already received (REM-06).
            endHosting(token)
            if let session = hostSessions[token] {
                Task { try? await session.removeTrustAndClose() }
            }
        }
        trustedDevices = trustStore.devices()
    }

    func confirm(_ request: PairingRequest) {
        pairingRequests.removeAll { $0.id == request.id }
        Task { try? await request.confirm() }
    }

    func reject(_ request: PairingRequest) {
        pairingRequests.removeAll { $0.id == request.id }
        Task { await request.reject() }
    }

    // MARK: - Host

    private func updateHosting() {
        if settings.allowsRemoteControl {
            guard listenerTask == nil else { return }
            let previous = stoppingListenerTask
            listenerTask = Task { [weak self, identity] in
                // Never advertise twice: wait until the previous listener is gone.
                await previous?.value
                while !Task.isCancelled {
                    // Controllers could not reach this device until now; that pause is no
                    // sign that the user connects again (PRO-04).
                    self?.hostTrials.becameReachable()
                    try? await RemoteNetwork.listen(as: identity) { access in
                        self?.localNetworkAccessChanged(access)
                    } handler: { @MainActor connection in
                        await self?.serveController(over: connection)
                    }
                    // The listener failed, e.g. while the app was in the background (iPad)
                    // or without local network access; advertise again shortly.
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        } else {
            // Cancelling the listener ends every host session with it.
            listenerTask?.cancel()
            stoppingListenerTask = listenerTask
            listenerTask = nil
            forgetLocalNetworkAccessIfIdle()
        }
    }

    private func serveController(over connection: NetworkConnection<TCP>) async {
        let token = SessionToken()
        let session = HostSession(local: identity, transport: NetworkTransport(connection: connection), trustStore: trustStore)
        hostSessions[token] = session
        let (queue, queueContinuation) = AsyncStream<Delivery>.makeStream()
        deliveries[token] = queueContinuation
        defer {
            hostSessions[token] = nil
            connectedControllers[token] = nil
            pairingRequests.removeAll { $0.session == token }
            endHosting(token)
            deliveries[token] = nil
            queueContinuation.finish()
        }

        async let result = Self.run(session)
        async let delivered: Void = deliver(queue, over: session, token: token)
        var peer: PeerIdentity?
        var hasShownCode = false
        /// The controller whose trial this connection counts for.
        var admittedController: InstanceID?
        defer {
            if let admittedController { hostTrials.connectionClosed(by: admittedController) }
        }
        for await event in session.events {
            switch event {
            case .peerIdentified(let identified):
                peer = identified
            case .pairingCode(let code):
                guard canShowAlerts, let peer else {
                    await session.rejectPairingCode()
                    continue
                }
                hasShownCode = true
                pairingRequests.append(PairingRequest(
                    deviceName: peer.deviceName,
                    code: code,
                    session: token,
                    confirm: { try await session.confirmPairingCode() },
                    reject: { await session.rejectPairingCode() }
                ))
            case .paired:
                trustedDevices = trustStore.devices()
            case .verified(let verified):
                // Trust may have been removed while this event waited (REM-03, REM-06).
                guard trustStore.key(for: verified.instanceID) != nil else {
                    await session.close()
                    continue
                }
                switch hostTrials.connectionOpened(by: verified.instanceID) {
                case .refused:
                    // Its trial ended; the controller's retries must not start a new one.
                    if unannouncedTrialEnds.remove(verified.instanceID) != nil {
                        offer = .trialEnded(.remoteControl)
                    }
                    await session.close()
                    continue
                case .newTrial:
                    // No start offer here: it would interrupt the presenter mid-talk, and the
                    // presenter's trial hint already says remote is limited (#385).
                    unannouncedTrialEnds.remove(verified.instanceID)
                case .continued, .unlimited:
                    break
                }
                admittedController = verified.instanceID
                connectedControllers[token] = verified
                carryOut(hostState.controllerVerified(token))
            case .message(let message):
                // The session only passes on messages of a verified controller (REM-06),
                // and the host state ignores controllers it was not told are verified.
                carryOut(hostState.receive(message, from: token))
            case .pairingRequiredByPeer, .trustRemovedByPeer:
                break
            }
        }
        // Nothing queued is rendered or sent for a closed connection.
        endHosting(token)
        queueContinuation.finish()
        await delivered
        let error = await result
        if hasShownCode, let peer, case .pairingRejectedByPeer? = error as? RemoteProtocolError {
            problem = Problem(deviceName: peer.deviceName, kind: .declined)
        }
    }

    /// Queues the host state's messages and applies the controllers' commands.
    private func carryOut(_ actions: [HostAction<SessionToken>]) {
        for action in actions {
            switch action {
            case .send(let message, to: let token):
                deliveries[token]?.yield(.message(message))
            case .sendImages(let request, to: let token):
                nextImageSequence += 1
                latestImages[token] = nextImageSequence
                deliveries[token]?.yield(.images(request, sequence: nextImageSequence))
            case .sendTime(let timer, warnings: let warnings, of: let id, to: let token):
                deliveries[token]?.yield(.time(timer, warnings: warnings, of: id))
            case .perform(let command, on: let id):
                registry.session(for: id.rawValue)?.perform(command)
            case .performDrawing:
                // Not offered yet (#403): controllers are verified without a drawing source.
                break
            }
        }
    }

    /// Stops content and commands for a controller and hides the pointer it left.
    private func endHosting(_ token: SessionToken) {
        latestImages[token] = nil
        carryOut(hostState.controllerLeft(token))
    }

    /// Closes the connections of controllers whose trial ended and shows the offer (PRO-04).
    private func hostTrialsEnded(_ ended: [InstanceID]) {
        let tokens = connectedControllers.filter { ended.contains($0.value.instanceID) }.map(\.key)
        // A controller that is away when its trial ends learns it when it comes back.
        let connected = Set(tokens.compactMap { connectedControllers[$0]?.instanceID })
        unannouncedTrialEnds.formUnion(ended.filter { !connected.contains($0) })
        guard !tokens.isEmpty else { return }
        for token in tokens {
            // No more content or commands, also for messages already received.
            endHosting(token)
            connectedControllers[token] = nil
            if let session = hostSessions[token] {
                Task { await session.close() }
            }
        }
        offer = .trialEnded(.remoteControl)
    }

    /// Sends one controller's queue in order. Images are rendered here, so a status never
    /// overtakes the images queued before it; images that a newer request replaced while
    /// they waited are skipped.
    private func deliver(_ queue: AsyncStream<Delivery>, over session: HostSession, token: SessionToken) async {
        for await delivery in queue {
            switch delivery {
            case .message(let message):
                try? await session.send(message)
            case .time(let timer, warnings: let warnings, of: let id):
                try? await session.send(.time(id, RemoteTime(timer, warnings: warnings, at: Date())))
            case .images(let request, let sequence):
                guard latestImages[token] == sequence,
                      let presentation = registry.session(for: request.presentationID.rawValue),
                      let images = await RemoteSlideImages.render(
                          request, from: presentation.cache,
                          audience: presentation.audienceRegion, notes: presentation.splitNotesRegion
                      ),
                      latestImages[token] == sequence
                else { continue }
                try? await session.send(.slideImages(images))
            }
        }
    }

    /// Once neither a view nor the fallback shows the alerts, nobody can answer a code any more.
    private func rejectPendingHostRequests() {
        for request in pairingRequests where hostSessions[request.session] != nil {
            reject(request)
        }
    }

    // MARK: - Controller

    /// Nearby devices this instance can control in remote mode (REM-07), sorted by name.
    /// Never this instance itself.
    var controllableDevices: [Device] {
        #if DEBUG
        // The store screenshots list only the demo device, not simulators nearby.
        if let demoHost { return [demoHost.device] }
        #endif
        let trusted = Set(trustedDevices.map(\.instanceID))
        var seen = Set<InstanceID>()
        return nearbyHosts
            .filter { seen.insert($0.instanceID).inserted }
            .map { Device(id: $0.instanceID, name: $0.name, status: trusted.contains($0.instanceID) ? .trusted : .available) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// A new controller session to a nearby device, or `nil` if it is not nearby. The
    /// caller runs it.
    func controllerSession(to id: InstanceID) -> ControllerSession? {
        #if DEBUG
        if let demoHost, id == RemoteDemoHost.instanceID {
            return demoHost.controllerSession(local: identity, trustStore: trustStore)
        }
        #endif
        guard let host = nearbyHosts.first(where: { $0.instanceID == id }) else { return nil }
        let connection = RemoteNetwork.connection(to: host)
        return ControllerSession(local: identity, transport: NetworkTransport(connection: connection), trustStore: trustStore)
    }

    /// Shows a pairing code of a controller session in remote mode; `owner` removes it again.
    func showPairingCode(_ code: String, deviceName: String, session: ControllerSession, owner: UUID) {
        pairingRequests.append(PairingRequest(
            deviceName: deviceName,
            code: code,
            session: owner,
            confirm: { try await session.confirmPairingCode() },
            reject: { await session.rejectPairingCode() }
        ))
    }

    /// Removes the pairing codes `owner` showed, e.g. when its session ended.
    func removePairingCodes(of owner: UUID) {
        pairingRequests.removeAll { $0.session == owner }
    }

    /// Reads the trusted devices again after a controller session paired or lost trust.
    func trustDidChange() {
        trustedDevices = trustStore.devices()
    }

    /// Shows the alert for an error that ended a connection the user started; returns
    /// whether there was one to show.
    @discardableResult
    func reportProblem(_ error: any Error, deviceName: String) -> Bool {
        guard let kind = Self.problemKind(for: error) else { return false }
        problem = Problem(deviceName: deviceName, kind: kind)
        return true
    }

    private static func problemKind(for error: any Error) -> Problem.Kind? {
        switch error as? RemoteProtocolError {
        case .pairingRejected?, .connectedToSelf?:
            nil
        case .pairingRejectedByPeer?:
            .declined
        case .incompatibleVersion(let mismatch)?:
            .incompatibleVersion(peerNeedsUpdate: mismatch.peerNeedsUpdate)
        case .commitmentMismatch?, .authenticationFailed?:
            .notVerified
        default:
            .unreachable
        }
    }

    /// Runs a session and returns the error that ended it, if any.
    private nonisolated static func run<O, I>(_ session: RemoteSession<O, I>) async -> (any Error)? {
        do {
            try await session.run()
            return nil
        } catch {
            return error
        }
    }
}
