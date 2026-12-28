import AppKit
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

/// Renders SlidePilot's own windows into PNGs, from inside the app process.
///
/// This deliberately avoids every screen capture API (ScreenCaptureKit,
/// CGWindowList, `screencapture`): the app only draws its own view hierarchy,
/// so it needs no Screen Recording permission and cannot see other apps, the
/// desktop, the Dock or the menu bar.
enum WindowSnapshot {
    enum Appearance: String, CaseIterable, Sendable {
        case light, dark

        var nsAppearance: NSAppearance? {
            switch self {
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// PNG text key that marks a snapshot. `scripts/export-mac-snapshots.py`
    /// exports only PNGs that carry it, and uses its value as the file name.
    static let markerKey = "SlidePilotSnapshot"

    /// Hosts `view` in a titled window, renders it and records the PNG as a
    /// test attachment named `mac-<name>-<appearance>`.
    static func record(
        _ view: some View,
        name: String,
        size: CGSize = CGSize(width: 900, height: 600),
        appearance: Appearance,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let window = makeWindow(view, size: size, appearance: appearance)
        defer { window.close() }

        try await record(window, name: "\(name)-\(appearance.rawValue)", sourceLocation: sourceLocation)
    }

    /// Hosts `view` in a titled window that stays open, for snapshots of several states.
    /// Close it when done.
    static func makeWindow(
        _ view: some View,
        size: CGSize = CGSize(width: 900, height: 600),
        appearance: Appearance
    ) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "SlidePilot"
        window.appearance = appearance.nsAppearance
        let hostingView = NSHostingView(rootView: view)
        // Keep the requested size instead of shrinking to the ideal size.
        hostingView.sizingOptions = []
        // Shows the view's `.toolbar` items in the window, like in a scene window.
        hostingView.sceneBridgingOptions = [.toolbars]
        window.contentView = hostingView
        window.center()
        window.orderFront(nil)
        return window
    }

    /// Renders a window of this app and records it as a test attachment.
    ///
    /// `activeWindowButtons` paints the close, minimize and zoom buttons in their active
    /// colors: a window of a test run is never in an active app, so they render gray
    /// (App Store screenshots, STORE-03).
    /// `rejectsWhiteIcons` throws `WhiteToolbarIcons` instead of recording a light window whose
    /// toolbar icons came out white.
    static func record(
        _ window: NSWindow,
        name: String,
        activeWindowButtons: Bool = false,
        rejectsWhiteIcons: Bool = false,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let fileName = "mac-\(name)"
        guard fileName.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw Failure(description: "Snapshot names may only contain letters, digits and '-'")
        }
        let png = try await pngData(of: window, title: fileName, activeWindowButtons: activeWindowButtons, rejectsWhiteIcons: rejectsWhiteIcons)
        Attachment.record(PNGAttachment(data: png), named: "\(fileName).png", sourceLocation: sourceLocation)
    }

    private static func pngData(of window: NSWindow, title: String, activeWindowButtons: Bool, rejectsWhiteIcons: Bool) async throws -> Data {
        // Let SwiftUI finish layout and the first render pass.
        try await Task.sleep(for: .milliseconds(500))
        window.displayIfNeeded()

        // The content view's superview is the window's frame view, which also
        // draws the title bar and toolbar.
        guard let frameView = window.contentView?.superview ?? window.contentView else {
            throw Failure(description: "Window has no content view")
        }
        let bounds = frameView.bounds
        guard let bitmap = frameView.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw Failure(description: "Could not create a bitmap for the window")
        }
        frameView.cacheDisplay(in: bounds, to: bitmap)
        if activeWindowButtons {
            paintActiveWindowButtons(of: window, in: frameView, into: bitmap)
        }
        guard let cgImage = bitmap.cgImage else {
            throw Failure(description: "Could not read the rendered window")
        }
        if rejectsWhiteIcons, hasWhiteToolbarIcons(cgImage, scale: CGFloat(cgImage.width) / bounds.width) {
            throw WhiteToolbarIcons()
        }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure(description: "Could not create a PNG encoder")
        }
        let properties: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGTitle: "\(markerKey):\(title)"]
        ]
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw Failure(description: "Could not encode the window as PNG")
        }
        return data as Data
    }
}

