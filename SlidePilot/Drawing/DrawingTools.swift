import Foundation
import Observation
import SlidePilotCore

/// What the drawing toolbar items, menu commands and input layers of one window share: the
/// drawings they act on and the state of the controls (DRAW-01 to DRAW-11). The presenter's
/// act on the document (`DrawingModel`), the remote's send each call to the host
/// (`RemoteControl`, REM-08).
///
/// Every undo entry point names the slide that is shown, so undo can never change another
/// slide: the toolbar buttons pass the current page, and the editable drawing layer gives the
/// system a `DrawingUndoManager` for the page it shows.
@Observable
final class DrawingTools {
    @ObservationIgnored let drawings: any DrawingControlling

    /// Whether the color popover is shown; also opened by the Apple Pencil (DRAW-11).
    var isColorPaletteShown = false

    /// How much larger than the tool width PencilKit makes the points of a stroke, measured
    /// from the first drawn stroke. Kept here because rotating the iPad can recreate the canvas.
    @ObservationIgnored var pencilKitPointPadding: Double?

    init(_ drawings: any DrawingControlling) {
        self.drawings = drawings
    }

    var isActive: Bool { drawings.isDrawing }

    // MARK: - Draw mode

    func start() {
        // Draw mode can end without `stop()`, e.g. with the remote's connection.
        isColorPaletteShown = false
        drawings.startDrawing()
    }

    /// Leaves draw mode.
    func stop() {
        isColorPaletteShown = false
        drawings.stopDrawing()
    }

    // MARK: - Undo (DRAW-08)

    /// The name of the step Undo would take back on `page`, for "Undo Drawing" in the Edit
    /// menu; empty when there is none.
    func undoActionName(onPage page: Int) -> String {
        drawings.undoChange(onPage: page).map(Self.actionName) ?? ""
    }

    func redoActionName(onPage page: Int) -> String {
        drawings.redoChange(onPage: page).map(Self.actionName) ?? ""
    }

    private static func actionName(of change: DrawingChange) -> String {
        switch change {
        case .stroke: String(localized: "Drawing")
        case .clear: String(localized: "Clear Drawing")
        case .background: String(localized: "White Canvas")
        }
    }
}

/// Draw and its tools for the slide a window shows, for the toolbar and the Tools menu.
struct DrawingCommands {
    let tools: DrawingTools
    /// The slide they act on. Read when needed, so only the views that show something of the
    /// slide follow its changes.
    let page: () -> Int
    /// Turns draw mode on or off (DRAW-01).
    let toggle: () -> Void
}

extension PresentationSession {
    var drawingCommands: DrawingCommands {
        DrawingCommands(tools: drawing.tools, page: { self.currentPage }, toggle: toggleDrawing)
    }
}
