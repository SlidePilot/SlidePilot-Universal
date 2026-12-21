#if DEBUG
import Foundation
import SlidePilotCore
import SlidePilotRemoteProtocol

/// Debug builds only, until the remote can draw itself (#406): with
/// `-SlidePilotTestRemoteDrawing <seconds>`, remote mode announces vector drawings and, once a
/// host sends its drawing, turns its draw mode on and draws one magenta wave across the slide
/// that takes that long. It stays in draw mode afterwards. The slide shows no drawing meanwhile.
///
/// This checks the host side through the real connection. The setting is only read from the
/// launch arguments, so it never stays on.
@MainActor
final class RemoteTestDrawing {
    static let features = ControllerFeatures(vectorDrawings: true)

    static var isEnabled: Bool { duration > 0 }

    private static let duration = UserDefaults.standard
        .volatileDomain(forName: UserDefaults.argumentDomain)["SlidePilotTestRemoteDrawing"]
        .flatMap { Double("\($0)") } ?? 0
    /// The points of the wave; at 50 a second a finger sends about as many.
    private static let pointsPerSecond = 50.0

    private var task: Task<Void, Never>?

    isolated deinit {
        task?.cancel()
    }

    /// Draws once the host offers it, and again after a new selection or connection.
    func stateChanged(_ state: RemoteControllerState, draw: @escaping @MainActor (RemoteDrawingCommand) -> Void) {
        guard Self.isEnabled, state.canDraw, let page = state.status?.slideIndex else {
            task?.cancel()
            task = nil
            return
        }
        guard task == nil else { return }
        task = Task {
            draw(.startDrawing)
            let count = max(Int(Self.duration * Self.pointsPerSecond), 2)
            draw(.beginStroke(page: page, points: [Self.point(0)], color: .magenta))
            for index in 1..<count {
                try? await Task.sleep(for: .seconds(1 / Self.pointsPerSecond))
                guard !Task.isCancelled else { return }
                draw(.extendStroke(points: [Self.point(Double(index) / Double(count))]))
            }
            draw(.endStroke(points: [Self.point(1)]))
        }
    }

    private static func point(_ progress: Double) -> RelativePoint {
        RelativePoint(x: 0.1 + 0.8 * progress, y: 0.5 + 0.2 * sin(progress * 6 * .pi))
    }
}
#endif
