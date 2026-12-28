import AppKit

/// Renders one store image: background, headline, subline and the frame's devices.
func render(_ job: Job, background bg: Background) async throws -> CGImage {
    let W = job.width, H = job.height, f = job.frame
    let shots = try job.shots.map(load)
    let field = duneField(W: W, H: H, pano: job.pano, bg: bg)
    let dunes = await field.render()

    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high

    color(bg.base).setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill()
    NSImage(cgImage: dunes, size: NSSize(width: W, height: H)).draw(in: NSRect(x: 0, y: 0, width: W, height: H))

    let landscape = W > H
    let u = min(W, H) / 100   // layout unit
    let margin = u * 7
    let headFont = NSFont.systemFont(ofSize: u * (landscape ? 5.2 : 7.6), weight: .bold)
    let subFont = NSFont.systemFont(ofSize: u * (landscape ? 2.6 : 3.7), weight: .regular)
    var top = H - u * (landscape ? 6 : 11)
    top -= drawText(job.caption.headline, font: headFont, color: theme.ink, in: NSRect(x: margin, y: 0, width: W - 2 * margin, height: top))
    if let sub = job.caption.subline {
        top -= u * 1.6
        top -= drawText(sub, font: subFont, color: theme.secondaryInk, in: NSRect(x: margin * 1.3, y: 0, width: W - 2.6 * margin, height: top), lineHeight: 1.15)
    }
    let contentTop = top - u * (landscape ? 4 : 6)

    switch f.kind {
    case "phone":
        // Device bleeds off the bottom edge.
        let img = shots[0]
        let sw = W * 0.74
        let sh = sw * img.size.height / img.size.width
        drawPhone(img, screen: NSRect(x: (W - sw) / 2, y: contentTop - sh, width: sw, height: sh))
    case "pad":
        let img = shots[0]
        var sw = W - 2 * margin * (landscape ? 1.2 : 0.8)
        var sh = sw * img.size.height / img.size.width
        let avail = contentTop - u * 5
        if sh > avail { sh = avail; sw = sh * img.size.width / img.size.height }
        drawTablet(img, screen: NSRect(x: (W - sw) / 2, y: contentTop - sh, width: sw, height: sh))
    case "mac":
        let img = shots[0]
        let avail = contentTop - u * 12
        var sw = W - 2 * margin * 1.6
        var sh = sw * img.size.height / img.size.width
        if sh > avail { sh = avail; sw = sh * img.size.width / img.size.height }
        drawMac(img, screen: NSRect(x: (W - sw) / 2, y: contentTop - sh, width: sw, height: sh))
    case "pairing":
        drawPairing(big: shots[0], phone: shots[1], frame: f, W: W, u: u, contentTop: contentTop, landscape: landscape)
    case "beamer":
        guard let labels = job.caption.labels else { throw ComposeError("\(job.name): the caption has no labels") }
        if landscape {
            drawBeamerLandscape(page: shots[0], slide: shots[1], device: shots[2], labels: labels, W: W, u: u, contentTop: contentTop)
        } else {
            drawBeamerPortrait(page: shots[0], slide: shots[1], phone: shots[2], labels: labels, W: W, u: u, contentTop: contentTop)
        }
    case "pointer", "draw":
        // draw: shots = [cropped slide, device]
        drawAudienceAndPresenter(big: shots[0], phone: shots[1], frame: f, W: W, u: u, contentTop: contentTop, landscape: landscape)
    default:
        throw ComposeError("\(job.name): unknown kind \(f.kind)")
    }

    NSGraphicsContext.restoreGraphicsState()
    // App Store screenshots must not have an alpha channel.
    let cg = rep.cgImage!
    let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
    return ctx.makeImage()!
}

/// The dune field of one frame. A panorama spans the frames of a device: one wide picture, each frame shows its slice.
func duneField(W: Double, H: Double, pano: (index: Int, count: Int), bg: Background) -> DuneField {
    let count = bg.panorama ? Double(pano.count) : 1, index = bg.panorama ? Double(pano.index) : 0
    let scale = bg.scale * H
    let half = W * count / 2
    return DuneField(W: Int(W), H: Int(H), scale: scale, center: (half - index * W, H * bg.centerY), t: bg.time,
                     pal: DunePalette(bg.palette), grain: bg.grain, gain: bg.gain,
                     xCompress: count > 1 ? 0.45 / (half / scale) : 1, vLimit: count > 1 ? bg.depthLimit : .infinity)
}

