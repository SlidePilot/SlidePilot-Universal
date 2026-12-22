import SlidePilotCore

// The drawing on the wire (ADR 0024). New in 2.3; older peers skip these messages.

/// Points of a stroke, encoded as interleaved integers `x0, y0, x1, y1, …` in 1/100 000 of
/// the page, the precision of the companion format (`CompanionDrawings`).
///
/// A stroke may leave the slide and come back, so points outside the page are kept like in
/// the host's own drawing; the views clip them. What a peer sends is checked in
/// `relativePoints`, not while decoding, so the host can still settle a malformed stroke.
public struct RemotePoints: Codable, Sendable, Equatable {
    static let scale = 100_000.0
    /// How far outside the page a point may lie, in pages. A long drag out of a small slide
    /// stays below it; anything beyond is no drawing.
    static let maximumDistance = 20.0

    private static let validValues = Int(-maximumDistance * scale)...Int((1 + maximumDistance) * scale)

    let values: [Int]

    /// Points further outside than a peer accepts are moved to that limit; points without a
    /// position are left out.
    public init(_ points: [RelativePoint]) {
        var values: [Int] = []
        values.reserveCapacity(points.count * 2)
        for point in points where point.x.isFinite && point.y.isFinite {
            values.append(Self.wireValue(point.x))
            values.append(Self.wireValue(point.y))
        }
        self.values = values
    }

    public init(from decoder: any Decoder) throws {
        values = try decoder.singleValueContainer().decode([Int].self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(values)
    }

    /// `nil` if the points are malformed: an odd count or a value far outside the page.
    public var relativePoints: [RelativePoint]? {
        guard values.count.isMultiple(of: 2), values.allSatisfy(Self.validValues.contains) else { return nil }
        return stride(from: 0, to: values.count, by: 2).map {
            RelativePoint(x: Double(values[$0]) / Self.scale, y: Double(values[$0 + 1]) / Self.scale)
        }
    }

    /// Limited before the conversion to `Int`, which would trap on a huge value.
    static func wireValue(_ value: Double) -> Int {
        Int((min(max(value, -maximumDistance), 1 + maximumDistance) * scale).rounded())
    }
}

/// A stroke color, encoded as sRGB `[red, green, blue, alpha]`, 0…1; alpha is 1 when missing.
/// A fully transparent color stands for the highlighter (#300, `DrawingStroke.storedColor`),
/// so the messages need no field for the tool.
public struct RemoteColor: Codable, Sendable, Equatable {
    /// Four digits, like the companion format, keep the message small.
    private static let scale = 10_000.0

    let components: [Double]

    public init(_ color: StrokeColor) {
        components = [color.red, color.green, color.blue, color.alpha].map {
            (Self.limited($0) * Self.scale).rounded() / Self.scale
        }
    }

    public init(from decoder: any Decoder) throws {
        components = try decoder.singleValueContainer().decode([Double].self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(components)
    }

    /// `nil` if there are not three or four components.
    public var strokeColor: StrokeColor? {
        guard components.count == 3 || components.count == 4 else { return nil }
        let limited = components.map(Self.limited)
        return StrokeColor(red: limited[0], green: limited[1], blue: limited[2], alpha: limited.count == 4 ? limited[3] : 1)
    }

    private static func limited(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }
}

/// The canvas below the strokes (DRAW-04).
public enum RemoteCanvas: String, Codable, Sendable {
    case transparent, white

    /// A canvas added by a newer peer throws `UnknownWireValue`; the message is skipped
    /// (ADR 0017).
    public init(from decoder: any Decoder) throws {
        self = try UnknownWireValue.decode(Self.self, from: decoder)
    }

    public init(_ background: CanvasBackground) {
        self = switch background {
        case .transparent: .transparent
        case .white: .white
        }
    }

    public var background: CanvasBackground {
        switch self {
        case .transparent: .transparent
        case .white: .white
        }
    }
}

/// The change that undo or redo would act on (DRAW-08), for the buttons and their names.
public enum RemoteDrawingChange: String, Codable, Sendable {
    case stroke, clear, background

    /// A change added by a newer host reads as `stroke`, so the undo buttons still work.
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .stroke
    }

    public init(_ change: DrawingChange) {
        self = switch change {
        case .stroke: .stroke
        case .clear: .clear
        case .background: .background
        }
    }

    public var drawingChange: DrawingChange {
        switch self {
        case .stroke: .stroke
        case .clear: .clear
        case .background: .background
        }
    }
}

/// A finished stroke.
public struct RemoteStroke: Codable, Sendable, Equatable {
    public let color: RemoteColor
    public let points: RemotePoints

    public init(_ stroke: DrawingStroke) {
        color = RemoteColor(stroke.storedColor)
        points = RemotePoints(stroke.points)
    }

    /// `nil` if the color or the points are malformed.
    public var drawingStroke: DrawingStroke? {
        guard let color = color.strokeColor, let points = points.relativePoints else { return nil }
        return DrawingStroke(storedColor: color, points: points, toolName: nil)
    }
}

/// A stroke in progress of another device.
public struct RemoteLiveStroke: Codable, Sendable, Equatable {
    /// Zero-based index of the page.
    public let page: Int
    public let color: RemoteColor
    public let points: RemotePoints

    public init(_ liveStroke: LiveStroke) {
        page = liveStroke.page
        color = RemoteColor(liveStroke.stroke.storedColor)
        points = RemotePoints(liveStroke.stroke.points)
    }

