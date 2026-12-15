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
        String((Locale.preferredLanguages.first ?? "en").prefix(2))
    }

    /// The presenter layout of each device, as in 2.1.
    @MainActor private var presenterLayout: String {
        switch device(of: screenshot()) {
        case "iphone": "double:current,notes,next"
        case "duo-out", "duo-in": "tripleLeft:notes,next,current"
        default: "tripleLeft:next,notes,current"
        }
    }

    @MainActor func testPresenter() throws {
        let app = launch(scene: "presenter", layout: presenterLayout)
        try openStoreFixture(in: app)
        capture(app, frame: "presenter")
    }

    @MainActor func testDraw() throws {
        let app = launch(scene: "draw", layout: "single")
        try openStoreFixture(in: app)
        capture(app, frame: "draw")
    }

    @MainActor func testNavigator() throws {
        let app = launch(scene: "navigator", layout: presenterLayout, extra: ["-navigatorStyle", "grid"])
        try openStoreFixture(in: app)
        capture(app, frame: "navigator")
    }

    /// The remote on the iPhone, controlling the demo device of `RemoteDemoHost`.
    @MainActor func testRemote() throws {
        try XCTSkipUnless(device(of: screenshot()) == "iphone", "The remote frame uses the iPhone capture only.")
        let pdf = try XCTUnwrap(Bundle(for: Self.self).path(forResource: "store-\(language)", ofType: "pdf", inDirectory: "Fixtures"))
        let app = launch(scene: nil, layout: nil, extra: ["-SlidePilotDemoRemote", pdf])
        // "Control Another Device…" in the browser, in the app's three languages.
        let titles = ["Control Another Device…", "Anderes Gerät steuern\u{00A0}…", "Contrôler un autre appareil…"]
        let control = app.buttons.matching(NSPredicate(format: "label IN %@", titles)).firstMatch
        progress("Opening Control Another Device")
        XCTAssertTrue(control.waitForExistence(timeout: 10))
        control.tap()
        progress("Connecting to the demo iPad")
        let demoDevice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'iPad Pro 13-inch'")).firstMatch
        XCTAssertTrue(demoDevice.waitForExistence(timeout: 10))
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
        let region = ["en": "US", "de": "DE", "fr": "FR"][language] ?? "US"
        app.launchArguments += [
            "-AppleLanguages", "(\(language))", "-AppleLocale", "\(language)_\(region)",
            "-SlidePilotDemoClock", "9:41", "-SlidePilotProStatus", "unlocked",
        ]
        if let scene { app.launchArguments += ["-SlidePilotDemoScene", scene] }
        if let layout { app.launchArguments += ["-SlidePilotDemoLayout", layout] }
        app.launchArguments += extra
        progress("Launching SlidePilot for the \(scene ?? "remote") capture")
        // The iPad captures are landscape and the iPhone ones portrait, as in 2.1.
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        // Simulator ignores the orientation above on the iPhone Duo, which can start wide after
        // folding or unfolding: stop with what to do instead of capturing the wrong layout.
        progress("Checking the orientation")
        let window = app.windows.firstMatch.frame
        let device = device(of: screenshot())
        if device.hasPrefix("duo-"), window.width > window.height {
            let state = device == "duo-in" ? "unfolded" : "folded"
            stop("The \(state) iPhone Duo is landscape. Turn it to portrait in Device Hub (Rotate Left or Right), then run again.")
        }
        return app
    }

    /// Opens `store-<lang>.pdf` from wherever the document browser shows: the fixtures
    /// folder, its parent or a location list.
    @MainActor private func openStoreFixture(in app: XCUIApplication) throws {
        let file = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "store-\(language),")).firstMatch
        let folder = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'SlidePilot Fixtures,'")).firstMatch
        let onMyDevice = app.cells.matching(NSPredicate(format: "identifier CONTAINS 'LocalStorage'")).firstMatch
        let back = app.buttons["BackButton"].firstMatch
        let anyPDF = app.cells.matching(NSPredicate(format: "identifier ENDSWITH ', pdf'")).firstMatch
        // The browser may open in Recents, which can list other PDFs: go to Browse first. Its tab
        // button shows a folder symbol; the back button can be labeled "Browse" too.
        let browse = app.buttons.containing(NSPredicate(format: "identifier BEGINSWITH 'folder'"))
            .matching(NSPredicate(format: "identifier != 'BackButton'")).firstMatch
        // Last resort, e.g. when the browser starts in an unexpected folder: its search.
        let search = app.buttons.matching(NSPredicate(format: "label IN %@", ["Search", "Suchen", "Rechercher"])).firstMatch
        // The browser can start in the app's own, empty "SlidePilot" folder, where Back does
        // nothing: its title menu leads up to On My iPhone/iPad.
        let titleMenu = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].buttons
            .matching(NSPredicate(format: "label BEGINSWITH 'SlidePilot,'")).firstMatch
        let parents = ["On My iPhone", "Auf meinem iPhone", "Sur mon iPhone", "On My iPad", "Auf meinem iPad", "Sur mon iPad"]
        let parent = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", parents))
            .matching(NSPredicate(format: "elementType == %d OR elementType == %d", XCUIElement.ElementType.button.rawValue,
                                  XCUIElement.ElementType.menuItem.rawValue)).firstMatch
        var swipes = 0
        var searched = false
        progress("Looking for store-\(language).pdf in the document browser")
        for attempt in 0..<14 {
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
            let stuckLow = file.exists && swipes >= 3
            if attempt >= 6 || stuckLow, !searched, search.exists {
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
            } else if anyPDF.exists, swipes < 3 {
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
    /// Whether a screenshot shows the app upside down. The iPhone Duo keeps the orientation set
    /// in Device Hub: turned upside down, its screenshots come out upside down although the app
    /// stays upright, and XCUIDevice still reports portrait. So look where the icon buttons' ink is:
    /// at their frames, or half a turn away.
    @MainActor private static func isUpsideDown(_ screenshot: XCUIScreenshot, app: XCUIApplication) -> Bool {
        guard let cgImage = screenshot.image.cgImage, let root = try? app.snapshot() else { return false }
        let bounds = root.frame
        let width = cgImage.width / 4, height = cgImage.height / 4
        guard width > 0, height > 0, bounds.width > 0, bounds.height > 0 else { return false }
        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }
        let scaleX = Double(width) / bounds.width, scaleY = Double(height) / bounds.height
        // Row 0 of the bitmap is the top of the image.
        func ink(_ rect: CGRect) -> Int {
            let x0 = max(0, Int(rect.minX * scaleX)), x1 = min(width, Int(rect.maxX * scaleX))
            let y0 = max(0, Int(rect.minY * scaleY)), y1 = min(height, Int(rect.maxY * scaleY))
            guard x0 < x1, y0 < y1 else { return 0 }
            var sum = 0
            // Count dark pixels only: a dimmed (gray) background must not count as ink.
            for y in y0..<y1 { for x in x0..<x1 where pixels[y * width + x] < 96 { sum += 1 } }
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
        var atFrames = 0, turned = 0
        for frame in buttons {
            atFrames += ink(frame)
            turned += ink(CGRect(x: bounds.width - frame.maxX, y: bounds.height - frame.maxY,
                                 width: frame.width, height: frame.height))
        }
        return turned > atFrames * 2
    }

    @MainActor private static func upright(_ screenshot: XCUIScreenshot, upsideDown: Bool = false) -> Data {
        let image = screenshot.image
        if upsideDown, let cgImage = image.cgImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let size = CGSize(width: cgImage.width, height: cgImage.height)
            return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
                // UIKit's context is flipped against Core Graphics: drawing the image unflipped
                // turns it by half a turn together with the mirror below.
                let cg = context.cgContext
                cg.translateBy(x: size.width, y: 0)
                cg.scaleBy(x: -1, y: 1)
                cg.draw(cgImage, in: CGRect(origin: .zero, size: size))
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
        save(shot, frame: frame, upsideDown: device(of: shot).hasPrefix("duo-") && Self.isUpsideDown(shot, app: app))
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
    @MainActor private func save(_ screenshot: XCUIScreenshot, frame: String, upsideDown: Bool = false) {
        let name = "\(device(of: screenshot))-\(language)-\(frame)"
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let folder = Self.rawFolder else { return }
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? Self.upright(screenshot, upsideDown: upsideDown).write(to: url.appendingPathComponent("\(name).png"))
    }
}
