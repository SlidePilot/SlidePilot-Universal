import SlidePilotCore

/// Draw mode of one document (DRAW-01 to DRAW-08): the drawings in Core, which also hold the
/// undo history per page (ADR 0016), and the presenter's drawing tools that act on them.
final class DrawingModel {
    /// The drawings of all pages and the strokes in progress.
    let drawings: DocumentDrawings
    let tools: DrawingTools

    init() {
        drawings = DocumentDrawings()
        tools = DrawingTools(drawings)
    }

    var isActive: Bool { drawings.isDrawing }

    func start() {
        tools.start()
    }

    /// Leaves draw mode; the undo history ends with it (DRAW-08).
    func stop() {
        tools.stop()
    }

    /// Deletes all drawings and their undo history, when "Save drawings" is turned off
    /// (DRAW-06).
    func deleteAll() {
        drawings.deleteAll()
    }
}