    /// `nil` if the color or the points are malformed.
    public var liveStroke: LiveStroke? {
        guard let color = color.strokeColor, let points = points.relativePoints else { return nil }
        return LiveStroke(page: page, stroke: DrawingStroke(storedColor: color, points: points, toolName: nil))
    }
}

/// The start of a controller's stroke.
public struct RemoteStrokeStart: Codable, Sendable, Equatable {
    /// Chosen by the controller, increasing for as long as it is connected.
    public let id: UInt32
    /// Zero-based index of the page.
    public let page: Int
    public let color: RemoteColor
    public let points: RemotePoints

    public init(id: UInt32, page: Int, ink: DrawingInk, points: [RelativePoint]) {
        self.id = id
        self.page = page
        self.color = RemoteColor(ink.storedColor)
        self.points = RemotePoints(points)
    }
}

/// The part of the page the slide images show, in 1/100 000 of the page: the audience half
/// with split notes (NOTES-02). Drawings are stored per page, so the controller needs it to
/// place them on the slide.
public struct RemoteSection: Codable, Sendable, Equatable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    /// `nil` for the full page, which is not sent.
    public init?(_ rect: RelativeRect) {
        guard rect != .fullPage, [rect.x, rect.y, rect.width, rect.height].allSatisfy(\.isFinite) else { return nil }
        x = RemotePoints.wireValue(rect.x)
        y = RemotePoints.wireValue(rect.y)
        // The far edges are rounded, not the size: rounded on their own, `x` and `width` could
        // add up to more than the page, and the controller would drop the update.
        width = RemotePoints.wireValue(rect.x + rect.width) - x
        height = RemotePoints.wireValue(rect.y + rect.height) - y
    }

    /// `nil` if it is no part of a page.
    public var relativeRect: RelativeRect? {
        let page = Int(RemotePoints.scale)
        guard [x, y, width, height].allSatisfy((0...page).contains), width > 0, height > 0,
              x + width <= page, y + height <= page else { return nil }
        func relative(_ value: Int) -> Double { Double(value) / RemotePoints.scale }
        return RelativeRect(x: relative(x), y: relative(y), width: relative(width), height: relative(height))
    }
}

/// The committed drawing of one page: the visible canvas only.
public struct RemotePageDrawing: Codable, Sendable, Equatable {
    /// Zero-based index of the page.
    public let page: Int
    public let background: RemoteCanvas
    public let strokes: [RemoteStroke]
    /// What undo and redo would act on; `nil` when there is nothing.
    public let undo: RemoteDrawingChange?
    public let redo: RemoteDrawingChange?

    public init(page: Int, drawing: PageDrawing, undo: DrawingChange? = nil, redo: DrawingChange? = nil) {
        self.page = page
        background = RemoteCanvas(drawing.background)
        strokes = drawing.strokes.map(RemoteStroke.init)
        self.undo = undo.map(RemoteDrawingChange.init)
        self.redo = redo.map(RemoteDrawingChange.init)
    }

    /// `nil` if a stroke is malformed.
    public var pageDrawing: PageDrawing? {
        let valid = strokes.compactMap(\.drawingStroke)
        guard valid.count == strokes.count else { return nil }
        return PageDrawing(strokes: valid, background: background.background)
    }
}

/// What the host sends when the drawing of a shown page changed or strokes were settled.
public struct RemoteDrawingUpdate: Codable, Sendable, Equatable {
    /// Increases with every update to this controller; older ones are dropped.
    public let revision: Int
    /// The changed pages in full; both shown pages (current and next slide) when these
    /// changed; empty when the update only settles strokes.
    public let pages: [RemotePageDrawing]
    /// Every stroke of this controller up to this id is settled: added, cancelled or dropped.
    public let settledStrokeID: UInt32?
    /// The part of the page the slides show; `nil` for the full page.
    public let section: RemoteSection?

    public init(revision: Int, pages: [RemotePageDrawing], settledStrokeID: UInt32? = nil, section: RemoteSection? = nil) {
        self.revision = revision
        self.pages = pages
        self.settledStrokeID = settledStrokeID
        self.section = section
    }
}

/// What a controller can do beyond version 1 of the protocol. Hosts ignore fields they do
/// not know, and a missing field means no.
public struct ControllerFeatures: Codable, Sendable, Equatable {
    /// The controller renders drawings itself and may draw (REM-08): the host sends them as
    /// vectors and slide images without them.
    public let vectorDrawings: Bool?

    public init(vectorDrawings: Bool? = nil) {
        self.vectorDrawings = vectorDrawings
    }
}

/// What a controller does to the drawing (ADR 0024). `RemoteControllerState` turns it into
/// messages, `RemoteHostState` checks them and turns them back into it. The stroke ids stay
/// between these two: a controller has at most one stroke in progress.
public enum RemoteDrawingCommand: Sendable, Equatable {
    /// This controller's draw mode was turned on or off; off drops its stroke in progress.
    case startDrawing
    case stopDrawing
    /// Starts a stroke; one that has not ended yet is dropped.
    case beginStroke(page: Int, points: [RelativePoint], ink: DrawingInk)
    case extendStroke(points: [RelativePoint])
    /// Adds the last points and commits the stroke.
    case endStroke(points: [RelativePoint])
    case cancelStroke
    case clear(page: Int)
    case setBackground(CanvasBackground, page: Int)
    case undo(page: Int)
    case redo(page: Int)
}
