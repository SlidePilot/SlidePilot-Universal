import CryptoKit
import Foundation
import PDFKit
import SlidePilotCore

/// Reads what a `DeckFingerprint` (Core) needs from a PDF (SYNC-01, ADR 0025).
public enum DeckFingerprinter {
    /// Reads `data` off the calling actor, which takes a moment on long decks. The whole page
    /// counts, also the notes half of split notes, so the result does not depend on a setting.
    /// `nil` if the PDF cannot be read or the task was cancelled.
    @concurrent
    public static func fingerprint(of data: Data, location: DeckLocation) async -> DeckFingerprint? {
        guard let document = PDFDocument(data: data), !document.isLocked else { return nil }
        var texts: [String] = []
        texts.reserveCapacity(document.pageCount)
        for index in 0..<document.pageCount {
            if Task.isCancelled { return nil }
            texts.append(autoreleasepool { document.page(at: index)?.string ?? "" })
        }
        let title = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        // Hashing a large file takes a moment too.
        if Task.isCancelled { return nil }
        let fileHash = SHA256.hash(data: data).map { byte in
            let hex = String(byte, radix: 16)
            return byte < 16 ? "0" + hex : hex
        }.joined()
        let fingerprint = DeckFingerprint(location: location, title: title, fileHash: fileHash, pageTexts: texts)
        return Task.isCancelled ? nil : fingerprint
    }
}
