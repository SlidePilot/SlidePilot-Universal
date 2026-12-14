import CoreGraphics
import Foundation

// Port of the website's "dune lights" hero shader, rendered on the CPU.
// Pure functions on value types, so rows can render in parallel.

nonisolated struct DunePalette: Sendable {
    var bg, c1, c2, c3, tip: SIMD3<Double>

    init(_ p: Background.Palette) {
        func v(_ a: [Double]) -> SIMD3<Double> { SIMD3(a[0], a[1], a[2]) }
        bg = v(p.background); c1 = v(p.low); c2 = v(p.mid); c3 = v(p.high); tip = v(p.tip)
    }
}

nonisolated struct DuneField: Sendable {
    var W: Int
    var H: Int
    var scale: Double
    var center: (Double, Double)
    var t: Double
    var pal: DunePalette
    var grain: Double
    var gain: Double
    var xCompress: Double = 1
    /// Past this depth the bars keep their spacing instead of crowding (panoramas only).
    var vLimit: Double = .infinity

    /// Renders all rows in parallel tasks and returns an opaque sRGB image.
    func render() async -> CGImage {
        let chunk = 64
        var px = [UInt8](repeating: 255, count: W * H * 4)
        await withTaskGroup(of: (Int, [UInt8]).self) { group in
            for start in stride(from: 0, to: H, by: chunk) {
                let rows = start..<min(start + chunk, H)
                group.addTask { (start, self.pixels(rows: rows)) }
            }
            for await (start, part) in group {
                px.replaceSubrange((start * W * 4)..<(start * W * 4 + part.count), with: part)
            }
        }
        let provider = CGDataProvider(data: Data(px) as CFData)!
        return CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }

    private func pixels(rows: Range<Int>) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: rows.count * W * 4)
        for row in rows {
            let fy = Double(H - 1 - row) + 0.5   // GL origin is bottom-left
            for cx in 0..<W {
                let col = color(fx: Double(cx) + 0.5, fy: fy)
                let o = ((row - rows.lowerBound) * W + cx) * 4
                out[o] = UInt8(min(max(col.x, 0), 1) * 255)
                out[o + 1] = UInt8(min(max(col.y, 0), 1) * 255)
                out[o + 2] = UInt8(min(max(col.z, 0), 1) * 255)
            }
        }
        return out
    }

    private static let ANGLE = -0.5934, COUNT = 7.0, PERSP = 1.35, AMP = 0.07, WAVE = 0.55, RANDOM = 0.55, DECAY = 2.0,
        LENGTH = 0.6, SPREAD = 0.5, REACH = 0.95, RELIEF = 0.5, VARY = 0.5, ACCENT = 0.6, LEVELS = 3.0, FADE = 0.35,
        LIGHT = 0.75, LIGHT_SPEED = 1.5, LIGHT_SIZE = 0.4, SHIMMER = 0.55

    private func Hf(_ x: Double, _ y: Double) -> Double {
        let px = x / Self.WAVE, py = y / Self.WAVE
        let s = 0.55 * sin(px * 3 + py * 1.1 - t * 0.6) + 0.35 * sin(-px * 1.4 + py * 3.3 - t * 0.43 + 1.7)
            + 0.12 * sin(px * 5.7 + py * 2.4 - t * 0.9 + 4)
        let qx = px * 1.1 + t * 0.05, qy = py * 1.1 - t * 0.03
        let wx = vn(qx * 0.8 + 3.1 + t * 0.02, qy * 0.8 + 3.1 + t * 0.02)
        let wy = vn(qx * 0.8 + 7.3 - t * 0.015, qy * 0.8 + 7.3 - t * 0.015)
        let n = (vn(qx + 1.2 * wx, qy + 1.2 * wy) + 0.5 * vn(qx * 1.9 + 5, qy * 1.9 + 5)) / 1.5
        return mixd(s, (n * 2 - 1) * 1.8, Self.RANDOM)
    }

    private func bar(_ i: Double, _ f: Double, _ u: Double, _ p: (Double, Double), _ h: Double) -> (Double, Double) {
        let r1 = h1(i), r2 = h1(i + 41.3), r3 = h1(i + 93.7)
        let c = (r1 - 0.5) * Self.SPREAD + 0.12 * sin(t * 0.22 + r2 * 6.283)
        let d = (u * xCompress - c) / (Self.LENGTH * (0.65 + 0.7 * r3))
        let env = exp(-d * d * 2.2)
        let len = ((p.0 * xCompress * 0.8) * (p.0 * xCompress * 0.8) + (p.1 * 1.05) * (p.1 * 1.05)).squareRoot()
        let form = 1 - smooth(Self.REACH * 0.45, Self.REACH, len)
        let a = exp(-f * Self.DECAY) * env * form * mixd(1, 0.45 + 0.75 * r2, Self.VARY) * min(max(1 + Self.RELIEF * h, 0.25), 1.5)
        return (a, 1 - env * form)
    }

    private func vvAt(_ fx: Double, _ fy: Double) -> (Double, Double, Double, (Double, Double)) {
        let ca = cos(Self.ANGLE), sa = sin(Self.ANGLE)
        let p = ((fx - center.0) / scale, (fy - center.1) / scale)
        let u = ca * p.0 + sa * p.1
        var v = -sa * p.0 + ca * p.1
        if v > vLimit { v = (exp(Self.PERSP * vLimit) - 1) / Self.PERSP + exp(Self.PERSP * vLimit) * (v - vLimit) }
        else { v = (exp(Self.PERSP * v) - 1) / Self.PERSP }
        let h = Hf(u, v)
        return ((v + h * Self.AMP) * Self.COUNT, u, h, p)
    }

    private func color(fx: Double, fy: Double) -> SIMD3<Double> {
        let (vv, u, h, p) = vvAt(fx, fy)
        let fw = abs(vvAt(fx + 1, fy).0 - vv) + abs(vvAt(fx, fy + 1).0 - vv)
        let i = floor(vv), f = vv - i
        let b0 = bar(i - 1, 1, u, p, h), b1 = bar(i, f, u, p, h)
        let k = smooth(0, fw * 1.5, f)
        let bx = mixd(b0.0, b1.0, k), by = mixd(b0.1, b1.1, k)
        let lt = t * Self.LIGHT_SPEED, ls = 1 / (Self.LIGHT_SIZE * Self.LIGHT_SIZE)
        let la = (0.75 * sin(lt * 0.31), 0.32 * sin(lt * 0.23 + 1)), lb = (0.7 * sin(lt * 0.19 + 2.2), 0.36 * cos(lt * 0.27 + 0.6))
        let qx = p.0 * xCompress
        let da = (qx - la.0) * (qx - la.0) + (p.1 - la.1) * (p.1 - la.1)
        let db = (qx - lb.0) * (qx - lb.0) + (p.1 - lb.1) * (p.1 - lb.1)
        let lg = exp(-da * ls) + 0.8 * exp(-db * ls * 1.3)
        var a = min(max(gain * bx * mixd(1, 0.3 + 1.25 * lg, Self.LIGHT), 0), 1)
        let gx = floor(fx / grain), gy = floor(fy / grain)
        let th = fract(hp(gx, gy) + Self.SHIMMER * t * (0.6 + 0.8 * hp(gx + 17, gy + 17)))
        let ad = floor(a * Self.LEVELS + th) / Self.LEVELS
        a = mixd(a, ad, mixd(1, 1 - smooth(0.25, 0.8, a), Self.FADE))
        let tk = min(max(by * 1.3, 0), 1) * Self.ACCENT
        let c1 = pal.c1 + (pal.tip - pal.c1) * tk
        if a < 0.33 { return pal.bg + (c1 - pal.bg) * (a / 0.33) }
        if a < 0.66 { return c1 + (pal.c2 - c1) * ((a - 0.33) / 0.33) }
        return pal.c2 + (pal.c3 - pal.c2) * min(max((a - 0.66) / 0.34, 0), 1)
    }
}

