import Foundation
import Observation
import SlidePilotCore
import SlidePilotRendering

/// State of one open document: the slides and the current page. The presenter and the
/// presentation observe the same session (DOC-04).
@Observable
final class PresentationSession: Identifiable {
    /// Identifies the session's presentation window (macOS) and its registry entry.
    let id = UUID()
    /// The document's display name, e.g. for the remote's list of presentations (REM-04).
    /// Follows the file, so a rename or move of the open PDF shows up without reopening it.
    var title: String {
        fileURL?.deletingPathExtension().lastPathComponent ?? initialTitle
    }
    /// The title while the document system gives no URL.
    private let initialTitle: String
    /// Where the PDF is, if the document system says; a `.slidepilot` file lists the open
    /// PDFs by it (NOTES-11).
    var fileURL: URL?
    /// A `.slidepilot` file opened on its own and handed to this document; its window asks
    /// before importing it (NOTES-11).
    var slidePilotFileRequest: SlidePilotFileRequest?
    /// Replaced when the PDF is reloaded; views read page sizes from `cache.info`.
    private(set) var cache: RenderCache
    /// Temporary files of the videos stored inside the PDF, shared by the caches of all
    /// versions of the PDF; removed when the document closes (#142).
    @ObservationIgnored private let embeddedFiles = EmbeddedFileStore()
    /// The sizes at which this document is shown now, shared by the caches of all versions of
    /// the PDF (PRE-01).
    @ObservationIgnored private let surfaceSizes = SurfaceSizes()
    /// Whether two fingers were on the current slide since the last touch sequence began,
    /// wherever it began; the one-finger swipe, which also follows one of them, then leaves
    /// that movement to the two-finger swipe (NAV-01, NAV-10). Not state that views show.
    @ObservationIgnored var touchesHadTwoFingers = false
    /// Whether the touch on the current slide is the second touch of a double tap, which may
    /// still point: a zoomed slide does not move with it (PTR-01, PRE-03).
    @ObservationIgnored var touchIsSecondOfDoubleTap = false
    private(set) var position: DeckPosition {
        didSet {
            // Another slide is shown whole (PRE-03).
            if position.page != oldValue.page { zoom.reset() }
        }
    }
    /// Stopwatch/timer of this document; starts in stopwatch mode or with the stored timer
    /// (TIME-02 to TIME-05, SET-02).
    var timer = PresentationTimer()
    /// Turns Reset Time on when the timer's end time passes (TIME-10).
    @ObservationIgnored let endTimeWatch = EndTimeWatch()
    /// Counts reloads, so the remote knows the slide images changed (REM-04).
    private(set) var contentVersion = 0
    /// Counts only reloads, unlike `contentVersion`; the frames are found again for each.
    private(set) var pdfVersion = 0
    /// Where a remote controller points on the slide, 0…1 with the origin top left; `nil`
    /// when it does not point (REM-05). The pointer overlay (PTR-01) shows it whether
    /// or not the pointer is shown.
    var remotePointerLocation: CGPoint?
    /// The audience screens that show this document now (`isTalkRunning`).
    let audience = AudienceScreens(grace: AudienceOutputTrial.reconnectGrace)
    /// The presentation covers the presenter in full screen on the same screen (Mac): an alert there
    /// would never be seen, and would take the keys.
    var isPresenterHidden = false
    /// iCloud sync changed settings during the talk; the window shows them after it (`talkEnded()`).
    @ObservationIgnored var hasWaitingSyncedSettings = false
    /// The size of the slide on the audience screen, `nil` while none shows it. iPhone and
    /// iPad size the presenter's own pointer by it (PTR-08). With several presentation
    /// windows (Mac) the last one laid out wins; the Mac does not read it.
    var audienceSlideSize: CGSize?
    /// Black or white cover on the presentation and the color the curtain button shows next
    /// (CUR-01); never persisted (CUR-03).
    var curtainState = CurtainState() {
        didSet {
            // Every way to freeze goes through here: keys, menus, the toolbar and the remote.
            if curtainState.isFrozen != oldValue.isFrozen {
                frozenSlide = curtainState.isFrozen ? liveAudienceSlide : nil
            }
        }
    }
    /// The slide the audience keeps seeing while the screen is frozen (CUR-05).
    private(set) var frozenSlide: FrozenSlide?

