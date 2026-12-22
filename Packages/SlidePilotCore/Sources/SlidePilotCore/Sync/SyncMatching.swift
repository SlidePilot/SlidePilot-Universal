import CryptoKit
import Foundation

/// What happens to a PDF's entry and the one candidate that matches it best (SYNC-01, ADR 0025,
/// "How a match is carried out").
enum SyncMatchDecision: Sendable, Equatable {
    /// Silently: link the entry and the record, or take the lost entry over.
    case attach
    /// Ask once. `joinsData`: both sides hold notes or drawings, so a yes joins them.
    case ask(joinsData: Bool)
}

/// The one decision of matching: which candidate a PDF belongs to and whether to attach it
/// silently or to ask. Pure; the engine carries the decision out by the kind of the candidate.
enum SyncMatching {
    struct Candidate<ID: Sendable>: Sendable {
        var id: ID
        var fingerprint: DeckFingerprint
        /// A page with note text, or a canvas with a stroke or a background. Deck settings and
        /// `lastOpened` do not count.
        var hasNotesOrDrawings: Bool
    }

    /// `nil` means no match: none, ambiguous, or a weak match with a candidate that holds no notes
    /// or drawings, which is not worth a question.
    ///
    /// | Best match | Content identical | Notes or drawings | Decision |
    /// |---|---|---|---|
    /// | none, or ambiguous | | | no match |
    /// | strong | yes | any | attach |
    /// | strong | no | on at most one side | attach |
    /// | strong | no | on both sides | ask (joining) |
    /// | weak | | not on the candidate | no match |
    /// | weak | | only on the candidate | ask |
    /// | weak | | on both sides | ask (joining) |
    static func decide<ID: Sendable>(
        fingerprint: DeckFingerprint, hasNotesOrDrawings: Bool, candidates: [Candidate<ID>]
    ) -> (candidate: Candidate<ID>, decision: SyncMatchDecision)? {
        let indexed = candidates.indices.map { (id: $0, fingerprint: candidates[$0].fingerprint) }
        guard let best = fingerprint.bestMatch(among: indexed) else { return nil }
        let candidate = candidates[best.id]
        let both = hasNotesOrDrawings && candidate.hasNotesOrDrawings
        switch best.match {
        case .none:
            return nil
        case .strong:
            if fingerprint.contentMatch(with: candidate.fingerprint) == .identical || !both {
                return (candidate, .attach)
            }
            return (candidate, .ask(joinsData: true))
        case .weak:
            guard candidate.hasNotesOrDrawings else { return nil }
            return (candidate, .ask(joinsData: both))
        }
    }
}

/// A question to the user (SYNC-04, #404): the open PDF matches a synced deck, but not so surely
/// that its data may be attached without asking.
public struct SyncJoinQuestion: Sendable, Equatable, Identifiable {
    /// The open PDF's entry.
    public let entryID: UUID
    public let recordName: String
    /// Of the synced deck, to name it in the question. Never log it.
    public let fileName: String
    /// Both sides hold notes or drawings: a yes joins them.
    public let joinsData: Bool

    public var id: String { "\(entryID.uuidString)/\(recordName)" }

    public init(entryID: UUID, recordName: String, fileName: String, joinsData: Bool) {
        self.entryID = entryID
        self.recordName = recordName
        self.fileName = fileName
        self.joinsData = joinsData
    }
}

/// What a document has to do after `SyncEngine.pdfDidOpen` (NOTES-12 with sync).
public enum SyncOpenOutcome: Sendable, Equatable {
    /// NOTES-12 applies as without sync.
    case none
    /// The entry of a PDF that is not found belongs to this PDF: take it over without asking.
    case takeOver(UUID)
    /// Offer this entry as NOTES-12 does, instead of the store's candidate.
    case offer(UUID)
    /// The PDF got synced data or has a question about a record: no NOTES-12 offer.
    case synced
}

/// The name of a new record for a PDF whose content was read (ADR 0025): the same on every device,
/// so two devices that each create a record for the same file meet in one record.
enum SyncRecordName {
    private static let prefix = "SlidePilot sync record name 1\n"

    /// `nil` for a fingerprint without a file hash, such as one of names only.
    static func derived(from fingerprint: DeckFingerprint) -> String? {
        guard fingerprint.isContentRead, let fileHash = fingerprint.fileHash else { return nil }
        var bytes = Array(SHA256.hash(data: Data((prefix + fileHash).utf8)).prefix(16))
        // A version 8 (custom) UUID of RFC 9562, so it reads as a well-formed UUID.
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
        return uuid.uuidString
    }
}
