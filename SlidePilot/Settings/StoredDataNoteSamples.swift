#if DEBUG
import Foundation
import SlidePilotCore

/// One sample row for every note of Stored Document Data (SYNC-08), for the Mac snapshot and,
/// with `-SlidePilotStoredDataNoteSamples`, below the list in a Debug build: most of these states
/// cannot be produced on demand in a simulator. Fixture names only.
enum StoredDataNoteSamples {
    static var isShown: Bool { ProcessInfo.processInfo.arguments.contains("-SlidePilotStoredDataNoteSamples") }

    static let rows: [(item: StoredDataItem, note: SyncEntryNote)] = {
        let notes: [(SyncEntryNote, isPDFFound: Bool)] = [
            (.otherAccount, true), (.otherAccountNeedsUpdate, true), (.otherAccountUnsupportedData, true),
            (.waitingForAnswer, true), (.waitingForAnswerPDFNotFound, false), (.needsUpdate, true),
            (.damagedRecord, true), (.notesNotJoined(page: 4), true), (.notesNotJoined(page: nil), true),
            (.unsupportedData, true), (.notEncodable, true), (.notUploadedYet, true),
        ]
        let opened = Date(timeIntervalSince1970: 1_798_000_000)
        return notes.enumerated().map { index, sample in
            let item = StoredDataItem(
                id: UUID(), fileName: "plain-slides-\(index + 1).pdf", kinds: [.notes, .settings],
                lastOpened: opened, byteCount: 2_048, isPDFFound: sample.isPDFFound
            )
            return (item, sample.0)
        }
    }()
}
#endif