    /// What covers the presentation now (CUR-01).
    var curtain: Curtain {
        get { curtainState.shown }
        set { curtainState.shown = newValue }
    }

    /// The break the audience sees instead of the slide (CUR-04); never persisted (CUR-03).
    var breakCountdown: BreakCountdown? {
        get { curtainState.breakCountdown }
        set { curtainState.breakCountdown = newValue }
    }
    /// Whether the sheet that asks for a break's duration is open.
    var isChoosingBreakDuration = false
    /// The bytes on screen; the file observer compares changes with them.
    @ObservationIgnored private(set) var data: Data
    /// The presenter's arrangement and slots (LAY-01 to LAY-05).
    let layout: PresenterLayoutModel
    /// Per-document settings and notes in the companion file (NOTES-10, SET-02).
    let companion: DocumentCompanion
    /// The text notes and whether they are being edited (NOTES-04, NOTES-05).
    let notes: NotesModel
    /// Videos and `run:` link targets next to the PDF (NAV-06, NAV-07).
    let linkedFiles: LinkedFiles
    /// Whether the slide navigator sidebar is shown (LAY-06); hidden when a document opens,
    /// unless the document's settings say otherwise (SET-02).
    var isNavigatorDisplayed = false
    /// Whether the navigator is a sheet over the slides (compact sizes on iPhone and iPad)
    /// instead of a sidebar. Set by `SlideNavigatorSplitView`.
    var navigatorUsesSheet = false
    /// The navigator's page field and text search (LAY-06, #169).
    let navigatorSearch = NavigatorSearch()
    /// The open entries of the navigator's contents (LAY-12): they stay open across a search
    /// and a closed sheet for as long as the document is open, not in the companion file.
    var expandedOutlineEntries: Set<OutlineEntry.ID> = []
    /// Draw mode and the drawings of all pages (DRAW-01 to DRAW-08).
    let drawing = DrawingModel()
    /// Which pages are build steps of one slide, and the page labels (NAV-10).
    let frameModel = FrameModel()
    /// Whether the pointer is shown, its appearance and where the presenter points (PTR-01, PTR-02).
    let pointer = PointerState()
    /// The zoom of the current slide, for the presenter and the audience (PRE-03).
    let zoom = AudienceZoom()

    /// Text, embedded or split notes and the split position (NOTES-01 to NOTES-03,
    /// NOTES-15). Starts from the PDF's keywords and text annotations; stored per-document
    /// settings replace it once loaded (SET-02).
    private(set) var notesDisplay: NotesDisplay {
        didSet {
            // The remote's slide images show other halves now (REM-04).
            if notesDisplay != oldValue { contentVersion += 1 }
            // Another half of the page is another slide (PRE-03).
            if notesDisplay.position != oldValue.position { zoom.reset() }
        }
    }

    init(
        data: Data,
        title: String = String(localized: "Untitled"),
        info: PDFDocumentInfo,
        page: Int = 0,
        layoutStore: any PresenterLayoutStore = UserDefaultsPresenterLayoutStore.app,
        companionStore: CompanionStore? = .app,
        folderAccessStore: FolderAccessStore? = nil
    ) {
        self.data = data
        initialTitle = title
        linkedFiles = LinkedFiles(folderStore: folderAccessStore)
        layout = PresenterLayoutModel(store: layoutStore)
        companion = DocumentCompanion(store: companionStore, joiningNotes: { TextNotes.joined(first: $0, second: $1) })
        notes = NotesModel(companion: companion)
        // Cheap to create: the cache opens the PDF on its first render.
        cache = RenderCache(data: data, info: info, embeddedFiles: embeddedFiles, surfaceSizes: surfaceSizes)
        position = DeckPosition(page: page, pageCount: info.pageCount)
        notesDisplay = NotesDisplay(pdfKeywords: info.keywords, hasEmbeddedNotes: !info.embeddedNotes.isEmpty)
        notes.frames = { [weak self] in
            self.flatMap { $0.frameModel.knowsFrames(pageCount: $0.position.pageCount) ? $0.frames : nil }
        }
    }

