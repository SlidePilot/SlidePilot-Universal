import PDFKit
// The memberwise init of SyncStatus, for the fixed sync states of Stored Document Data.
@testable import SlidePilotCore
import SwiftUI
import Testing
@testable import SlidePilot

/// Mac screenshots for PRs, rendered by the app itself (see `WindowSnapshot`).
///
/// Not part of the default test plan. Run the `SlidePilotMacSnapshots` scheme and
/// export the PNGs with `scripts/export-mac-snapshots.py`.
/// Use fixtures only, never personal documents.
@Suite(.serialized)
struct MacSnapshots {
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func firstSlide(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        try await WindowSnapshot.record(DocumentView(document: document, layoutStore: InMemoryPresenterLayoutStore()).snapshotScene(), name: "slides-first", appearance: appearance)
    }

    // LAY-09: after the last slide the preview shows the end-of-deck page.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func lastSlide(appearance: WindowSnapshot.Appearance) async throws {
        let data = try Fixture.data("plain-slides.pdf")
        let pdf = try #require(PDFDocument(data: data))
        let document = try PDFFileDocument(data: data)
        let view = DocumentView(document: document, page: pdf.pageCount - 1, layoutStore: InMemoryPresenterLayoutStore()).snapshotScene()
        try await WindowSnapshot.record(view, name: "slides-last", appearance: appearance)
    }

    // DOC-08: a copy of a 6-page deck is open on slide 6 and is rewritten in place with a
    // 4-page deck (like pdflatex), then replaced atomically with the 6-page deck again.
    // Expected: slide 4 of 4 with the end-of-deck page, then slide 4 of 6 with slide 5 next.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func reloadAfterRecompile(appearance: WindowSnapshot.Appearance) async throws {
        let long = try Fixture.data("rotated.pdf")
        let short = try Fixture.data("media.pdf")
        let folder = FileManager.default.temporaryDirectory.appending(path: "reload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "slides.pdf")
        try long.write(to: url)

        let view = DocumentView(document: try PDFFileDocument(data: long), fileURL: url, page: 5, layoutStore: InMemoryPresenterLayoutStore(), companionStore: nil).snapshotScene()
        let window = WindowSnapshot.makeWindow(view, appearance: appearance)
        defer { window.close() }
        // Let the file presenter register before the first change.
        try await Task.sleep(for: .seconds(1))

        try short.write(to: url)
        try await Task.sleep(for: .seconds(4))
        try await WindowSnapshot.record(window, name: "reload-shorter-\(appearance.rawValue)")

        try long.write(to: url, options: .atomic)
        try await Task.sleep(for: .seconds(4))
        try await WindowSnapshot.record(window, name: "reload-longer-\(appearance.rawValue)")
    }

    // SYNC-04: the question before joining a PDF's data with a synced deck. The alert is a
    // sheet of the document window; the sheet is recorded on its own.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func syncQuestion(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("recompiled-plain-after.pdf"))
        let question = SyncJoinQuestion(entryID: UUID(), recordName: "sample", fileName: "recompiled-plain-before.pdf", joinsData: true)
        let view = DocumentView(document: document, layoutStore: InMemoryPresenterLayoutStore())
            .snapshotScene()
            .syncQuestionAlert(question) { _, _ in }
        let window = WindowSnapshot.makeWindow(view, size: CGSize(width: 1200, height: 750), appearance: appearance)
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        let sheet = try #require(window.attachedSheet)
        sheet.appearance = appearance.nsAppearance
        try await WindowSnapshot.record(sheet, name: "sync-question-\(appearance.rawValue)")
    }

    // SYNC-08: the once-question about documents of another iCloud account, as a sheet of the
    // window that asks.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func accountQuestion(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        let view = DocumentView(document: document, layoutStore: InMemoryPresenterLayoutStore())
            .snapshotScene()
            .accountQuestionAlert(SyncAccountQuestion(count: 3, accountID: "sample")) { _, _ in }
        let window = WindowSnapshot.makeWindow(view, size: CGSize(width: 1200, height: 750), appearance: appearance)
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        let sheet = try #require(window.attachedSheet)
        sheet.appearance = appearance.nsAppearance
        try await WindowSnapshot.record(sheet, name: "account-question-\(appearance.rawValue)")
    }

    // NOTES-16: notes or drawings that cannot be saved, as a sheet of the document window.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func saveProblem(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        let view = DocumentView(document: document, layoutStore: InMemoryPresenterLayoutStore())
            .snapshotScene()
            .saveProblemAlert(.storageFull) {}
        let window = WindowSnapshot.makeWindow(view, size: CGSize(width: 1200, height: 750), appearance: appearance)
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        let sheet = try #require(window.attachedSheet)
        sheet.appearance = appearance.nsAppearance
        try await WindowSnapshot.record(sheet, name: "save-problem-\(appearance.rawValue)")
    }

    // NAV-03: after a slide change the Go Back toolbar button is enabled.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func goBackEnabled(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        let session = PresentationSession(data: document.data, info: document.info, layoutStore: InMemoryPresenterLayoutStore())
        session.showNextPage()
        let view = PresenterLayoutView(session: session).presenterNavigation(session)
        try await WindowSnapshot.record(view, name: "go-back-enabled", appearance: appearance)
    }

    // DOC-04: the presentation window shows the current slide on black.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func presentation(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        let session = PresentationSession(data: document.data, info: document.info, page: 1, layoutStore: InMemoryPresenterLayoutStore())
        let view = PresentationView(session: session).environment(AppSettings(store: InMemorySettingsStore()))
        try await WindowSnapshot.record(view, name: "presentation", size: CGSize(width: 960, height: 600), appearance: appearance)
    }

    // CUR-01, CUR-02: the presenter with a white curtain (toggled button and "Screen is
    // hidden" in the title bar) and the presentation covered in white.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func curtain(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        let session = PresentationSession(data: document.data, info: document.info, page: 1, layoutStore: InMemoryPresenterLayoutStore())
        session.curtain = .white
        let presenter = PresenterLayoutView(session: session)
            .toolbar { PresenterToolbar(session: session, rules: ToolbarRules(platform: .mac, size: .regular, isDrawing: session.drawing.isActive), isSettingTimer: .constant(false)) }
        try await WindowSnapshot.record(presenter, name: "curtain-presenter", size: CGSize(width: 1200, height: 700), appearance: appearance)
        try await WindowSnapshot.record(PresentationView(session: session).environment(AppSettings(store: InMemorySettingsStore())), name: "curtain-presentation", size: CGSize(width: 960, height: 600), appearance: appearance)
    }

    // CUR-04: the presenter's break status and the countdown on the presentation.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func breakCountdown(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        let session = PresentationSession(data: document.data, info: document.info, page: 1, layoutStore: InMemoryPresenterLayoutStore())
        session.startBreak(seconds: 300)
        let presenter = PresenterLayoutView(session: session)
            .toolbar { PresenterToolbar(session: session, rules: ToolbarRules(platform: .mac, size: .regular, isDrawing: session.drawing.isActive), isSettingTimer: .constant(false)) }
        try await WindowSnapshot.record(presenter, name: "break-presenter", size: CGSize(width: 1200, height: 700), appearance: appearance)
        try await WindowSnapshot.record(PresentationView(session: session).environment(AppSettings(store: InMemorySettingsStore())), name: "break-presentation", size: CGSize(width: 960, height: 600), appearance: appearance)
    }

    // PTR-01 to PTR-03: each pointer appearance on the presentation, placed by a remote
    // controller's location. Show Pointer stays off: a controller holding the pointer
    // points either way (REM-05). The presentation ignores the appearance setting, so
    // light only.
    @Test(arguments: PointerAppearance.allCases)
    func pointer(pointerAppearance: PointerAppearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        let session = PresentationSession(data: document.data, info: document.info, page: 1, layoutStore: InMemoryPresenterLayoutStore())
        session.pointer.appearance = pointerAppearance
        session.remotePointerLocation = CGPoint(x: 0.3, y: 0.4)
        let view = PresentationView(session: session).environment(AppSettings(store: InMemorySettingsStore()))
        try await WindowSnapshot.record(view, name: "pointer-\(pointerAppearance.rawValue)", size: CGSize(width: 960, height: 600), appearance: .light)
    }

    // TIME-01 to TIME-03, TIME-06: clock with a running stopwatch (normal size) and a timer
    // in overtime (small size).
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func timeDisplay(appearance: WindowSnapshot.Appearance) async throws {
        var stopwatch = PresentationTimer()
        stopwatch.toggle(at: .now.addingTimeInterval(-754))
        var timer = PresentationTimer()
        timer.setTimer(seconds: 60)
        timer.toggle(at: .now.addingTimeInterval(-125))
        let view = VStack(alignment: .leading, spacing: 20) {
            TimeDisplay(timer: stopwatch, size: .normal)
            TimeDisplay(timer: timer, size: .small)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
        try await WindowSnapshot.record(view, name: "time-display", size: CGSize(width: 1000, height: 300), appearance: appearance)
    }

    // TIME-08: the timer in its first and second warning (default 5 and 1 minutes).
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func timerWarnings(appearance: WindowSnapshot.Appearance) async throws {
        var first = PresentationTimer()
        first.setTimer(seconds: 4 * 60 + 30)
        var second = PresentationTimer()
        second.setTimer(seconds: 45)
        let view = VStack(alignment: .leading, spacing: 20) {
            TimeDisplay(timer: first, size: .normal)
            TimeDisplay(timer: second, size: .normal)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
        try await WindowSnapshot.record(view, name: "timer-warnings", size: CGSize(width: 1000, height: 300), appearance: appearance)
    }

    // TIME-03: the Set Timer sheet.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func setTimer(appearance: WindowSnapshot.Appearance) async throws {
        let view = SetTimerSheet(duration: 20 * 60) { _ in }
        try await WindowSnapshot.record(view, name: "set-timer", size: CGSize(width: 480, height: 300), appearance: appearance)
        // TIME-10: the choice between a duration and an end time, with each side selected.
        let byDuration = SetTimerSheet(duration: 20 * 60, endTime: .init(current: nil) { _ in }) { _ in }
        try await WindowSnapshot.record(byDuration, name: "set-timer-by-duration", size: CGSize(width: 480, height: 300), appearance: appearance)
        let endTime = SetTimerSheet.EndTime(current: Date().addingTimeInterval(43 * 60)) { _ in }
        let byEndTime = SetTimerSheet(duration: 20 * 60, endTime: endTime) { _ in }
        try await WindowSnapshot.record(byEndTime, name: "set-timer-by-end-time", size: CGSize(width: 480, height: 300), appearance: appearance)
    }

    // DOC-05 (iPad): the external display while no document is open. Rendered on the Mac
    // to check the logo and text; the iPad shows the same view.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func readyToPresent(appearance: WindowSnapshot.Appearance) async throws {
        try await WindowSnapshot.record(ReadyToPresentView(), name: "ready-to-present", size: CGSize(width: 960, height: 540), appearance: appearance)
    }
}

