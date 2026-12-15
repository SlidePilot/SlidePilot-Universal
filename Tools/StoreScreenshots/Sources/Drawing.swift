import AppKit
import PDFKit

/// Text and accent colors, set from `background.json` before rendering.
struct Theme {
    var ink = color("1D1D1F")
    var secondaryInk = color("3A3A3C")
    var accent = color("0A84FF")
    /// Fill around a shot whose aspect differs from the laptop screen's.
    var screenFill = NSColor.black
    /// The device's handhelds are the iPhone Duo: unfolded for wide shots, folded for tall ones.
    var duo = false
}

var theme = Theme()

func color(_ hex: String) -> NSColor {
    var v: UInt64 = 0
    Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&v)
    return NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                   blue: CGFloat(v & 0xff) / 255, alpha: 1)
}

/// Loads a shot. Suffixes: `file.pdf#3` (page 3), `file.pdf#3L` (its left half, the slide of a Beamer notes page),
/// `@crop:x,y,w,h` (normalized, y from top) and `@clear:x,y,w,h` (paints that rect white).
func load(_ path: String) throws -> NSImage {
    if let r = path.range(of: ".pdf#") {
        let file = String(path[..<r.lowerBound]) + ".pdf"
        var spec = String(path[r.upperBound...])
        let leftHalf = spec.hasSuffix("L")
        if leftHalf { spec.removeLast() }
        guard let doc = PDFDocument(url: URL(fileURLWithPath: file)), let number = Int(spec),
              let pg = doc.page(at: number - 1) else { throw ComposeError("missing \(path)") }
        let full = pg.bounds(for: .mediaBox)
        let box = leftHalf ? NSRect(x: full.minX, y: full.minY, width: full.width / 2, height: full.height) : full
        let w = 2400.0, h = w * box.height / box.width
        let img = NSImage(size: NSSize(width: w, height: h))
        img.lockFocus()
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: w / box.width, y: h / box.height)
        ctx.translateBy(x: -(box.minX - full.minX), y: 0)
        pg.draw(with: .mediaBox, to: ctx)
        img.unlockFocus()
        return img
    }
    if let r = path.range(of: "@clear:", options: .backwards) {
        // E.g. the iPad's window resize handle.
        let src = try load(String(path[..<r.lowerBound]))
        let v = path[r.upperBound...].split(separator: ",").map { Double($0)! }
        let sw = src.size.width, sh = src.size.height
        let out = NSImage(size: src.size)
        out.lockFocus()
        src.draw(in: NSRect(origin: .zero, size: src.size))
        NSColor.white.setFill()
        NSRect(x: v[0] * sw, y: (1 - v[1] - v[3]) * sh, width: v[2] * sw, height: v[3] * sh).fill()
        out.unlockFocus()
        return out
    }
    if let r = path.range(of: "@crop:") {
        // E.g. the slide with its drawing.
        let src = try load(String(path[..<r.lowerBound]))
        let v = path[r.upperBound...].split(separator: ",").map { Double($0)! }
        let sw = src.size.width, sh = src.size.height
        let rect = NSRect(x: v[0] * sw, y: (1 - v[1] - v[3]) * sh, width: v[2] * sw, height: v[3] * sh)
        let out = NSImage(size: rect.size)
        out.lockFocus()
        src.draw(in: NSRect(origin: .zero, size: rect.size), from: rect, operation: .copy, fraction: 1)
        out.unlockFocus()
        return out
    }
    guard let img = NSImage(contentsOfFile: path) else { throw ComposeError("missing \(path)") }
    // Use pixel size, not points.
    if let rep = img.representations.first { img.size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh) }
    return img
}

/// Draws text centered in `rect`, hanging from its top. Returns the text height.
@discardableResult
func drawText(_ s: String, font: NSFont, color c: NSColor, in rect: NSRect, lineHeight: CGFloat = 1.05) -> CGFloat {
    let p = NSMutableParagraphStyle()
    p.alignment = .center
    p.lineHeightMultiple = lineHeight
    let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: c, .paragraphStyle: p])
    let bounds = a.boundingRect(with: NSSize(width: rect.width, height: 10000), options: [.usesLineFragmentOrigin])
    let r = NSRect(x: rect.minX, y: rect.maxY - ceil(bounds.height), width: rect.width, height: ceil(bounds.height))
    a.draw(with: r, options: [.usesLineFragmentOrigin])
    return ceil(bounds.height)
}

