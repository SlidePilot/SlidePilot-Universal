import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// Content of a document window, the presenter (DOC-04), in the presenter layout (LAY-01).
struct DocumentView: View {
    /// The opened file, watched for recompiles (DOC-08). `nil` when the document system
    /// provides no URL; the PDF is then shown as opened.
    let fileURL: URL?
    @State private var session: PresentationSession
    @Environment(SessionRegistry.self) private var registry
    /// iCloud sync (SYNC-02): a reloaded PDF gets a new fingerprint.
    @Environment(SyncService.self) private var sync: SyncService?
    /// Shared by the toolbar's Time menu and the Tools menu's Set Timer….
    @State private var isSettingTimer = false
    /// The purchase offer opened from the trial hint (PRO-05).
    @State private var showsTrialOffer = false

    init(
        document: PDFFileDocument,
        fileURL: URL? = nil,
        page: Int = 0,
        layoutStore: any PresenterLayoutStore = UserDefaultsPresenterLayoutStore.app,
        companionStore: CompanionStore? = .app,
        folderAccessStore: FolderAccessStore? = .app
    ) {
        self.fileURL = fileURL
        _session = State(initialValue: PresentationSession(
            data: document.data,
            title: fileURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Untitled"),
            info: document.info,
            page: page, layoutStore: layoutStore, companionStore: companionStore,
            folderAccessStore: folderAccessStore
        ))
    }

    /// A document window on a prepared session, e.g. with a timer or drawings set, for the
    /// Mac snapshots and store captures (STORE-03).
    init(session: PresentationSession, fileURL: URL? = nil) {
        self.fileURL = fileURL
        _session = State(initialValue: session)
    }

    var body: some View {
        // The navigator sidebar (LAY-06) next to the slides.
        SlideNavigatorSplitView(
            session: session,
            slidesChrome: PresenterClock(session: session),
            chrome: PresenterChrome(
                session: session, isSettingTimer: $isSettingTimer, showsTrialOffer: $showsTrialOffer
            )
        ) {
            PresenterLayoutView(session: session)
        }
            // The presenter's sheets and their state, here and not in `PresenterChrome`: on
            // iPhone and iPad the navigator swaps the view the chrome is on when the window
            // changes between compact and regular width, which closed an open sheet (#241).
            .presenterTimerControls(session, isSettingTimer: $isSettingTimer)
            .proOffer(isPresented: $showsTrialOffer)
            #if os(iOS)
            // The Mac has the Settings window instead (SET-01).
            .settingsSheet()
            #endif
            // Which toolbar items show and where; Done and the drawing tools stay in a
            // compact bar (#152).
            .presenterToolbarRules(session)
            .shrinksOnMemoryWarning(session)
            .companionFile(session, fileURL: fileURL)
            // The build steps of each slide (NAV-10).
            .frameDetection(session)
            // "Save drawings" and the stored drawings (DRAW-06, DRAW-07).
            .savedDrawings(session)
            .notesFileTransfer(session, fileURL: fileURL)
            // Build steps with different notes (NOTES-14).
            .combineNotesConfirmation(session.notes)
            .drawingsExport(session, fileURL: fileURL)
            // The .slidepilot file with notes, drawings and settings (NOTES-11).
            .slidePilotFileTransfer(session, fileURL: fileURL)
            // Videos and run: links next to the PDF (NAV-06, NAV-07).
            .linkedFiles(session, fileURL: fileURL)
            // The presentation surfaces find the session in the registry (DOC-04).
            .onAppear { registry.register(session) }
            #if DEBUG
            // The App Store screenshot states (STORE-03), after the document's own settings.
            .task {
                guard let demo = StoreDemoScene.launchArguments else { return }
                // The stored drawings and window state of an earlier capture arrive with the entry;
                // the scene must come after them. Give up waiting after 10 seconds.
                for _ in 0..<100 where session.companion.entry == nil {
                    guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
                }
                guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                demo.scene.apply(to: session, layout: demo.layout)
            }
            #endif
            .onDisappear {
                registry.unregister(session.id)
                // The iPad keeps a closed document's state until the next one opens.
                session.documentClosed()
            }
            #if os(iOS)
            // The iPad external display shows the document of the active window.
            .onAppWindowChange { registry.register(session, inWindow: $0) }
            // The purchase offer for the external display's trial (PRO-03).
            .externalDisplayTrialOffer(session)
            #endif
            #if os(macOS)
            .presenterWindow(for: session)
            #endif
            // The session owns the reload on both platforms (ADR 0013). iPadOS also hands the
            // view a new document after a change, macOS does not, so that copy is ignored.
            .task(id: fileURL) {
                guard let fileURL else { return }
                for await version in PDFFileObserver.versions(of: fileURL, current: session.data) {
                    session.reload(with: version)
                    await session.companion.pdfDidReload(at: fileURL, pageCount: version.info.pageCount)
                    // Not awaited: an offer on screen would hold up the next reload.
                    sync?.startConnecting(session, at: fileURL)
                }
            }
            // The slide keys, ".", Esc and the window's part of the menu commands, by the
            // key and command rules (NAV-01, CUR-01, CUR-04, LAY-06, #336).
            .presenterKeys(session, in: .presenter, opensSheet: isSettingTimer || showsTrialOffer)
    }
}

/// The clock above the slides.
private struct PresenterClock: ViewModifier {
    let session: PresentationSession

    func body(content: Content) -> some View {
        content
            .presenterTimeDisplay(session)
            .finishesNotesEditingOnTap(session.notes)
    }
}

/// The presenter's toolbar items, menu commands and swipes. `SlideNavigatorSplitView` puts
/// them on the slides column (Mac) or on the document's bar (iPad). It holds no state of its
/// own: on iPhone and iPad its view is replaced when the width class changes (#241).
private struct PresenterChrome: ViewModifier {
    let session: PresentationSession
    @Binding var isSettingTimer: Bool
    @Binding var showsTrialOffer: Bool
    @Environment(\.presenterToolbarRules) private var rules

    func body(content: Content) -> some View {
        content
            // Every presenter item, in its group (#189).
            .toolbar {
                PresenterToolbar(session: session, rules: rules, isSettingTimer: $isSettingTimer)
            }
            // The command rules lock the layout in draw mode (DRAW-05).
            .presenterLayoutControls(session.layout)
            .notesModeControls(session)
            .presenterNavigation(session)
            .notesEditingControls(session.notes, showsDone: rules.isShown(.done))
            // "Slide 7 of 18" under the Mac window title (LAY-10).
            .presenterWindowSubtitle(session.slideCounter)
            #if os(iOS)
            // The tips above the slides (#82, PTR-01, CUR-06).
            .externalDisplayHint(session)
            #endif
            // Above the tips: "Trial Version – … Unlock Pro" while Pro is missing (PRO-05).
            .trialHint(showsOffer: $showsTrialOffer)
    }
}
