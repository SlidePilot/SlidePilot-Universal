import SlidePilotCore

extension DocumentDrawings {
    /// Applies a command of a verified controller that draws as `source` (REM-08, ADR 0024).
    /// Commands for a page act on the page they name, which need not be the current slide.
    public func perform(_ command: RemoteDrawingCommand, from source: DrawingSource) {
        switch command {
        case .startDrawing: startDrawing(source: source)
        case .stopDrawing: stopDrawing(source: source)
        case .beginStroke(let page, let points, let color):
            beginLiveStroke(onPage: page, at: points, color: color, source: source)
        case .extendStroke(let points): extendLiveStroke(with: points, source: source)
        case .endStroke(let points):
            extendLiveStroke(with: points, source: source)
            commitLiveStroke(source: source)
        case .cancelStroke: cancelLiveStroke(source: source)
        case .clear(let page): clear(page: page)
        case .setBackground(let background, let page): setBackground(background, onPage: page)
        case .undo(let page): undo(onPage: page)
        case .redo(let page): redo(onPage: page)
        }
    }
}

extension HostedDrawingHistory {
    /// What undo and redo would act on for `page` (DRAW-08).
    @MainActor
    public init(of drawings: DocumentDrawings, page: Int) {
        self.init(undo: drawings.undoChange(onPage: page), redo: drawings.redoChange(onPage: page))
    }
}