    var currentPage: Int { position.page }

    /// Every slide change goes through the methods below, also for links, swipes and the
    /// remote. Nothing blocks them at the moment: since #297 slides change in draw mode too
    /// (NAV-04). Kept as the one place a future rule would block slide changes.
    var allowsPageSwitching: Bool { true }

    func showNextPage() {
        guard !endFinishedBreak() else { return }
        guard allowsPageSwitching else { return }
        position.showNext()
    }

    func showPreviousPage() {
        guard !endFinishedBreak() else { return }
        guard allowsPageSwitching else { return }
        position.showPrevious()
    }

    /// Home: the first slide; a jump that counts for Go Back (NAV-01, NAV-03).
    func showFirstPage() {
        guard !endFinishedBreak() else { return }
        guard allowsPageSwitching else { return }
        position.showFirst()
    }

    /// End: the last slide (NAV-01, NAV-03).
    func showLastPage() {
        guard !endFinishedBreak() else { return }
        guard allowsPageSwitching else { return }
        position.showLast()
    }

    /// Jumps to `index`, clamped to the deck (navigator LAY-06, internal links NAV-05).
    /// Counts for Go Back; never starts the timer.
    func showPage(_ index: Int) {
        guard allowsPageSwitching else { return }
        position.show(index)
    }

    var canGoBack: Bool { allowsPageSwitching && position.canGoBack }

    /// Shows the previously viewed page (NAV-03).
    func goBack() {
        guard allowsPageSwitching else { return }
        position.goBack()
    }

    /// The frames of the current deck (NAV-10).
    var frames: DeckFrames { frameModel.frames(pageCount: position.pageCount) }

    /// Returns once `frames` fits the open PDF, or when the task is cancelled. Detection that
    /// finds nothing counts as well.
    func waitForFrames() async {
        let areCurrent = Observations {
            !self.frameModel.groupsBuildSteps || self.frameModel.source == FrameSource(self)
        }
        for await isCurrent in areCurrent where isCurrent { return }
    }

    /// The page labels of the current deck (NAV-10).
    var pageLabels: PageLabels? { frameModel.labels(pageCount: position.pageCount) }

    /// The slide numbers of the current deck; `nil` if pages are counted (NAV-10).
    var slideNumbers: SlideNumbers? { frameModel.numbers(pageCount: position.pageCount) }

    /// The number of the current slide (LAY-10, NAV-10).
    var slideCounter: SlideCounter {
        SlideCounter(page: currentPage, pageCount: position.pageCount, numbers: slideNumbers)
    }

    /// Goes to the first build step of the next frame; nothing happens on the last frame.
    /// Counts for Go Back like any jump (NAV-03).
    func showNextFrame() {
        guard !endFinishedBreak() else { return }
        guard let page = frames.nextFrameStart(after: currentPage) else { return }
        showPage(page)
    }

    /// Goes to the first build step of the current frame, or from there of the previous one.
    func showPreviousFrame() {
        guard !endFinishedBreak() else { return }
        guard let page = frames.previousFrameStart(before: currentPage) else { return }
        showPage(page)
    }

    /// The part of each page the audience sees: current and next slide, presentation,
    /// thumbnails, drawings and the remote (NOTES-02).
    var audienceRegion: PageRegion { .audience(notesDisplay.position) }

    /// The notes half shown in the notes slot, or `nil` for text notes (NOTES-01, NOTES-02).
    var splitNotesRegion: PageRegion? {
        notesDisplay.showsSplitNotes ? .notes(notesDisplay.position) : nil
    }

    /// The notes stored in the PDF as text annotations, read again on every reload (NOTES-15).
    var embeddedNotes: EmbeddedNotes { cache.info.embeddedNotes }