/// Two devices, the same code on both, linked by a dotted line.
func drawPairing(big: NSImage, phone: NSImage, frame f: Layouts.Frame, W: CGFloat, u: CGFloat, contentTop: CGFloat, landscape: Bool) {
    let labelFont = NSFont.systemFont(ofSize: u * (landscape ? 2.2 : 3.0), weight: .semibold)
    if landscape && f.bigPad == true {
        // The presenting iPad left, the controlling iPhone right.
        let avail = contentTop - u * 8
        let psh = avail * 0.94, psw = psh * phone.size.width / phone.size.height
        let gap = u * 24
        let pad = fit(big, maxW: W * 0.88 - psw - gap, maxH: avail * 0.8)
        let x0 = (W - pad.width - gap - psw) / 2
        let padRect = NSRect(x: x0, y: contentTop - u * 2 - (avail - pad.height) / 2 - pad.height, width: pad.width, height: pad.height)
        let ph = NSRect(x: padRect.maxX + gap, y: contentTop - u * 2 - psh, width: psw, height: psh)
        drawDevice(big, screen: padRect)
        drawPhone(phone, screen: ph)
        link(from: NSPoint(x: padRect.maxX + u * 4, y: padRect.midY), to: NSPoint(x: ph.minX - u * 4, y: padRect.midY), u: u, code: f.code, labelFont: labelFont)
    } else if landscape {
        let avail = contentTop - u * 14
        var msh = avail * 0.86
        var msw = msh * 16 / 10
        let psh = avail
        let psw = psh * phone.size.width / phone.size.height
        var macX = W * 0.12, phoneX = W * 0.88 - psw
        // A wide handheld (the folded iPhone Duo) would cover the laptop: make the laptop smaller
        // and center both with room for the link between them.
        let gap = u * 42
        if macX + msw + gap > phoneX {
            msw = W * 0.9 - psw - gap
            msh = msw * 10 / 16
            macX = (W - msw - gap - psw) / 2
            phoneX = macX + msw + gap
        }
        let mac = NSRect(x: macX, y: contentTop - msh - u * 2 - (avail * 0.86 - msh) / 2, width: msw, height: msh)
        drawMac(big, screen: mac)
        let ph = NSRect(x: phoneX, y: contentTop - psh, width: psw, height: psh)
        drawPhone(phone, screen: ph)
        link(from: NSPoint(x: mac.maxX + u * 3, y: mac.midY), to: NSPoint(x: ph.minX - u * 3, y: mac.midY), u: u, code: f.code, labelFont: labelFont)
    } else {
        // The presenting Mac above, the iPhone below.
        let msw = W * 0.72
        let msh = msw * 10 / 16
        let mac = NSRect(x: (W - msw) / 2, y: contentTop - msh - u * 2, width: msw, height: msh)
        drawMac(big, screen: mac)
        let psw = W * 0.56
        let psh = psw * phone.size.height / phone.size.width
        let ph = NSRect(x: (W - psw) / 2, y: mac.minY - u * 34 - psh, width: psw, height: psh)
        link(from: NSPoint(x: W / 2, y: mac.minY - u * 6), to: NSPoint(x: W / 2, y: ph.maxY + u * 6), u: u, code: f.code, labelFont: labelFont)
        drawPhone(phone, screen: ph)
    }
}

/// The audience's screen and the presenter's device; for `pointer` also the pointer and the touch on the phone.
func drawAudienceAndPresenter(big: NSImage, phone: NSImage, frame f: Layouts.Frame, W: CGFloat, u: CGFloat, contentTop: CGFloat, landscape: Bool) {
    let imgRect: NSRect, ph: NSRect
    if landscape {
        // The audience's screen left, the presenter's device right.
        let avail = contentTop - u * 8
        let wide = phone.size.width > phone.size.height
        let dev = wide ? fit(phone, maxW: W * 0.44, maxH: avail) : fit(phone, maxW: W, maxH: avail)
        let msw = W * (wide ? 0.38 : 0.5), msh = msw * 10 / 16
        let gap = u * 16
        let x0 = (W - msw - gap - dev.width) / 2
        ph = NSRect(x: x0 + msw + gap, y: contentTop - u * 2 - dev.height, width: dev.width, height: dev.height)
        let mac = NSRect(x: x0, y: ph.midY - msh / 2 + u * 2, width: msw, height: msh)
        imgRect = drawMac(big, screen: mac)
        drawDevice(phone, screen: ph)
    } else {
        // The audience's screen above, the presenter's iPhone below (bleeding off the bottom).
        let msw = W * 0.72, msh = msw * 10 / 16
        let mac = NSRect(x: (W - msw) / 2, y: contentTop - msh - u * 2, width: msw, height: msh)
        imgRect = drawMac(big, screen: mac)
        let psw = W * 0.6
        let psh = psw * phone.size.height / phone.size.width
        ph = NSRect(x: (W - psw) / 2, y: mac.minY - u * 14 - psh, width: psw, height: psh)
        drawPhone(phone, screen: ph)
    }
    if f.kind == "pointer", let pt = f.pointerAt, let sr = f.phoneSlideRect {
        drawPointer(at: NSPoint(x: imgRect.minX + pt[0] * imgRect.width, y: imgRect.maxY - pt[1] * imgRect.height), radius: u * 2.2)
        let sx = ph.minX + (sr[0] + pt[0] * sr[2]) * ph.width
        let sy = ph.maxY - (sr[1] + pt[1] * sr[3]) * ph.height
        drawTouch(at: NSPoint(x: sx, y: sy), radius: u * 4.5)
    }
}