func shadow(_ blur: CGFloat, _ y: CGFloat, _ alpha: CGFloat) {
    let s = NSShadow()
    s.shadowBlurRadius = blur
    s.shadowOffset = NSSize(width: 0, height: -y)
    s.shadowColor = NSColor.black.withAlphaComponent(alpha)
    s.set()
}

/// A phone or tablet: black bezel, rounded screen, screenshot inside.
func drawHandheld(_ img: NSImage, screen: NSRect, bezel: CGFloat, screenRadius: CGFloat) {
    let outer = screen.insetBy(dx: -bezel, dy: -bezel)
    NSGraphicsContext.saveGraphicsState()
    shadow(bezel * 3, bezel, 0.25)
    color("1C1C1E").setFill()
    NSBezierPath(roundedRect: outer, xRadius: screenRadius + bezel, yRadius: screenRadius + bezel).fill()
    NSGraphicsContext.restoreGraphicsState()
    // Thin frame edge
    color("3A3A3C").setStroke()
    let edge = NSBezierPath(roundedRect: outer.insetBy(dx: 2, dy: 2), xRadius: screenRadius + bezel - 2, yRadius: screenRadius + bezel - 2)
    edge.lineWidth = 4
    edge.stroke()
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect: screen, xRadius: screenRadius, yRadius: screenRadius).addClip()
    img.draw(in: screen)
    NSGraphicsContext.restoreGraphicsState()
}

/// A phone frame for tall shots; the folded iPhone Duo on a Duo device.
func drawPhone(_ img: NSImage, screen: NSRect) {
    if theme.duo { drawDuoFolded(img, screen: screen); return }
    drawHandheld(img, screen: screen, bezel: screen.width * 0.035, screenRadius: screen.width * 0.13)
}

/// A tablet frame for wide shots; the unfolded iPhone Duo on a Duo device.
func drawTablet(_ img: NSImage, screen: NSRect) {
    if theme.duo { drawDuoOpen(img, screen: screen); return }
    drawHandheld(img, screen: screen, bezel: screen.width * 0.022, screenRadius: screen.width * 0.025)
}

/// A handheld whose frame follows the shot: tablet proportions when wide, phone proportions when tall.
func drawDevice(_ img: NSImage, screen: NSRect) {
    if img.size.width > img.size.height { drawTablet(img, screen: screen) } else { drawPhone(img, screen: screen) }
}

/// The unfolded iPhone Duo lying wide: rounder than a tablet, with the fold down the middle of
/// the inner display and the hinge's ends on the frame.
func drawDuoOpen(_ img: NSImage, screen: NSRect) {
    let bezel = screen.width * 0.02, radius = screen.width * 0.045
    drawHandheld(img, screen: screen, bezel: bezel, screenRadius: radius)
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect: screen, xRadius: radius, yRadius: radius).addClip()
    let band = screen.width * 0.04
    let crease = NSGradient(colors: [.black.withAlphaComponent(0), .black.withAlphaComponent(0.07), .black.withAlphaComponent(0)],
                            atLocations: [0, 0.5, 1], colorSpace: .sRGB)!
    crease.draw(in: NSRect(x: screen.midX - band / 2, y: screen.minY, width: band, height: screen.height), angle: 0)
    NSGraphicsContext.restoreGraphicsState()
    color("636366").setFill()
    let w = bezel * 0.16
    for y in [screen.maxY + bezel * 0.15, screen.minY - bezel * 0.85] {
        NSBezierPath(roundedRect: NSRect(x: screen.midX - w / 2, y: y, width: w, height: bezel * 0.7), xRadius: w / 2, yRadius: w / 2).fill()
    }
}

/// The folded iPhone Duo: its outer display, with the rounded hinge along the left edge.
func drawDuoFolded(_ img: NSImage, screen: NSRect) {
    let bezel = screen.width * 0.04, radius = screen.width * 0.11
    let outer = screen.insetBy(dx: -bezel, dy: -bezel)
    let spine = NSRect(x: outer.minX - bezel * 0.8, y: outer.minY + radius * 0.4, width: bezel * 2, height: outer.height - radius * 0.8)
    NSGraphicsContext.saveGraphicsState()
    shadow(bezel * 3, bezel, 0.25)
    let metal = NSGradient(colors: [color("2C2C2E"), color("5A5A5E"), color("1C1C1E")], atLocations: [0, 0.35, 1], colorSpace: .sRGB)!
    metal.draw(in: NSBezierPath(roundedRect: spine, xRadius: bezel, yRadius: bezel), angle: 0)
    NSGraphicsContext.restoreGraphicsState()
    drawHandheld(img, screen: screen, bezel: bezel, screenRadius: radius)
}

