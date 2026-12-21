import Foundation

/// Caption texts of one language (`captions/<lang>.json`), keyed by frame ID.
struct Caption: Decodable {
    struct Labels: Decodable {
        var slide: String
        var notes: String
        var audience: String
        var you: String
    }

    var headline: String
    var subline: String?
    /// Only the LaTeX Beamer frame shows labels.
    var labels: Labels?
}

/// The "dune lights" background and the text colors (`background.json`).
struct Background: Decodable {
    struct Palette: Decodable {
        var background: [Double]
        var low: [Double]
        var mid: [Double]
        var high: [Double]
        var tip: [Double]
    }

    /// Hex color painted under the dunes.
    var base: String
    var palette: Palette
    /// Size of the dune field, relative to the image height.
    var scale: Double
    /// Vertical center of the dune field, relative to the image height (0 = bottom).
    var centerY: Double
    /// Moment of the website's animation that is frozen.
    var time: Double
    /// Pixel size of the dithering grain.
    var grain: Double
    /// Strength of the dunes.
    var gain: Double
    /// One wide picture across the frames of a device, each frame showing its slice.
    var panorama: Bool
    /// Panoramas only: depth past which the dunes keep their spacing. Lower means fewer, larger dunes in the later frames.
    var depthLimit: Double
    var ink: String
    var secondaryInk: String
    var accent: String
}

/// Device sizes and what each frame shows on them (`layouts.json`).
struct Layouts: Decodable {
    struct Frame: Decodable {
        /// `phone`, `pad`, `mac`, `pairing`, `pointer`, `draw` or `beamer`.
        var kind: String
        /// Images, with placeholders `{raw}`, `{fixtures}` and `{lang}`. See `docs/store-screenshots.md`.
        var shots: [String]
        var code: String?
        /// Pointer position on the slide, normalized (x, y from top).
        var pointerAt: [Double]?
        /// Slide rect in the phone shot, normalized (x, y from top, width, height).
        var phoneSlideRect: [Double]?
        /// Pairing frame: the presenting device is an iPad (`shots[0]` is its screenshot).
        var bigPad: Bool?

        /// Fills fields missing here from `shared`.
        func merged(over shared: SharedFrame?) -> Frame {
            var f = self
            f.code = f.code ?? shared?.code
            f.pointerAt = f.pointerAt ?? shared?.pointerAt
            f.phoneSlideRect = f.phoneSlideRect ?? shared?.phoneSlideRect
            return f
        }
    }

    struct SharedFrame: Decodable {
        var code: String?
        var pointerAt: [Double]?
        var phoneSlideRect: [Double]?
    }

    struct Device: Decodable {
        /// Output folder name before the language, e.g. `duo` → `duo-en/`.
        var folder: String
        /// File name prefix, e.g. `duo` → `duo-en-1-presenter.png`.
        var prefix: String
        var width: Double
        var height: Double
        /// Hex color around a shot inside a laptop screen when the aspects differ. Default: black.
        var screenFill: String?
        /// `duo`: the handhelds are the iPhone Duo, unfolded for wide shots and folded for tall ones.
        var handheld: String?
        var frames: [String: Frame]
    }

    /// Frame IDs in App Store order.
    var frames: [String]
    var shared: [String: SharedFrame]
    var devices: [Device]
}

/// Everything one image needs.
struct Job {
    var name: String
    var width: Double
    var height: Double
    var frame: Layouts.Frame
    var caption: Caption
    var shots: [String]
    /// Index and count of the frames that share one panorama.
    var pano: (index: Int, count: Int)
}

func decode<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T {
    do {
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    } catch {
        throw ComposeError("\(url.lastPathComponent): \(error)")
    }
}

struct ComposeError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}
