import Foundation
import SlidePilotCore
import SlidePilotRendering

/// The fingerprints of PDFs for iCloud sync (SYNC-01, ADR 0025). Everything here runs off the
/// main actor and never calls the engine.
nonisolated enum SyncFingerprints {
    /// The PDF of an open document: its bytes on screen and where it is.
    @concurrent
    static func openPDF(data: Data, url: URL, pageCount: Int) async -> SyncPDF {
        let place = place(of: url)
        let fingerprint = await DeckFingerprinter.fingerprint(of: data, location: place.location)
            ?? DeckFingerprint(unreadAt: place.location, pageCount: pageCount)
        return SyncPDF(fingerprint: fingerprint, modified: place.modified)
    }

    /// The PDF of an entry that is not open (`SyncEngine.FingerprintSource`): read from the file
    /// its bookmark finds. Names only if the PDF is not found or is in iCloud and not
    /// downloaded; a download is never started.
    @concurrent
    static func unopened(_ entry: CompanionEntry) async -> SyncPDF {
        let namesOnly = DeckFingerprint(unreadAt: DeckLocation(fileName: entry.pdf.fileName), pageCount: entry.pdf.pageCount)
        guard let resolved = FileBookmarkLocator().resolve(entry.pdf.bookmark) else {
            return SyncPDF(fingerprint: namesOnly, modified: nil as Date?)
        }
        let url = resolved.url
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if isAccessing { url.stopAccessingSecurityScopedResource() }
        }
        let place = place(of: url)
        guard place.isDownloaded, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return SyncPDF(fingerprint: DeckFingerprint(unreadAt: place.location, pageCount: entry.pdf.pageCount), modified: place.modified)
        }
        let fingerprint = await DeckFingerprinter.fingerprint(of: data, location: place.location)
            ?? DeckFingerprint(unreadAt: place.location, pageCount: entry.pdf.pageCount)
        return SyncPDF(fingerprint: fingerprint, modified: place.modified)
    }

    private struct Place {
        var location: DeckLocation
        var modified: Date?
        /// Not an iCloud item, or one with a local copy.
        var isDownloaded: Bool
    }

    /// The caller holds the security scope of `url` if it needs one.
    private static func place(of url: URL) -> Place {
        var url = url
        url.removeAllCachedResourceValues()
        let values = try? url.resourceValues(forKeys: [
            .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .contentModificationDateKey,
        ])
        let isICloudItem = values?.isUbiquitousItem ?? false
        let status = values?.ubiquitousItemDownloadingStatus
        return Place(
            location: DeckLocation(url: url, isICloudItem: isICloudItem, homeDirectory: SyncHomeDirectory.user),
            modified: values?.contentModificationDate,
            isDownloaded: !isICloudItem || status == .current || status == .downloaded
        )
    }
}
