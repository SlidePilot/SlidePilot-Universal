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
        guard isCurrent(id), let settings = await companion.applySyncOutcome(outcome) else { return }
        session.applyStoredSettings(settings)
        // The takeover happened: the engine learns about the entry that took the PDF over even
        // when a newer step began meanwhile, since that one found the old entry and gives up.
        func holds(_ id: UUID) -> Bool { !companion.isReleased && companion.entry?.id == id }
        guard let takenOver = companion.entry?.id, takenOver != id, holds(takenOver) else { return }
        let next = await engine.pdfDidOpen(entry: takenOver, pdf: pdf)
        guard holds(takenOver) else { return }
        if let settings = await companion.applySyncOutcome(next) {
            session.applyStoredSettings(settings)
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
    /// Whether iCloud sync may change the document now (`DocumentCompanion.acceptsSyncedChange`):
    /// not during this device's stroke or while an input method has marked text in the notes.
    /// Both end on their own; then the refused change is tried again.
    var acceptsSyncedChange: Bool {
        drawing.drawings.liveStroke == nil && !notes.isComposing
    }

    /// The open document's entry changed elsewhere (SYNC-02, `DocumentCompanion.onStoredChange`).
    /// Notes are read from the companion, so the editor shows them by itself. From sync, settings
    /// take the path of stored settings at open; the timer only changes when its stored values do,
    /// so a running time goes on. From another window on the same PDF, the settings stay as this
    /// window shows them. The page shown and everything that does not sync stay.
    func applyStoredChange(from source: DocumentCompanion.ChangeSource, savesDrawings: Bool) {
        if source == .sync {
            let settings = companion.settings
            var shownTimer = DocumentSettings()
            shownTimer.storeTimer(of: timer)
            applyStoredSettings(settings, appliesTimer: false)
            timer.applySyncedTimer(from: settings, replacing: shownTimer)
        }
        if savesDrawings {
            drawing.drawings.applySyncedPages(companion.drawings?.pages ?? [:])
        }
    }
}