extension MacSnapshots {
    // LAY-01 to LAY-03: each arrangement. Triple left is the default layout after showing
    // the notes (N); triple right and single are chosen in View ▸ Arrangement; two slides
    // shows a moved separator.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func arrangements(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        var tripleLeft = PresenterLayout.default
        tripleLeft.setVisible(.notes, true)
        var tripleRight = PresenterLayout(arrangement: .tripleRight)
        tripleRight.setLeadingFraction(0.45, in: .tripleRight)
        var double = PresenterLayout.default
        double.setLeadingFraction(0.7, in: .double)
        let layouts: [(String, PresenterLayout)] = [
            ("layout-triple-left", tripleLeft),
            ("layout-triple-right", tripleRight),
            ("layout-double-moved", double),
            ("layout-single", PresenterLayout(arrangement: .single)),
        ]
        for (name, layout) in layouts {
            let store = InMemoryPresenterLayoutStore(layout: layout)
            let view = DocumentView(document: document, page: 1, layoutStore: store).snapshotScene()
            try await WindowSnapshot.record(view, name: name, size: CGSize(width: 1200, height: 700), appearance: appearance)
        }
    }

    // LAY-06: the navigator's list with slide 3 selected. Snapshots of the whole split view
    // leave the sidebar empty (it is drawn in its own layer), so this shows the list alone.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func navigatorList(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        let session = PresentationSession(data: document.data, info: document.info, page: 2, layoutStore: InMemoryPresenterLayoutStore())
        let view = NavigationStack {
            SlideNavigator(session: session, presentation: .sidebar)
        }
        let window = WindowSnapshot.makeWindow(view, size: CGSize(width: 240, height: 650), appearance: appearance)
        defer { window.close() }
        try await Task.sleep(for: .seconds(2))
        try await WindowSnapshot.record(window, name: "navigator-list-\(appearance.rawValue)")
    }

    // LAY-11: the navigator's grid in a wide sidebar, with slide 3 selected.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func navigatorGrid(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        let session = PresentationSession(data: document.data, info: document.info, page: 2, layoutStore: InMemoryPresenterLayoutStore())
        let defaults = try #require(UserDefaults(suiteName: "navigatorGrid"))
        defaults.set(NavigatorStyle.grid.rawValue, forKey: NavigatorStyle.storageKey)
        let view = NavigationStack {
            SlideNavigator(session: session, presentation: .sidebar)
        }
        .defaultAppStorage(defaults)
        let window = WindowSnapshot.makeWindow(view, size: CGSize(width: 500, height: 650), appearance: appearance)
        defer { window.close() }
        try await Task.sleep(for: .seconds(2))
        try await WindowSnapshot.record(window, name: "navigator-grid-\(appearance.rawValue)")
    }

    // LAY-06 (#169): a text search typed letter by letter while the contents are shown lists
    // only the matching slides, with the first match after the current slide outlined.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func navigatorSearchOverContents(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("outline.pdf"))
        let session = PresentationSession(data: document.data, info: document.info, page: 0, layoutStore: InMemoryPresenterLayoutStore())
        let defaults = try #require(UserDefaults(suiteName: "navigatorSearchOverContents"))
        defaults.set(NavigatorStyle.contents.rawValue, forKey: NavigatorStyle.storageKey)
        let view = NavigationStack {
            SlideNavigator(session: session, presentation: .sidebar)
        }
        .defaultAppStorage(defaults)
        let window = WindowSnapshot.makeWindow(view, size: CGSize(width: 240, height: 650), appearance: appearance)
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        var typed = ""
        for letter in "method" {
            typed.append(letter)
            session.navigatorSearch.field.text = typed
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .seconds(2))
        let deck = NavigatorDeck(session)
        #expect(session.navigatorSearch.field.matches(in: deck)?.pages == [2])
        #expect(session.navigatorSearch.field.highlightedMatch(in: deck) == 2)
        try await WindowSnapshot.record(window, name: "navigator-search-contents-\(appearance.rawValue)")
    }

    // NAV-07: slide 2 of media.pdf with its video in the system player, and the same slide
    // without the video file (the presenter says so over the PDF's poster).
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func embeddedVideo(appearance: WindowSnapshot.Appearance) async throws {
        let data = try Fixture.data("media.pdf")
        for withVideo in [true, false] {
            let folder = FileManager.default.temporaryDirectory.appending(path: "media-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder.appending(path: "media"), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = folder.appending(path: "media.pdf")
            try data.write(to: url)
            if withVideo {
                try Fixture.data("media/test-pattern.mp4").write(to: folder.appending(path: "media/test-pattern.mp4"))
            }
            let view = DocumentView(
                document: try PDFFileDocument(data: data), fileURL: url, page: 1,
                layoutStore: InMemoryPresenterLayoutStore(), companionStore: nil, folderAccessStore: nil
            ).snapshotScene()
            let window = WindowSnapshot.makeWindow(view, appearance: appearance)
            defer { window.close() }
            // The player needs a moment to show the first frame.
            try await Task.sleep(for: .seconds(3))
            try await WindowSnapshot.record(window, name: "video-\(withVideo ? "player" : "missing")-\(appearance.rawValue)")
        }
    }

    // SET-01, SET-05: the General pane of the Settings window, Keep awake on. Only the pane:
    // the window's tab bar is not drawn outside a Settings scene.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func settingsGeneral(appearance: WindowSnapshot.Appearance) async throws {
        let settings = AppSettings(store: InMemorySettingsStore(values: [AppSettings.Key.keepsDisplayAwake: true]))
        let view = SettingsPane { GeneralSettingsView() }.environment(settings)
        try await WindowSnapshot.record(view, name: "settings-general", size: CGSize(width: 500, height: 160), appearance: appearance)
    }

    // SYNC-03: the iCloud section of the General pane: on and up to date, paused after the data
    // was removed from iCloud (with Turn On Again and the other-account line), off, and a build
    // that cannot sync. The status is injected: snapshots never touch CloudKit.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func settingsSync(appearance: WindowSnapshot.Appearance) async throws {
        let settings = AppSettings(store: InMemorySettingsStore())
        let states: [(String, Bool, SyncSettingsStatus)] = [
            ("settings-sync-up-to-date", true, SyncSettingsStatus(message: .upToDate)),
            ("settings-sync-syncing", true, SyncSettingsStatus(message: .syncing)),
            // #445: every status text, so the user docs can be checked against them.
            ("settings-sync-retrying", true, SyncSettingsStatus(message: .retrying)),
            ("settings-sync-paused-signed-out", true, SyncSettingsStatus(message: .paused(.signedOut))),
            ("settings-sync-paused-no-network", true, SyncSettingsStatus(message: .paused(.noNetwork))),
            ("settings-sync-paused-storage-full", true, SyncSettingsStatus(message: .paused(.storageFull))),
            ("settings-sync-paused-needs-update", true, SyncSettingsStatus(message: .paused(.needsNewerVersion))),
            ("settings-sync-held-deletions", true, SyncSettingsStatus(
                message: .upToDate, heldDeletions: SyncDeletionHold.allCases.map { .init(hold: $0, count: 2) }
            )),
            // While paused no document counts: the status row says why.
            ("settings-sync-paused", true, SyncSettingsStatus(message: .paused(.removedFromICloud))),
            ("settings-sync-paused-restricted", true, SyncSettingsStatus(message: .paused(.restricted))),
            ("settings-sync-paused-confirm-account", true, SyncSettingsStatus(message: .paused(.accountNeedsConfirmation))),
            ("settings-sync-off", false, SyncSettingsStatus(message: .upToDate)),
            // SYNC-08: documents of another account that this one can take, and one it cannot.
            ("settings-sync-other-account", true, SyncSettingsStatus(
                message: .upToDate, notSynced: .documents(1), takeOver: .init(count: 2)
            )),
        ]
        for (name, isOn, status) in states {
            let view = SettingsPane { SyncSettingsContent(sync: nil, isOn: isOn, status: status) }.environment(settings)
            let height: CGFloat = name == "settings-sync-held-deletions" ? 460 : 260
            try await WindowSnapshot.record(view, name: name, size: CGSize(width: 500, height: height), appearance: appearance)
        }
        let unavailable = SettingsPane { SyncSettingsSection() }.environment(settings)
        try await WindowSnapshot.record(unavailable, name: "settings-sync-unavailable", size: CGSize(width: 500, height: 120), appearance: appearance)
        let couldNotStart = SettingsPane { SyncUnavailableSection(availability: .couldNotStart) }
        try await WindowSnapshot.record(couldNotStart, name: "settings-sync-could-not-start", size: CGSize(width: 500, height: 140), appearance: appearance)
    }

    // SYNC-08: every note a row of Stored Document Data can show, one row each.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func storedDataNotes(appearance: WindowSnapshot.Appearance) async throws {
        let view = List(StoredDataNoteSamples.rows, id: \.item.id) { row in
            StoredDataRow(item: row.item, note: row.note)
        }
        try await WindowSnapshot.record(view, name: "stored-data-notes", size: CGSize(width: 560, height: 1260), appearance: appearance)
    }

    // SET-07, SYNC-08: the Stored Document Data sheet with its button row (Delete…, More, Done)
    // in four states: no sync action, documents of another account, a damaged record, both. The
    // entries are real ones of a store in a temporary folder (fixture PDFs, one of them deleted
    // so its PDF is not found); the sync status is fixed. Nothing is selected, and the open
    // More menu is a window of its own that a snapshot cannot draw.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func storedDataToolbar(appearance: WindowSnapshot.Appearance) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "stored-data-\(UUID().uuidString)")
        let pdfs = folder.appending(path: "PDFs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pdfs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CompanionStore(directory: folder.appending(path: "Store", directoryHint: .isDirectory))
        var ids: [UUID] = []
        for name in ["plain-slides.pdf", "notes-bottom.pdf", "outline.pdf", "links.pdf"] {
            let url = pdfs.appending(path: name)
            try Fixture.data(name).write(to: url)
            var entry = try #require(await store.open(pdfAt: url, pageCount: 3)).entry
            entry.notes = CompanionNotes(format: .rtf, pages: [Data([1, 2, 3])])
            await store.save(entry)
            ids.append(entry.id)
        }
        // links.pdf is gone: Delete Data of Missing PDFs… is enabled.
        try FileManager.default.removeItem(at: pdfs.appending(path: "links.pdf"))

        let other: Set<UUID> = [ids[0], ids[1]]
        let damaged: Set<UUID> = [ids[2]]
        let states: [(name: String, other: Set<UUID>, damaged: Set<UUID>)] = [
            ("stored-data-toolbar-plain", [], []),
            ("stored-data-toolbar-other-account", other, []),
            ("stored-data-toolbar-damaged", [], damaged),
            ("stored-data-toolbar-both", other, damaged),
        ]
        let settings = AppSettings(store: InMemorySettingsStore())
        for state in states {
            var status = SyncStatus(state: .upToDate)
            status.accountID = "snapshot"
            status.canTakeOver = true
            status.takeableEntryIDs = state.other
            status.otherAccountEntryIDs = state.other
            status.newCopyEntryIDs = state.damaged
            for id in state.other { status.exceptions[id] = .otherAccount }
            for id in state.damaged { status.exceptions[id] = .damagedRecord }
            let sync = SyncService(fixedStatus: status, settings: settings)
            // The sheet as the General pane presents it, on a window of its own.
            let view = Color.clear
                .sheet(isPresented: .constant(true)) {
                    StoredDataSheet(store: store) {}
                        .frame(width: 560, height: 520)
                        .environment(sync)
                }
            let window = WindowSnapshot.makeWindow(view, size: CGSize(width: 720, height: 640), appearance: appearance)
            defer { window.close() }
            try await Task.sleep(for: .seconds(1))
            let sheet = try #require(window.attachedSheet)
            sheet.appearance = appearance.nsAppearance
            try await WindowSnapshot.record(sheet, name: "\(state.name)-\(appearance.rawValue)")
        }
    }

    // LAY-04, TIME-08: the Presenter pane with the timer warnings in their Timer section.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func settingsPresenter(appearance: WindowSnapshot.Appearance) async throws {
        let view = SettingsPane { PresenterSettingsView() }.environment(AppSettings(store: InMemorySettingsStore()))
        try await WindowSnapshot.record(view, name: "settings-presenter", size: CGSize(width: 500, height: 420), appearance: appearance)
    }

    // PRO-05: the trial hint above the presenter while Pro is missing.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func trialHint(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        let view = DocumentView(document: document, layoutStore: InMemoryPresenterLayoutStore()).snapshotScene(pro: .locked)
        try await WindowSnapshot.record(view, name: "trial-hint", appearance: appearance)
    }

    // PRO-05, PRO-03: the purchase offer at the end of a trial. StoreKit has no product in the
    // snapshot test, so the product view shows its placeholder.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func proOffer(appearance: WindowSnapshot.Appearance) async throws {
        let view = ProOfferView(reason: .trialEnded(.audienceOutput)).environment(ProStore(fixedStatus: .locked))
        try await WindowSnapshot.record(view, name: "pro-offer", size: CGSize(width: 480, height: 620), appearance: appearance)
    }

    // PRO-03: the audience screen during the trial (banner) and after it (deck gone).
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func audienceTrial(appearance: WindowSnapshot.Appearance) async throws {
        let document = try PDFFileDocument(data: Fixture.data("plain-slides.pdf"))
        let session = PresentationSession(data: document.data, info: document.info, page: 1, layoutStore: InMemoryPresenterLayoutStore())
        let start = ContinuousClock.now
        var now = start
        let trial = AudienceOutputTrial(now: { now }, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
        trial.start(status: .locked)
        let view = PresentationView(session: session)
            .audienceTrial(trial)
            .environment(AppSettings(store: InMemorySettingsStore()))
            .environment(ProStore(fixedStatus: .locked))
        try await WindowSnapshot.record(view, name: "audience-trial-banner", size: CGSize(width: 960, height: 600), appearance: appearance)
        now = start + TrialSession.limit
        trial.coordinator?.refresh()
        try await WindowSnapshot.record(view, name: "audience-trial-ended", size: CGSize(width: 960, height: 600), appearance: appearance)
        trial.stop()
    }

    // PRO-04: the offer when a remote control trial ends.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func remoteTrialEnded(appearance: WindowSnapshot.Appearance) async throws {
        let view = ProOfferView(reason: .trialEnded(.remoteControl)).environment(ProStore(fixedStatus: .locked))
        try await WindowSnapshot.record(view, name: "remote-trial-ended", size: CGSize(width: 480, height: 620), appearance: appearance)
    }

    // PRO-05: the Pro section of the General pane, locked and unlocked.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func settingsPro(appearance: WindowSnapshot.Appearance) async throws {
        for status in [ProStatus.locked, .unlocked] {
            let view = SettingsPane { ProSettingsSection() }.environment(ProStore(fixedStatus: status))
            try await WindowSnapshot.record(view, name: "settings-pro-\(status)", size: CGSize(width: 500, height: 220), appearance: appearance)
        }
    }

    // NOTES-11: a .slidepilot file opened on its own, with one open PDF to import into.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func slidePilotFile(appearance: WindowSnapshot.Appearance) async throws {
        let file = try SlidePilotFileFormat.decode(Fixture.data("plain-slides.slidepilot"))
        let registry = SessionRegistry()
        let session = PresentationSession(
            data: try Fixture.data("plain-slides.pdf"), title: "plain-slides",
            info: try PDFFileDocument(data: Fixture.data("plain-slides.pdf")).info,
            layoutStore: InMemoryPresenterLayoutStore(), companionStore: nil
        )
        session.fileURL = URL(filePath: "/plain-slides.pdf")
        registry.register(session)
        let view = SlidePilotFileView(document: SlidePilotFileDocument(file: file), fileURL: URL(filePath: "/plain-slides.slidepilot"))
            .environment(registry)
            .environment(AppSettings(store: InMemorySettingsStore()))
        try await WindowSnapshot.record(view, name: "slidepilot-file", size: CGSize(width: 460, height: 420), appearance: appearance)
    }
}

private extension View {
    /// The environment the app's scenes provide. Pro is unlocked unless a snapshot shows the
    /// trial hint or the offer (PRO-05).
    func snapshotScene(pro: ProStatus = .unlocked) -> some View {
        environment(SessionRegistry()).environment(MacPresentationWindows()).environment(ProStore(fixedStatus: pro))
    }
}

extension MacSnapshots {
    // DRAW-03 (#331): the color swatches at toolbar size and enlarged. White in light mode
    // and black in dark mode get a filled gap and outer ring; the others stay unchanged.
    // Snapshots have no toolbar, so this shows the swatches on the window background.
    @Test(arguments: WindowSnapshot.Appearance.allCases)
    func colorSwatches(appearance: WindowSnapshot.Appearance) async throws {
        let view = VStack(spacing: 16) {
            ForEach([20.0, 60.0], id: \.self) { size in
                HStack(spacing: size / 2) {
                    ForEach(DrawingInk.choices, id: \.self) { ink in
                        InkSwatch(ink: ink)
                            .frame(width: size, height: size)
                    }
                }
            }
        }
        .padding()
        try await WindowSnapshot.record(view, name: "color-swatches", size: CGSize(width: 560, height: 160), appearance: appearance)
    }
}