@inline(__always) nonisolated func fract(_ x: Double) -> Double { x - floor(x) }
@inline(__always) nonisolated func mixd(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
@inline(__always) nonisolated func smooth(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    let t = min(max((x - e0) / (e1 - e0), 0), 1); return t * t * (3 - 2 * t)
}
nonisolated func h1(_ n: Double) -> Double { fract(sin(n * 127.1 + 3.7) * 43758.5453) }
nonisolated func hp(_ x: Double, _ y: Double) -> Double {
    let qx = UInt32(truncatingIfNeeded: Int(x)), qy = UInt32(truncatingIfNeeded: Int(y))
    var n = (qx &* 1597334677) ^ (qy &* 3812015801)
    n = n &* 1597334677; n ^= n >> 16; n = n &* 2246822519; n ^= n >> 13
    return Double(n) / 4294967296
}
nonisolated func h2(_ x: Double, _ y: Double) -> Double {
    var px = fract(x * 123.34), py = fract(y * 456.21)
    let d = px * (px + 45.32) + py * (py + 45.32)
    px += d; py += d
    return fract(px * py)
}
nonisolated func vn(_ x: Double, _ y: Double) -> Double {
    let ix = floor(x), iy = floor(y), fx = x - ix, fy = y - iy
    let ux = fx * fx * fx * (fx * (fx * 6 - 15) + 10), uy = fy * fy * fy * (fy * (fy * 6 - 15) + 10)
    return mixd(mixd(h2(ix, iy), h2(ix + 1, iy), ux), mixd(h2(ix, iy + 1), h2(ix + 1, iy + 1), ux), uy)
}
