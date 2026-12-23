import CoreGraphics
import Foundation
import PDFKit
import Testing

/// Builds small PDFs in memory, so the tests need no files on disk.
enum TestPDF {
    /// 4:3 Beamer page size in points.
    static let pageSize = CGSize(width: 362.8, height: 272.1)

    /// Every page has its left half red and its right half blue (unrotated), so tests can
    /// check which part of a page was rendered.
    static func make(
        pages: Int,
        size: CGSize = pageSize,
        userPassword: String? = nil,
        ownerPassword: String? = nil
    ) -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: size)
        var info: [CFString: Any] = [:]
        if let userPassword {
            info[kCGPDFContextUserPassword] = userPassword
            info[kCGPDFContextOwnerPassword] = ownerPassword ?? userPassword
        } else if let ownerPassword {
            info[kCGPDFContextOwnerPassword] = ownerPassword
            info[kCGPDFContextAllowsCopying] = false
        }
        guard
            let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary)
        else { return Data() }
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height))
            context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height))
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// Empty pages with `pageLabels` as the catalog's `/PageLabels`, written by hand, as
    /// neither CoreGraphics nor PDFKit writes label trees. `objects` come after the pages, so
    /// the first one is object `pages + 3`.
    static func make(pages: Int, pageLabels: String, objects: [String] = []) -> Data {
        let pageObjects = (0..<pages).map { _ in "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 362.8 272.1] >>" }
        let kids = (0..<pages).map { "\($0 + 3) 0 R" }.joined(separator: " ")
        let all = [
            "<< /Type /Catalog /Pages 2 0 R /PageLabels \(pageLabels) >>",
            "<< /Type /Pages /Kids [\(kids)] /Count \(pages) >>",
        ] + pageObjects + objects
        // ASCII only, so string lengths are byte offsets.
        var text = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (index, object) in all.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = text.utf8.count
        text += "xref\n0 \(all.count + 1)\n0000000000 65535 f \n"
        for offset in offsets {
            text += String(format: "%010d 00000 n \n", offset)
        }
        text += "trailer\n<< /Size \(all.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(text.utf8)
    }

    /// Sets `/Rotate` of each page, like a PDF that was saved rotated.
    static func rotating(_ data: Data, by rotations: [Int]) throws -> Data {
        let document = try #require(PDFDocument(data: data))
        for (index, rotation) in rotations.enumerated() {
            document.page(at: index)?.rotation = rotation
        }
        return try #require(document.dataRepresentation())
    }
}

/// Reads pixels of rendered images.
enum PixelProbe {
    enum Color: Equatable {
        case red, blue, white, other
    }

    /// The color at a point given as a fraction of the image, origin top left.
    static func color(of image: CGImage, atUnit point: CGPoint) -> Color {
        guard let (r, g, b) = rgb(of: image, atUnit: point) else { return .other }
        switch (r, g, b) {
        case (200..., ..<60, ..<60): return .red
        case (..<60, ..<60, 200...): return .blue
        case (220..., 220..., 220...): return .white
        default: return .other
        }
    }

    /// Red, green and blue (0…255) at a point given as a fraction of the image, origin top left.
    static func rgb(of image: CGImage, atUnit point: CGPoint) -> (Int, Int, Int)? {
        var pixel: [UInt8] = [0, 0, 0, 0]
        let drawn = pixel.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            let x = point.x * CGFloat(image.width)
            let y = (1 - point.y) * CGFloat(image.height)
            context.draw(image, in: CGRect(x: -x, y: -y, width: CGFloat(image.width), height: CGFloat(image.height)))
            return true
        }
        guard drawn else { return nil }
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }
}
