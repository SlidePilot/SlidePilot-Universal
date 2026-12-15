// Composes the App Store screenshots from the raw captures, the captions, the background and the layouts.
// Usage: compose --root <Tools/StoreScreenshots> --fixtures <Fixtures> --raw <raw captures> --out <folder>
//                [--lang en] [--device iphone] [--frame presenter]   (each repeatable; default: all)
import AppKit

func run() async throws {
    // Line-buffered, so make-screenshots.sh sees each "wrote" line while it renders into a log.
    setvbuf(stdout, nil, _IOLBF, 0)
    var options: [String: [String]] = [:]
    var args = CommandLine.arguments.dropFirst()
    while let key = args.popFirst() {
        guard key.hasPrefix("--"), let value = args.popFirst() else { throw ComposeError("bad argument \(key)") }
        options[String(key.dropFirst(2)), default: []].append(value)
    }
    func path(_ key: String) throws -> URL {
        guard let v = options[key]?.last else { throw ComposeError("missing --\(key)") }
        return URL(fileURLWithPath: v).standardizedFileURL
    }
    let root = try path("root"), fixtures = try path("fixtures"), raw = try path("raw"), out = try path("out")

    let layouts = try decode(Layouts.self, root.appendingPathComponent("layouts.json"))
    let background = try decode(Background.self, root.appendingPathComponent("background.json"))
    theme = Theme(ink: color(background.ink), secondaryInk: color(background.secondaryInk), accent: color(background.accent))
    let captionDir = root.appendingPathComponent("captions")
    let languages = try options["lang"] ?? FileManager.default.contentsOfDirectory(atPath: captionDir.path)
        .filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()

    var written = 0
    for lang in languages {
        let captions = try decode([String: Caption].self, captionDir.appendingPathComponent("\(lang).json"))
        for device in layouts.devices where options["device"]?.contains(device.folder) ?? true {
            let dir = out.appendingPathComponent("\(device.folder)-\(lang)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            theme.screenFill = color(device.screenFill ?? "000000")
            theme.duo = device.handheld == "duo"
            for (index, id) in layouts.frames.enumerated() where options["frame"]?.contains(id) ?? true {
                guard let frame = device.frames[id] else { throw ComposeError("\(device.folder): no layout for \(id)") }
                guard let caption = captions[id] else { throw ComposeError("captions/\(lang).json: no entry \(id)") }
                let shots = frame.shots.map {
                    $0.replacingOccurrences(of: "{raw}", with: raw.path)
                        .replacingOccurrences(of: "{fixtures}", with: fixtures.path)
                        .replacingOccurrences(of: "{lang}", with: lang)
                }
                let job = Job(name: "\(device.prefix)-\(lang)-\(index + 1)-\(id)", width: device.width, height: device.height,
                              frame: frame.merged(over: layouts.shared[id]), caption: caption, shots: shots,
                              pano: (index, layouts.frames.count))
                let image = try await render(job, background: background)
                let url = dir.appendingPathComponent(job.name + ".png")
                guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                    throw ComposeError("\(job.name): PNG encoding failed")
                }
                try png.write(to: url)
                written += 1
                print("wrote", url.path)
            }
        }
    }
    print("\(written) images in \(out.path)")
}

do {
    try await run()
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
