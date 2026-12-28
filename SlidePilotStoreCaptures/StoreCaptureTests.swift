import XCTest

/// Raw iPhone and iPad captures for the App Store screenshots (STORE-03), in the language
/// of the test plan configuration. Each test opens the store fixture from the document
/// browser ("On My iPhone/iPad › SlidePilot Fixtures", copied by `scripts/sim-copy-fixtures.sh`)
/// in a debug scene (`StoreDemoScene`) and attaches a screenshot named `<device>-<lang>-<frame>`.
/// `Tools/StoreScreenshots/capture-ios.sh` runs them per device and exports the images.
///
/// UI tests need XCTest: Swift Testing cannot drive an app.
final class StoreCaptureTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// The device prefix of the raw captures, from the screen's pixel size: iphone, duo-out,
    /// duo-in or ipad.
    @MainActor private func device(of screenshot: XCUIScreenshot) -> String {
        let image = screenshot.image
        let pixels = Set([Int(image.size.width * image.scale), Int(image.size.height * image.scale)])
        if pixels == [1398, 2034] { return "duo-out" }
        if pixels == [2007, 2853] || pixels == [2006, 2852] { return "duo-in" }
        return UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    }

    /// A screenshot of the lit screen: the iPhone Duo has two, and the folded one stays black.
    @MainActor private func screenshot() -> XCUIScreenshot {
        let shots = XCUIScreen.screens.map { $0.screenshot() }
        return shots.max { Self.brightness(of: $0) < Self.brightness(of: $1) } ?? XCUIScreen.main.screenshot()
    }

    @MainActor private static func brightness(of screenshot: XCUIScreenshot) -> Int {
        guard let cgImage = screenshot.image.cgImage else { return 0 }
        var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 8, height: 8))
            return true
        }
        return drawn ? pixels.reduce(0) { $0 + Int($1) } : 0
    }

    private var language: String {
        // "en-US" is the plan's "en", but Brazilian Portuguese stays "pt-BR".
        let preferred = Locale.preferredLanguages.first ?? "en"
        return Self.regions.keys.first { preferred == $0 || preferred.hasPrefix($0 + "-") } ?? "en"
    }

    /// The store languages (`captions/<lang>.json`) and the region each one is captured in.
    private static let regions = [
        "en": "US", "de": "DE", "fr": "FR", "es": "ES", "pt-BR": "BR", "ja": "JP", "it": "IT",
    ]

    /// The presenter layout of each device: the iPhone portrait, the iPad and the unfolded Duo landscape.
    @MainActor private var presenterLayout: String {
        device(of: screenshot()) == "iphone" ? "double:current,notes,next" : "tripleLeft:next,notes,current"
    }

    /// The frames each device captures: the folded Duo only shows the remote, the others the app.
    @MainActor private func require(_ frame: String) throws {
        let device = device(of: screenshot())
        let frames = ["iphone": ["presenter", "draw", "navigator", "remote"], "duo-out": ["remote"]][device]
            ?? ["presenter", "draw", "navigator"]
        try XCTSkipUnless(frames.contains(frame), "The \(device) captures do not include \(frame).")
    }

    @MainActor func testPresenter() throws {
        try require("presenter")
        let app = launch(scene: "presenter", layout: presenterLayout)
        try openStoreFixture(in: app)
        capture(app, frame: "presenter")
    }

    @MainActor func testDraw() throws {
        try require("draw")
        let app = launch(scene: "draw", layout: "single")
        try openStoreFixture(in: app)
        capture(app, frame: "draw")
    }

    @MainActor func testNavigator() throws {
        try require("navigator")
        let app = launch(scene: "navigator", layout: presenterLayout, extra: ["-navigatorStyle", "grid"])
        try openStoreFixture(in: app)
        capture(app, frame: "navigator")
    }

    /// The remote on the iPhone or the folded Duo, controlling the demo device of `RemoteDemoHost`.
    @MainActor func testRemote() throws {
        try require("remote")
        let pdf = try XCTUnwrap(Bundle(for: Self.self).path(forResource: "store-\(language)", ofType: "pdf", inDirectory: "Fixtures"))
        let app = launch(scene: nil, layout: nil, extra: ["-SlidePilotDemoRemote", pdf])
        // "Control Another Device…" in the browser, in the store languages.
        let titles = [
            "Control Another Device…", "Anderes Gerät steuern\u{00A0}…", "Contrôler un autre appareil…",
            "Controlar otro dispositivo…", "Controlar Outro Dispositivo…", "別のデバイスを制御…",
            "Controlla un altro dispositivo…",
        ]
        let control = app.buttons.matching(NSPredicate(format: "label IN %@", titles)).firstMatch
        progress("Opening Control Another Device")
        XCTAssertTrue(control.waitForExistence(timeout: 10))
        control.tap()
        progress("Connecting to the demo iPad")
        let demoDevice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'iPad Pro 13-inch'")).firstMatch
        // The app reconnects to the device it controlled last: then the remote shows without the list.
        // The remote names the device it controls in a text, not a button.
        let remote = app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH 'iPad Pro 13-inch' AND elementType != %d", XCUIElement.ElementType.button.rawValue)).firstMatch
        let deadline = Date.now.addingTimeInterval(10)
        while !demoDevice.exists, !remote.exists, Date.now < deadline { _ = remote.waitForExistence(timeout: 1) }
        XCTAssertTrue(demoDevice.exists || remote.exists)
        if demoDevice.exists {
            demoDevice.tap()
            // A new pairing shows the code; the demo device accepted it already.
            let alert = app.alerts.firstMatch
            if alert.waitForExistence(timeout: 5) {
                alert.buttons.element(boundBy: alert.buttons.count - 1).tap()
            }
            // The device lists its open presentations; open the store fixture.
            let presentation = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "store-\(language)")).firstMatch
            progress("Opening store-\(language) on the demo iPad")
            if presentation.waitForExistence(timeout: 10) { presentation.tap() }
        }
        capture(app, frame: "remote", wait: 6)
    }

    // MARK: - Helpers

    @MainActor private func launch(scene: String?, layout: String?, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // After a stop (e.g. a landscape Duo) the other tests of this run would fail the same way:
        // fail at once instead of launching the app again.
        if let reason = Self.stopReason {
            XCTFail("Not run: \(reason)")
        }
        let region = Self.regions[language] ?? "US"
        app.launchArguments += [
            "-AppleLanguages", "(\(language))", "-AppleLocale", "\(language.prefix(2))_\(region)",
            "-SlidePilotDemoClock", "9:41", "-SlidePilotProStatus", "unlocked",
        ]
        if let scene { app.launchArguments += ["-SlidePilotDemoScene", scene] }
        if let layout { app.launchArguments += ["-SlidePilotDemoLayout", layout] }
        app.launchArguments += extra
        progress("Launching SlidePilot for the \(scene ?? "remote") capture")
        // The iPad captures are landscape and the iPhone ones portrait, as in 2.1.
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        // Simulator ignores the orientation above on the iPhone Duo: the unfolded one must be
        // landscape, the folded one portrait. Stop with what to do instead of capturing the wrong layout.
        progress("Checking the orientation")
        let shot = screenshot()
        let device = device(of: shot)
        // The app can keep a window on the Duo's other display: check the one on the lit display,
        // whose size (either way round) is the screenshot's.
        let lit = shot.image.size
        let window = app.windows.allElementsBoundByIndex.map(\.frame).first {
            let (a, b) = (min($0.width, $0.height), max($0.width, $0.height))
            return abs(a - min(lit.width, lit.height)) < 4 && abs(b - max(lit.width, lit.height)) < 4
        } ?? app.windows.firstMatch.frame
        if device.hasPrefix("duo-"), (window.width > window.height) != (device == "duo-in") {
            let (state, want) = device == "duo-in" ? ("unfolded", "landscape") : ("folded", "portrait")
            stop("The \(state) iPhone Duo is not \(want). Turn it to \(want) in Device Hub (Rotate Left or Right), then run again.")
        }
        return app
    }

    /// Opens `store-<lang>.pdf` from wherever the document browser shows: the fixtures
    /// folder, its parent or a location list.
    @MainActor private func openStoreFixture(in app: XCUIApplication) throws {
        let files = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "store-\(language),"))
        let folder = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'SlidePilot Fixtures,'")).firstMatch
        let onMyDevice = app.cells.matching(NSPredicate(format: "identifier CONTAINS 'LocalStorage'")).firstMatch
        let back = app.buttons["BackButton"].firstMatch
        let anyPDF = app.cells.matching(NSPredicate(format: "identifier ENDSWITH ', pdf'")).firstMatch
        // The browser may open in Recents, which can list other PDFs: go to Browse first. Its tab
        // button shows a folder symbol; the back button can be labeled "Browse" too.
        let browse = app.buttons.containing(NSPredicate(format: "identifier BEGINSWITH 'folder'"))
            .matching(NSPredicate(format: "identifier != 'BackButton'")).firstMatch
        // Last resort, e.g. when the browser starts in an unexpected folder: its search.
        let search = app.buttons.matching(NSPredicate(format: "label IN %@", ["Search", "Suchen", "Rechercher", "Buscar", "Búsqueda", "Busca", "検索", "Cerca"])).firstMatch
        // The browser can start in the app's own, empty "SlidePilot" folder, where Back does
        // nothing: its title menu leads up to On My iPhone/iPad.
        let titleMenu = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].buttons
            .matching(NSPredicate(format: "label BEGINSWITH 'SlidePilot,'")).firstMatch
        let parents = ["iPhone", "iPad"].flatMap { device in
            ["On My ", "Auf meinem ", "Sur mon ", "En mi ", "No Meu ", "Su ", ""].map { $0 + device } + ["この\(device)内"]
        }
        let parent = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", parents))
            .matching(NSPredicate(format: "elementType == %d OR elementType == %d", XCUIElement.ElementType.button.rawValue,
                                  XCUIElement.ElementType.menuItem.rawValue)).firstMatch
        var swipes = 0
        var searched = false
        progress("Looking for store-\(language).pdf in the document browser")
        for attempt in 0..<16 {
            // Search results lie over the folder, which stays in the tree: the last match is the visible one.
            let file = files.element(boundBy: max(files.count - 1, 0))
            // Tap only above the tab bar, which covers the bottom of the folder.
            // Tap the thumbnail at the top of the cell, once it is clear of the phone's tab bar.
            let tabBar: CGFloat = UIDevice.current.userInterfaceIdiom == .phone ? 130 : 0
            if file.waitForExistence(timeout: 3), file.frame.minY + file.frame.height * 0.25 < app.frame.maxY - tabBar {
                progress("Opening store-\(language).pdf")
                file.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
                // A tap while the folder still scrolls only stops it; then tap again.
                if file.waitForNonExistence(timeout: 5) { return }
                continue
            }
            // The file can sit at the very bottom of a short screen (the folded Duo), where
            // scrolling cannot lift it: then search, which lists it at the top.
            let stuckLow = file.exists && swipes >= 5
            if attempt >= 8 || stuckLow, !searched, search.exists {
                progress("Searching for store-\(language) in the document browser")
                searched = true
                search.tap()
                let field = app.searchFields.firstMatch
                if field.waitForExistence(timeout: 5) {
                    field.tap()
                    field.typeText("store-\(language)")
                    // The suggestion list ("Name contains …") covers the results and hides them
                    // from the accessibility tree: pick the suggestion, which closes the list.
                    let suggestion = app.buttons.matching(NSPredicate(
                        format: "label CONTAINS %@ AND NOT (label BEGINSWITH %@)", "store-\(language)", "store-")).firstMatch
                    if suggestion.waitForExistence(timeout: 3) { suggestion.tap() }
                }
            } else if browse.exists, !browse.isSelected, !searched {
                progress("Switching to Browse in the document browser")
                browse.tap()
                swipes = 0
            } else if anyPDF.exists, swipes < 5 {
                // Inside the fixtures folder: the file is further down.
                progress("Scrolling to store-\(language).pdf")
                app.collectionViews.firstMatch.swipeUp()
                swipes += 1
                Thread.sleep(forTimeInterval: 1)
            } else if folder.exists {
                progress("Opening the SlidePilot Fixtures folder")
                folder.tap()
            } else if onMyDevice.exists {
                progress("Opening On My \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")")
                onMyDevice.tap()
            } else if titleMenu.exists {
                progress("Going up to On My \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")")
                titleMenu.tap()
                if parent.waitForExistence(timeout: 3) {
                    parent.tap()
                } else {
                    // No such entry: close the menu by tapping the title area above the browser.
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()
                }
            } else if back.exists {
                progress("Going back in the document browser")
                back.tap()
            }
        }
        save(screenshot(), frame: "not-found")
        if let folder = Self.rawFolder {
            try? app.debugDescription.write(toFile: folder + "/not-found.txt", atomically: true, encoding: .utf8)
        }
        stop("store-\(language).pdf was not found in the document browser (see the not-found screenshot and not-found.txt in the raw folder).")
    }

    /// The reason of a stop in this test run (one test plan configuration).
    @MainActor private static var stopReason: String?

    /// Fails the test, makes the following tests of this run fail at once, and leaves the reason
    /// in `capture-error.txt` of the raw folder, which capture-ios.sh prints: xcodebuild -quiet
    /// names only the failing test.
    @MainActor private func stop(_ reason: String) {
        Self.stopReason = reason
        if let folder = Self.rawFolder {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? (reason + "\n").write(toFile: folder + "/capture-error.txt", atomically: true, encoding: .utf8)
        }
        XCTFail(reason)
    }

    /// The PNG of a screenshot as the screen shows it: in landscape, screenshots keep the
    /// device's portrait pixels with the status bar on the right, so turn them a quarter.
    /// How many quarter turns clockwise the app appears turned in a screenshot (0–3). The iPhone Duo
    /// keeps the orientation set in Device Hub, and its screenshots can come out turned although the
    /// app is upright, while XCUIDevice still reports portrait. So look where the icon buttons' ink
    /// is: at their frames, or turned by a quarter, half or three quarters.
    @MainActor private static func quarterTurns(of screenshot: XCUIScreenshot, app: XCUIApplication) -> Int {
        guard let cgImage = screenshot.image.cgImage, let root = try? app.snapshot() else { return 0 }
        // The window's frame is in the app's own (turned) coordinates, like its buttons; the app's
        // frame can stay in the screen's.
        let bounds = root.children.first { $0.elementType == .window }?.frame ?? root.frame
        let width = cgImage.width / 4, height = cgImage.height / 4
        guard width > 0, height > 0, bounds.width > 0, bounds.height > 0 else { return 0 }
        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        // Dark pixels in a rect given as fractions of the image (row 0 is its top). Only dark ones:
        // a dimmed (gray) background must not count as ink.
        func ink(x: Double, y: Double, w: Double, h: Double) -> Int {
            let x0 = max(0, Int(x * Double(width))), x1 = min(width, Int((x + w) * Double(width)))
            let y0 = max(0, Int(y * Double(height))), y1 = min(height, Int((y + h) * Double(height)))
            guard x0 < x1, y0 < y1 else { return 0 }
            var sum = 0
            for row in y0..<y1 { for col in x0..<x1 where pixels[row * width + col] < 96 { sum += 1 } }
            return sum
        }
        var buttons: [CGRect] = []
        func collect(_ element: XCUIElementSnapshot) {
            let frame = element.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            // Only icon buttons: slide thumbnails are buttons too and carry ink wherever they sit.
            if element.elementType == .button, !frame.isEmpty, frame.width <= 80, frame.height <= 80 { buttons.append(frame) }
            element.children.forEach(collect)
        }
        collect(root)
        let sameAspect = (cgImage.width > cgImage.height) == (bounds.width > bounds.height)
        var best = 0, bestInk = -1
        for turns in (sameAspect ? [0, 2] : [1, 3]) {
            var total = 0
            for f in buttons {
                // The button's rect as fractions of the app, then where a turned app puts it.
                let x = f.minX / bounds.width, y = f.minY / bounds.height
                let w = f.width / bounds.width, h = f.height / bounds.height
                switch turns {
                case 0: total += ink(x: x, y: y, w: w, h: h)
                case 1: total += ink(x: 1 - y - h, y: x, w: h, h: w)
                case 2: total += ink(x: 1 - x - w, y: 1 - y - h, w: w, h: h)
                default: total += ink(x: y, y: 1 - x - w, w: h, h: w)
                }
            }
            if total > bestInk { best = turns; bestInk = total }
        }
        return best
    }

    @MainActor private static func upright(_ screenshot: XCUIScreenshot, quarterTurns: Int = 0) -> Data {
        let image = screenshot.image
        if quarterTurns != 0, let cgImage = image.cgImage {
            // Turn back: the orientation says how to turn the pixels for display.
            let turned = UIImage(cgImage: cgImage, scale: 1, orientation: [.up, .left, .down, .right][quarterTurns % 4])
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: turned.size, format: format).pngData { _ in
                turned.draw(in: CGRect(origin: .zero, size: turned.size))
            }
        }
        guard UIDevice.current.userInterfaceIdiom == .pad, XCUIDevice.shared.orientation.isLandscape, let cgImage = image.cgImage,
              cgImage.width < cgImage.height else { return screenshot.pngRepresentation }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: cgImage.height, height: cgImage.width)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            let cg = context.cgContext
            // Counterclockwise: the right edge (the status bar) becomes the top.
            cg.translateBy(x: 0, y: size.height)
            cg.rotate(by: -.pi / 2)
            cg.translateBy(x: 0, y: CGFloat(cgImage.height))
            cg.scaleBy(x: 1, y: -1)
            cg.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        }
    }

    @MainActor private func capture(_ app: XCUIApplication, frame: String, wait: TimeInterval = 4) {
        // The scene is applied a second after the document opens; let the slides render.
        progress("Waiting for the \(frame) scene to render")
        Thread.sleep(forTimeInterval: wait)
        progress("Saving the \(frame) capture")
        let shot = screenshot()
        save(shot, frame: frame, quarterTurns: device(of: shot).hasPrefix("duo-") ? Self.quarterTurns(of: shot, app: app) : 0)
    }

    /// Tells make-screenshots.sh what the test is doing: it shows `capture-activity.txt` of the
    /// raw folder as its live line.
    private func progress(_ text: String) {
        guard let folder = Self.rawFolder else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? (text + "\n").write(toFile: folder + "/capture-activity.txt", atomically: true, encoding: .utf8)
    }

    /// capture-ios.sh passes its raw folder as TEST_RUNNER_STORE_RAW_DIR; the test plan has a default.
    private static var rawFolder: String? {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["STORE_RAW_DIR"] ?? environment["STORE_RAW"], !folder.isEmpty else { return nil }
        return folder
    }

    /// Writes `<device>-<lang>-<frame>.png` into `STORE_RAW` (set by the test plan) and
    /// attaches it to the result.
    @MainActor private func save(_ screenshot: XCUIScreenshot, frame: String, quarterTurns: Int = 0) {
        let name = "\(device(of: screenshot))-\(language)-\(frame)"
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let folder = Self.rawFolder else { return }
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? Self.upright(screenshot, quarterTurns: quarterTurns).write(to: url.appendingPathComponent("\(name).png"))
    }
}