extension WindowSnapshot {
    /// The fill and rim of the close, minimize and zoom buttons of an active window.
    private static let activeButtonColors: [(NSWindow.ButtonType, fill: NSColor, rim: NSColor)] = [
        (.closeButton, NSColor(srgbRed: 1.00, green: 0.37, blue: 0.34, alpha: 1), NSColor(srgbRed: 0.88, green: 0.27, blue: 0.24, alpha: 1)),
        (.miniaturizeButton, NSColor(srgbRed: 1.00, green: 0.74, blue: 0.18, alpha: 1), NSColor(srgbRed: 0.87, green: 0.63, blue: 0.14, alpha: 1)),
        (.zoomButton, NSColor(srgbRed: 0.16, green: 0.78, blue: 0.25, alpha: 1), NSColor(srgbRed: 0.10, green: 0.67, blue: 0.16, alpha: 1)),
    ]

    private static func paintActiveWindowButtons(of window: NSWindow, in frameView: NSView, into bitmap: NSBitmapImageRep) {
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let height = frameView.bounds.height
        for (type, fill, rim) in activeButtonColors {
            guard let button = window.standardWindowButton(type) else { continue }
            var frame = button.convert(button.bounds, to: frameView)
            // The bitmap's origin is at the bottom left.
            if frameView.isFlipped { frame.origin.y = height - frame.maxY }
            let diameter = min(frame.width, frame.height) - 0.5
            let circle = CGRect(x: frame.midX - diameter / 2, y: frame.midY - diameter / 2, width: diameter, height: diameter)
            let path = NSBezierPath(ovalIn: circle.insetBy(dx: 0.25, dy: 0.25))
            fill.setFill()
            path.fill()
            rim.setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }
        context.flushGraphics()
    }
}

/// Attaches already-encoded PNG bytes unchanged, so the marker survives.
private nonisolated struct PNGAttachment: Attachable, Sendable {
    let data: Data

    borrowing func withUnsafeBytes<R>(
        for attachment: borrowing Attachment<PNGAttachment>,
        _ body: (UnsafeRawBufferPointer) throws -> R
    ) throws -> R {
        try data.withUnsafeBytes(body)
    }
}

extension WindowSnapshot {
    /// Now and then a light window draws one of its toolbar icons white on the light gray glass
    /// (cause unknown, about one image in ten). A new window usually draws it right.
    struct WhiteToolbarIcons: Error, CustomStringConvertible {
        var description: String { "A toolbar icon came out white" }
    }

    /// Whether the toolbar has white shapes that the light gray of the glass encloses on all four
    /// sides. Good images have fewer than 10 such pixels, a white icon has more than 300.
    private static func hasWhiteToolbarIcons(_ image: CGImage, scale: CGFloat) -> Bool {
        let width = image.width
        let height = min(image.height, Int(55 * scale))
        guard let toolbar = image.cropping(to: CGRect(x: 0, y: 0, width: width, height: height)) else { return false }
        var gray = [UInt8](repeating: 0, count: width * height)
        let drawn: Bool = gray.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(toolbar, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }
        let reach = Int(20 * scale)
        /// Whether the first pixel in the direction that is not white has the gray of the glass.
        func meetsGlass(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int) -> Bool {
            for step in 1...reach {
                let (nextX, nextY) = (x + dx * step, y + dy * step)
                guard (0..<width).contains(nextX), (0..<height).contains(nextY) else { return false }
                let value = gray[nextY * width + nextX]
                if value < 254 { return value >= 248 }
            }
            return false
        }
        var count = 0
        for y in 0..<height {
            for x in 0..<width where gray[y * width + x] >= 254 {
                if meetsGlass(x, y, 1, 0), meetsGlass(x, y, -1, 0), meetsGlass(x, y, 0, 1), meetsGlass(x, y, 0, -1) {
                    count += 1
                }
            }
        }
        return count > Int(15 * scale * scale)
    }
}