    /// The last page's embedded notes as RTF for the remote, which asks for them on every
    /// change it observes, such as each frame of a zoom.
    @ObservationIgnored private var embeddedNotesRTFCache: (pdfVersion: Int, page: Int, rtf: Data?)?

    /// The embedded notes of a page as RTF, for the remote (NOTES-15, REM-04).
    func embeddedNotesRTF(forPage page: Int) -> Data? {
        if let cached = embeddedNotesRTFCache, cached.pdfVersion == pdfVersion, cached.page == page {
            return cached.rtf
        }
        let rtf = embeddedNotes.text(forPage: page).flatMap(TextNotes.plainTextRTF)
        embeddedNotesRTFCache = (pdfVersion, page, rtf)
        return rtf
    }

    /// Whether the notes slot shows the editable text notes, not a half of the page or the
    /// PDF's embedded notes.
    var showsTextNotes: Bool { !notesDisplay.showsSplitNotes && !notesDisplay.showsEmbeddedNotes }

    private var areNotesShown: Bool { layout.isVisible(.notes) }

    /// Notes ▸ Notes Mode (NOTES-01).
    func setNotesMode(_ mode: NotesMode) {
        notesDisplay.setMode(mode, notesShown: areNotesShown)
        if !showsTextNotes { notes.finishEditing() }
    }

    /// View ▸ Notes: text notes or a half of the PDF (NOTES-01, NOTES-02).
    func setNotesSource(_ source: NotesSource) {
        notesDisplay.setSource(source)
        if !showsTextNotes { notes.finishEditing() }
    }

    /// Notes ▸ Split Position (NOTES-02).
    func setNotesPosition(_ position: NotesPosition) {
        notesDisplay.setPosition(position, notesShown: areNotesShown)
        if !showsTextNotes { notes.finishEditing() }
    }

    /// Call when the notes slot appears (NOTES-02).
    func notesSlotDidShow() {
        notesDisplay.notesDidShow()
    }

    /// Applies stored per-document settings (SET-02); they win over the keywords. Position
    /// first, then mode, with the usual coupling (`NotesDisplay`). Without a stored mode, a
    /// document with text notes keeps showing them, even if its PDF has embedded notes
    /// (NOTES-15).
    func applyStoredNotesDisplay(mode: NotesMode?, position: NotesPosition?) {
        notesDisplay.applyStored(mode: mode, position: position, notesShown: areNotesShown)
        if mode == nil, !notes.isEmpty { notesDisplay.keepsTextNotes() }
        if !showsTextNotes { notes.finishEditing() }
    }

    /// Called after the document closed and handed its companion entry back to the store
    /// (SYNC-02), with the entry's ID.
    @ObservationIgnored var onCompanionReleased: (@MainActor (UUID) async -> Void)?
    /// The one step that tells iCloud sync about this document's PDF (`SyncService.startConnecting`).
    @ObservationIgnored var syncConnection: Task<Void, Never>?

    /// Removes the copies of embedded videos right away when the window closes (#142);
    /// the session itself may be released later. The companion saves what is pending and
    /// releases its entry, so iCloud sync changes it in the store from now on (SYNC-02).
    func documentClosed() {
        let embeddedFiles = embeddedFiles
        Task { await embeddedFiles.removeAll() }
        syncConnection?.cancel()
        syncConnection = nil
        let companion = companion
        let released = onCompanionReleased
        Task {
            await companion.close()
            if let id = companion.entry?.id { await released?(id) }
        }
    }

    /// Shows a recompiled version of the PDF (DOC-08). The page stays, clamped to the
    /// new last page when the deck got shorter.
    func reload(with version: PDFVersion) {
        data = version.data
        cache = RenderCache(data: version.data, info: version.info, embeddedFiles: embeddedFiles, surfaceSizes: surfaceSizes)
        contentVersion += 1
        pdfVersion += 1
        zoom.reset()
        position.changePageCount(to: version.info.pageCount)
        drawing.drawings.pageCountChanged(to: version.info.pageCount)
    }
}
