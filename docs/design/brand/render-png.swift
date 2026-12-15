// Renders a brand SVG to a square PNG. NSImage drops SVG filters, so the
// glyph's drop shadow is drawn with Core Graphics instead.
// Usage: see README.md in this folder.
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 4, let size = Int(arguments[3]) else {
    fatalError("usage: render-png <input.svg> <output.png> <size>")
}
let svg = try String(contentsOfFile: arguments[1], encoding: .utf8)
    .replacingOccurrences(of: #" filter="url(#shadow)""#, with: "")

func image(_ text: String) -> NSImage {
    guard let image = NSImage(data: Data(text.utf8)) else { fatalError("unreadable SVG") }
    return image
}

let background = image(svg.replacingOccurrences(of: #"<g transform[\s\S]*</g>"#, with: "", options: .regularExpression))
let glyph = image(svg.replacingOccurrences(of: #"<rect [^>]*/>"#, with: "", options: .regularExpression))

let scale = CGFloat(size) / 1024
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!
let rect = NSRect(x: 0, y: 0, width: size, height: size)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
background.draw(in: rect)
let shadow = NSShadow()
shadow.shadowOffset = NSSize(width: 0, height: -12 * scale)
shadow.shadowBlurRadius = 28 * scale
shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
shadow.set()
glyph.draw(in: rect)
NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[2]))
