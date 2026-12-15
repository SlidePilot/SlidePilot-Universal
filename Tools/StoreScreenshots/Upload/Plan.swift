// Which images go into which App Store Connect screenshot set (STORE-04).
// Reads layouts.json: a device with an "appStore" entry has a slot, "appStoreLocales" maps
// the caption languages to App Store Connect locales.
import Foundation
import ImageIO

struct UploadLayouts: Decodable {
    struct Slot: Decodable {
        var platform: String
        var displayType: String
    }
    struct Device: Decodable {
        var folder: String
        var prefix: String
        var width: Int
        var height: Int
        var appStore: Slot?
    }
    var frames: [String]
    var appStoreLocales: [String: String]
    var devices: [Device]
}

/// One screenshot set to replace: the images of one device in one language, in App Store order.
struct SetPlan {
    var folder: String
    var lang: String
    var locale: String
    var platform: String
    var displayType: String
    var images: [URL]

    var name: String { "\(folder)-\(lang)" }
}

struct UploadError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

/// Finds the rendered images of every device with a slot and checks count and pixel size.
/// Devices whose folders are all missing are skipped (their slots stay untouched); a device
/// with only some languages is an error, so a run never leaves the languages out of step.
func makePlan(layouts: UploadLayouts, images root: URL, devices filter: [String]?) throws -> (sets: [SetPlan], skipped: [String]) {
    let fm = FileManager.default
    var sets: [SetPlan] = [], skipped: [String] = []
    let langs = layouts.appStoreLocales.keys.sorted()
    if let filter {
        let known = Set(layouts.devices.filter { $0.appStore != nil }.map(\.folder))
        for name in filter where !known.contains(name) {
            throw UploadError("--device \(name): no App Store slot in layouts.json (known: \(known.sorted().joined(separator: ", ")))")
        }
    }
    for device in layouts.devices {
        guard let slot = device.appStore else {
            skipped.append("\(device.folder) (no App Store slot in layouts.json)")
            continue
        }
        if let filter, !filter.contains(device.folder) { continue }
        let dirs = langs.map { root.appendingPathComponent("\(device.folder)-\($0)") }
        let present = dirs.filter { fm.fileExists(atPath: $0.path) }
        if present.isEmpty {
            if filter != nil { throw UploadError("\(device.folder): no images in \(root.path)") }
            skipped.append("\(device.folder) (no images)")
            continue
        }
        for (lang, dir) in zip(langs, dirs) {
            guard fm.fileExists(atPath: dir.path) else {
                throw UploadError("\(device.folder): \(dir.lastPathComponent) is missing, but other languages are there")
            }
            let images = try layouts.frames.enumerated().map { index, frame in
                let url = dir.appendingPathComponent("\(device.prefix)-\(lang)-\(index + 1)-\(frame).png")
                guard fm.fileExists(atPath: url.path) else { throw UploadError("missing \(url.path)") }
                let size = try pixelSize(of: url)
                guard size == (device.width, device.height) else {
                    throw UploadError("\(url.lastPathComponent) is \(size.0)×\(size.1), expected \(device.width)×\(device.height)")
                }
                return url
            }
            sets.append(SetPlan(folder: device.folder, lang: lang, locale: layouts.appStoreLocales[lang]!,
                                platform: slot.platform, displayType: slot.displayType, images: images))
        }
    }
    return (sets, skipped)
}

private func pixelSize(of url: URL) throws -> (Int, Int) {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
    else { throw UploadError("\(url.lastPathComponent): not a readable image") }
    // App Store Connect rejects images with an alpha channel.
    if props[kCGImagePropertyHasAlpha] as? Bool == true { throw UploadError("\(url.lastPathComponent) has an alpha channel") }
    return (w, h)
}