/// Portrait Beamer frame: the split page on top, the audience's laptop left and your iPhone right, in front.
func drawBeamerPortrait(page: NSImage, slide: NSImage, phone: NSImage, labels: Caption.Labels, W: CGFloat, u: CGFloat, contentTop: CGFloat) {
    let (card, capY) = drawBeamerCard(page, width: W * 0.86, W: W, u: u, contentTop: contentTop, labels: labels, captionSize: 3.0)
    let top = capY - u * 15
    let psw = W * 0.46, psh = psw * phone.size.height / phone.size.width
    let ph = NSRect(x: W * 0.96 - psw - psw * 0.035, y: top - psh, width: psw, height: psh)
    let msw = W * 0.62, msh = msw * 10 / 16
    let mac = NSRect(x: W * 0.03, y: ph.midY - msh * 0.35, width: msw, height: msh)
    drawMac(slide, screen: mac)
    drawPhone(phone, screen: ph)
    arrow(NSPoint(x: card.minX + card.width * 0.25, y: capY - u * 5), NSPoint(x: mac.midX, y: mac.maxY + u * 3.5), u: u)
    arrow(NSPoint(x: card.minX + card.width * 0.75, y: capY - u * 5), NSPoint(x: ph.midX, y: ph.maxY + psw * 0.035 + u * 2), u: u)
    let pillFont = NSFont.systemFont(ofSize: u * 2.8, weight: .semibold)
    pill(labels.audience, center: NSPoint(x: mac.midX, y: mac.minY - u * 7), font: pillFont, symbol: "person.3.fill")
    pill(labels.you, center: NSPoint(x: ph.midX, y: ph.minY - psw * 0.035 - u * 5), font: pillFont, symbol: "person.fill")
}

/// Landscape Beamer frame: the split page on top, the audience's screen and your device below.
func drawBeamerLandscape(page: NSImage, slide: NSImage, device: NSImage, labels: Caption.Labels, W: CGFloat, u: CGFloat, contentTop: CGFloat) {
    let isMac = device.size.width / device.size.height > 1.45
    let (card, capY) = drawBeamerCard(page, width: W * (isMac ? 0.4 : 0.5), W: W, u: u, contentTop: contentTop, labels: labels, captionSize: 2.6)
    let top = capY - u * 13
    let bottom = u * 11
    // Next to a handheld, the laptop leaves room for the label below it, also under a caption with
    // two lines (Japanese).
    let laptopBottom = u * 12
    let lw = min(W * 0.36, isMac ? (top - bottom) / 0.72 : (top + u * 2 - laptopBottom) * 16 / 10)
    let dev = isMac ? NSSize(width: lw, height: lw * device.size.height / device.size.width) : fit(device, maxW: W * 0.4, maxH: top - bottom)
    let ph = NSRect(x: W * (isMac ? 0.88 : 0.92) - dev.width, y: top - dev.height - (isMac ? u * 2 : 0), width: dev.width, height: dev.height)
    let msw = lw, msh = msw * 10 / 16
    let mac = NSRect(x: isMac ? W * 0.12 : W * 0.08, y: isMac ? ph.midY - msh / 2 : max(ph.midY - msh / 2 + u * 1.5, laptopBottom), width: msw, height: msh)
    drawMac(slide, screen: mac)
    if isMac { drawMac(device, screen: ph) } else { drawDevice(device, screen: ph) }
    let bez = dev.width * 0.022
    arrow(NSPoint(x: card.minX + card.width * 0.25, y: capY - u * 4.5), NSPoint(x: mac.midX, y: mac.maxY + mac.width * 0.018 + u * 2), u: u)
    arrow(NSPoint(x: card.minX + card.width * 0.75, y: capY - u * 4.5), NSPoint(x: ph.midX, y: ph.maxY + bez + u * 2), u: u)
    let pillFont = NSFont.systemFont(ofSize: u * 2.6, weight: .semibold)
    pill(labels.audience, center: NSPoint(x: mac.midX, y: min(mac.minY - u * 6, ph.minY - bez - u * 5)), font: pillFont, symbol: "person.3.fill")
    pill(labels.you, center: NSPoint(x: ph.midX, y: isMac ? min(mac.minY - u * 6, ph.minY - bez - u * 5) : ph.minY - bez - u * 5), font: pillFont, symbol: "person.fill")
}
