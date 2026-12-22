import Foundation

/// The undo manager the editable drawing layer hands to the system as first responder in
/// draw mode: Edit ▸ Undo and Redo, ⌘Z / ⇧⌘Z and the iPad undo gestures (DRAW-08).
///
/// It keeps no actions of its own. Everything is answered from the history of `page`, the
/// slide the layer shows, in the drawings of `tools`. One stack of registered actions for the
/// whole document would undo strokes on slides the presenter does not see once slides
/// change in draw mode ("Save drawings", #238). It is also not the document's undo manager:
/// drawings are not part of the PDF, so drawing must not mark it edited.
final class DrawingUndoManager: UndoManager {
    private let tools: DrawingTools
    /// The slide the drawing layer shows; the layer keeps it current.
    var page = 0

    init(tools: DrawingTools) {
        self.tools = tools
        super.init()
    }

    override var canUndo: Bool { tools.drawings.canUndo(onPage: page) }
    override var canRedo: Bool { tools.drawings.canRedo(onPage: page) }

    override func undo() {
        tools.drawings.undo(onPage: page)
    }

    override func redo() {
        tools.drawings.redo(onPage: page)
    }

    override var undoActionName: String { tools.undoActionName(onPage: page) }
    override var redoActionName: String { tools.redoActionName(onPage: page) }

    // The system's titles ("Undo Drawing"), localized by Foundation.
    override var undoMenuItemTitle: String { undoMenuTitle(forUndoActionName: undoActionName) }
    override var redoMenuItemTitle: String { redoMenuTitle(forUndoActionName: redoActionName) }
}