/// Fits a device of the image's aspect into a box.
func fit(_ img: NSImage, maxW: CGFloat, maxH: CGFloat) -> NSSize {
    var w = maxW, h = w * img.size.height / img.size.width
    if h > maxH { h = maxH; w = h * img.size.width / img.size.height }
    return NSSize(width: w, height: h)
}

/// A MacBook: screen with bezel and a thin base. Returns the rect the image fills.
@discardableResult
func drawMac(_ img: NSImage, screen: NSRect) -> NSRect {
    let bezel = screen.width * 0.018
    let outer = screen.insetBy(dx: -bezel, dy: -bezel)
    NSGraphicsContext.saveGraphicsState()
    shadow(60, 30, 0.22)
    color("1C1C1E").setFill()
    NSBezierPath(roundedRect: outer, xRadius: bezel * 1.6, yRadius: bezel * 1.6).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect: screen, xRadius: bezel * 0.6, yRadius: bezel * 0.6).addClip()
    theme.screenFill.setFill(); screen.fill()
    let s = min(screen.width / img.size.width, screen.height / img.size.height)
    let iw = img.size.width * s, ih = img.size.height * s
    let imgRect = NSRect(x: screen.midX - iw / 2, y: screen.midY - ih / 2, width: iw, height: ih)
    img.draw(in: imgRect)
    NSGraphicsContext.restoreGraphicsState()
    // Base
    let baseH = screen.width * 0.035
    let base = NSRect(x: outer.minX - outer.width * 0.08, y: outer.minY - baseH, width: outer.width * 1.16, height: baseH)
    let g = NSGradient(starting: color("D2D2D7"), ending: color("A1A1A6"))!
    g.draw(in: NSBezierPath(roundedRect: base, xRadius: baseH / 2, yRadius: baseH / 2), angle: -90)
    color("8E8E93").setFill()
    NSBezierPath(roundedRect: NSRect(x: base.midX - base.width * 0.08, y: base.maxY - baseH * 0.35, width: base.width * 0.16, height: baseH * 0.35),
                 xRadius: baseH * 0.15, yRadius: baseH * 0.15).fill()
    return imgRect
}

/// The app's "Target Red" pointer, simplified: red ring with a dot, on a soft white halo.
func drawPointer(at p: NSPoint, radius r: CGFloat) {
    NSGraphicsContext.saveGraphicsState()
    shadow(r * 0.5, 0, 0.35)
    NSColor.white.withAlphaComponent(0.9).setStroke()
    let halo = NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)); halo.lineWidth = r * 0.5; halo.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let red = NSColor(srgbRed: 0.93, green: 0.16, blue: 0.16, alpha: 1)
    red.setStroke()
    let ring = NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)); ring.lineWidth = r * 0.28; ring.stroke()
    red.setFill()
    NSBezierPath(ovalIn: NSRect(x: p.x - r * 0.3, y: p.y - r * 0.3, width: r * 0.6, height: r * 0.6)).fill()
}

/// A fingertip on the phone: a soft grey disc with a white rim, like a touch indicator.
func drawTouch(at p: NSPoint, radius r: CGFloat) {
    NSGraphicsContext.saveGraphicsState()
    shadow(r * 0.6, r * 0.1, 0.3)
    NSColor(white: 0.35, alpha: 0.45).setFill()
    NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSColor.white.withAlphaComponent(0.9).setStroke()
    let rim = NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)); rim.lineWidth = r * 0.12; rim.stroke()
}

