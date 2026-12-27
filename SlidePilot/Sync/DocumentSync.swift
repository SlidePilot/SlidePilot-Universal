import Foundation
import Observation
import SlidePilotCore

extension SyncService {
    /// Starts telling the engine about the open document's PDF (SYNC-02, NOTES-12 with sync): at
    /// open, after a reload, after a move, and when the switch turns on while the document is
    /// open. One step per document at a time: a newer one replaces the older, and closing the
    /// document ends it (`PresentationSession.documentClosed`).
    func startConnecting(_ session: PresentationSession, at url: URL) {
        session.syncConnection?.cancel()
        session.syncConnection = Task { [weak self] in
            await self?.connect(session, at: url)
        }
    }

    /// Every outcome goes to `DocumentCompanion.applySyncOutcome`, which alone decides what it
    /// means for the document. After a takeover the entry that took the PDF over is told too.
    /// An outcome is applied only to the entry it was found for, and not once a newer step
    /// replaced this one or the document closed.
    private func connect(_ session: PresentationSession, at url: URL) async {
        let companion = session.companion
        guard connectsDocuments, let engine else {
            // An offer held back for sync is shown as without sync.
            if companion.holdsOrphanOfferForSync {
                companion.holdsOrphanOfferForSync = false
                _ = await companion.applySyncOutcome(.none)
            }
            return
        }
        // An offer on screen is the user's to answer first: an outcome would replace it.
        guard await Self.waitUntilNoOffer(on: companion), !companion.isReleased else { return }
        // Only the first open holds an offer back.
        companion.holdsOrphanOfferForSync = false
        guard let id = companion.entry?.id else {
            _ = await companion.applySyncOutcome(.none)
            return
        }
        func isCurrent(_ id: UUID) -> Bool {
            !Task.isCancelled && !companion.isReleased && companion.entry?.id == id
        }
        let pdf = await SyncFingerprints.openPDF(data: session.data, url: url, pageCount: session.cache.info.pageCount)
        // Right after a launch the document is open before the engine is.
        await ready()
        guard isCurrent(id) else { return }
        let outcome = await engine.pdfDidOpen(entry: id, pdf: pdf)
        guard isCurrent(id), await companion.applySyncOutcome(outcome) != nil else { return }
        session.showSyncedSettings()
        // The takeover happened: the engine learns about the entry that took the PDF over even
        // when a newer step began meanwhile, since that one found the old entry and gives up.
        func holds(_ id: UUID) -> Bool { !companion.isReleased && companion.entry?.id == id }
        guard let takenOver = companion.entry?.id, takenOver != id, holds(takenOver) else { return }
        let next = await engine.pdfDidOpen(entry: takenOver, pdf: pdf)
        guard holds(takenOver) else { return }
        if await companion.applySyncOutcome(next) != nil {
            session.showSyncedSettings()
        }
    }

    /// Returns `false` when the step was cancelled before the offer went away.
    private static func waitUntilNoOffer(on companion: DocumentCompanion) async -> Bool {
        let offers = Observations { companion.orphan != nil || companion.isTakingOver }
        for await isOffered in offers where !isOffered { return !Task.isCancelled }
        return false
    }
}

extension PresentationSession {
    /// Whether the presenter is giving the talk: the audience sees the presentation and the time
    /// has started, which the first "next slide" does (TIME-05). Both are needed. An iPad shows the
    /// presentation as soon as a display is connected, often before the PDF is even open, and the
    /// time also starts when someone just pages through the slides.
    ///
    /// During the talk only new notes and drawings from iCloud sync reach the window: they were
    /// made for it. Everything else would only disturb and waits for its end: the settings of the
    /// view (`showSyncedSettings()`), the questions and the deletion of the stored data (SYNC-02).
    ///
    /// It goes on for a few seconds without an audience screen (`AudienceScreens`), so moving the
    /// presentation to another display does not end it.
    var isTalkRunning: Bool { audience.isShowing && timer.hasStarted }

    /// Whether the window may show a question that nobody asked for: those of iCloud sync (SYNC-04,
    /// SYNC-08) and the offer of NOTES-12, which can come late with sync.
    var mayAskQuestions: Bool { !isTalkRunning && !isPresenterHidden }

    /// Whether iCloud sync may change the document now (`DocumentCompanion.acceptsSyncedChange`):
    /// not during this device's stroke or while an input method has marked text in the notes, and
    /// no deletion during the talk. All of them end; then the refused change is tried again.
    func acceptsSyncedChange(_ change: DocumentCompanion.SyncedChange) -> Bool {
        guard drawing.drawings.liveStroke == nil, !notes.isComposing else { return false }
        return switch change {
        case .newContent: true
        case .deletion: !isTalkRunning
        }
    }

    /// The open document's entry changed elsewhere (SYNC-02, `DocumentCompanion.onStoredChange`).
    /// Notes are read from the companion, so the editor shows them by itself. From another window
    /// on the same PDF, the settings stay as this window shows them. The page shown and everything
    /// that does not sync stay.
    func applyStoredChange(from source: DocumentCompanion.ChangeSource, savesDrawings: Bool) {
        if source == .sync { showSyncedSettings() }
        if savesDrawings {
            drawing.drawings.applySyncedPages(companion.drawings?.pages ?? [:])
        }
    }

    /// Shows the settings iCloud sync stored for the document, as at open, but during the talk only
    /// after it. The timer has its own rule: a time that has started never changes.
    func showSyncedSettings() {
        timer.applySyncedTimer(from: companion.settings)
        showSyncedViewSettings()
    }

    /// The talk ended: what waited for it shows now.
    func talkEnded() {
        guard hasWaitingSyncedSettings else { return }
        showSyncedViewSettings()
    }

    private func showSyncedViewSettings() {
        hasWaitingSyncedSettings = isTalkRunning
        guard !isTalkRunning else { return }
        applyStoredSettings(companion.settings, appliesTimer: false)
    }
}