/// A white capsule with an optional SF Symbol and text.
func pill(_ text: String, center: NSPoint, font: NSFont, symbol: String? = nil) {
    let fill = NSColor.white, textColor = color("1D1D1F")
    let a = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: textColor])
    var w = a.size().width
    var symImg: NSImage?
    if let symbol, let s = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .semibold).applying(.init(paletteColors: [textColor]))) {
        symImg = s
        w += s.size.width + font.pointSize * 0.4
    }
    let h = font.pointSize * 2.0
    let r = NSRect(x: center.x - w / 2 - h * 0.55, y: center.y - h / 2, width: w + h * 1.1, height: h)
    NSGraphicsContext.saveGraphicsState()
    shadow(30, 10, 0.12)
    fill.setFill()
    NSBezierPath(roundedRect: r, xRadius: h / 2, yRadius: h / 2).fill()
    NSGraphicsContext.restoreGraphicsState()
    var x = r.minX + h * 0.55
    if let symImg {
        symImg.draw(in: NSRect(x: x, y: center.y - symImg.size.height / 2, width: symImg.size.width, height: symImg.size.height))
        x += symImg.size.width + font.pointSize * 0.4
    }
    a.draw(at: NSPoint(x: x, y: center.y - a.size().height / 2))
}

/// A dotted accent line between two devices, with the pairing code in a pill.
func link(from a: NSPoint, to b: NSPoint, u: CGFloat, code: String?, labelFont: NSFont) {
    let path = NSBezierPath()
    path.move(to: a)
    path.line(to: b)
    path.lineWidth = u * 0.5
    path.lineCapStyle = .round
    path.setLineDash([u * 0.1, u * 1.4], count: 2, phase: 0)
    theme.accent.setStroke()
    path.stroke()
    if let code {
        let mid = NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        pill(code, center: mid, font: NSFont.monospacedDigitSystemFont(ofSize: labelFont.pointSize * 1.3, weight: .bold), symbol: "lock.fill")
    }
}

/// A dotted, curved accent arrow pointing down at `b`.
func arrow(_ a: NSPoint, _ b: NSPoint, u: CGFloat) {
    let path = NSBezierPath(); path.move(to: a)
    path.curve(to: b, controlPoint1: NSPoint(x: a.x, y: (a.y + b.y) / 2), controlPoint2: NSPoint(x: b.x, y: (a.y + b.y) / 2))
    path.lineWidth = u * 0.5; path.lineCapStyle = .round; path.setLineDash([u * 0.1, u * 1.4], count: 2, phase: 0)
    theme.accent.setStroke(); path.stroke()
    let head = NSBezierPath(); head.move(to: NSPoint(x: b.x - u * 1.4, y: b.y + u * 1.6)); head.line(to: b); head.line(to: NSPoint(x: b.x + u * 1.4, y: b.y + u * 1.6))
    head.lineWidth = u * 0.5; head.lineCapStyle = .round; head.lineJoinStyle = .round; head.stroke()
}

/// The Beamer page with its notes half: white card, accent cut line, captions under both halves.
/// Returns the card rect and the captions' baseline area top.
func drawBeamerCard(_ page: NSImage, width cw: CGFloat, W: CGFloat, u: CGFloat, contentTop: CGFloat,
                    labels: Caption.Labels, captionSize: CGFloat) -> (card: NSRect, capY: CGFloat) {
    let ch = cw * page.size.height / page.size.width
    let card = NSRect(x: (W - cw) / 2, y: contentTop - ch - u * 1, width: cw, height: ch)
    NSGraphicsContext.saveGraphicsState()
    shadow(u * 3, u * 0.8, 0.18)
    NSColor.white.setFill(); NSBezierPath(roundedRect: card, xRadius: u * 0.8, yRadius: u * 0.8).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect: card, xRadius: u * 0.8, yRadius: u * 0.8).addClip()
    page.draw(in: card)
    NSGraphicsContext.restoreGraphicsState()
    let cut = NSBezierPath(); cut.move(to: NSPoint(x: card.midX, y: card.minY - u * 1.5)); cut.line(to: NSPoint(x: card.midX, y: card.maxY + u * 1.5))
    cut.lineWidth = u * 0.35; cut.setLineDash([u * 1.2, u * 0.9], count: 2, phase: 0); theme.accent.setStroke(); cut.stroke()
    let capFont = NSFont.systemFont(ofSize: u * captionSize, weight: .semibold)
    let capY = card.minY - u * 2.2
    for (i, t) in [labels.slide, labels.notes].enumerated() {
        let a = NSAttributedString(string: t, attributes: [.font: capFont, .foregroundColor: theme.secondaryInk])
        let x = card.minX + card.width * (i == 0 ? 0.25 : 0.75)
        a.draw(at: NSPoint(x: x - a.size().width / 2, y: capY - a.size().height))
    }
    return (card, capY)
}
