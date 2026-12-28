import Foundation

/// How the companion entry finds its PDF again (ADR 0012).
public struct PDFReference: Codable, Sendable, Equatable {
    /// Bookmark of the PDF; it follows renames and moves on the same volume.
    public var bookmark: Data
    /// The PDF's file name when it was last opened, for the orphaned data hint (NOTES-12)
    /// and the stored data overview (SET-07).
    public var fileName: String
    public var pageCount: Int
    /// The system's persistent document identifier, where one exists (iPadOS).
    public var documentIdentifier: Int?

    public init(bookmark: Data, fileName: String, pageCount: Int, documentIdentifier: Int? = nil) {
        self.bookmark = bookmark
        self.fileName = fileName
        self.pageCount = pageCount
        self.documentIdentifier = documentIdentifier
    }
}

/// Settings stored per document (SET-02). Every field is optional: `nil` means "not saved
/// for this document", so the app default or the global last-used value applies.
///
/// New fields are added as optionals and decoded leniently, so older files stay readable.
/// To add a setting: add the property, its case in `CodingKeys`, its row in `CodingKeys.reach`,
/// its lenient decode line, and set it in the test sample (`DocumentSettingsKeysTests`). The
/// compiler asks for the row and the tests for the rest; no other code names a setting.
/// The curtain state is never stored (CUR-03).
public struct DocumentSettings: Sendable, Equatable {
    /// The presenter layout of this document (LAY-05).
    public var layout: PresenterLayout?
    /// Whether the slide navigator sidebar is shown (LAY-06).
    public var isNavigatorDisplayed: Bool?
    /// The legacy notes file next to the PDF is not loaded automatically any more (NOTES-08):
    /// the user chose Don't Import, or the file failed to load.
    public var declinedLegacyNotes: Bool?
    /// Whether the pointer is shown (PTR-07).
    public var isPointerDisplayed: Bool?
    /// The pointer's appearance (PTR-07).
    public var pointerAppearance: PointerAppearance?
    /// Text or split notes (NOTES-01); wins over the PDF's keywords (NOTES-03).
    public var notesMode: NotesMode?
    /// The split position (NOTES-02); wins over the PDF's keywords (NOTES-03).
    public var notesPosition: NotesPosition?
    /// Whether build steps are grouped into frames (NAV-10).
    public var groupsBuildSteps: Bool?
    /// Whether the timer is on (TIME-04). Not the elapsed time or whether it runs.
    public var timerMode: TimeMode?
    /// The set time in whole seconds (TIME-03), kept while the timer is off so Set Timer
    /// offers it again.
    public var timerDuration: Int?
    /// The point in time the timer counts down to (TIME-10). One that has passed is dropped
    /// on open. Stays on this device: not in `.slidepilot` files and not synced.
    public var timerEndTime: Date?

    public init(
        layout: PresenterLayout? = nil, isNavigatorDisplayed: Bool? = nil, declinedLegacyNotes: Bool? = nil,
        isPointerDisplayed: Bool? = nil, pointerAppearance: PointerAppearance? = nil
    ) {
        self.layout = layout
        self.isNavigatorDisplayed = isNavigatorDisplayed
        self.declinedLegacyNotes = declinedLegacyNotes
        self.isPointerDisplayed = isPointerDisplayed
        self.pointerAppearance = pointerAppearance
    }

    public var isEmpty: Bool { self == DocumentSettings() }

    /// Stores the timer's mode, set time and end time (TIME-03, TIME-04, TIME-10): after Set
    /// Timer, Turn Off Timer and a Reset Time that drops the end time, also from a remote
    /// controller. A timer from iCloud sync that waits for Reset Time stays stored (SYNC-02).
    public mutating func storeTimer(of timer: PresentationTimer) {
        timerMode = timer.waitingSetting?.mode ?? timer.mode
        timerDuration = timer.waitingSetting?.duration ?? timer.timerDuration
        // An end time stored with a waiting timer (a takeover, NOTES-12) stays for the next open;
        // Reset Time drops it.
        if timer.waitingSetting == nil || timer.endTime != nil { timerEndTime = timer.endTime }
    }
}

extension DocumentSettings: Codable {
    /// One case per stored property, under the name it is stored and synced with. A property
    /// without a case is never stored; the tests catch it (`DocumentSettingsKeysTests`).
    enum CodingKeys: String, CodingKey, CaseIterable {
        case layout, isNavigatorDisplayed, declinedLegacyNotes
        case isPointerDisplayed, pointerAppearance
        case notesMode, notesPosition
        case groupsBuildSteps
        case timerMode, timerDuration, timerEndTime
    }

    typealias Key = CodingKeys

    /// A damaged or unknown field falls back to "not saved" instead of failing the entry.
    /// Encoding is synthesized: `encodeIfPresent` per field, under `CodingKeys`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func lenient<Value: Decodable>(_ key: Key) -> Value? {
            try? container.decodeIfPresent(Value.self, forKey: key)
        }
        layout = lenient(.layout)
        isNavigatorDisplayed = lenient(.isNavigatorDisplayed)
        declinedLegacyNotes = lenient(.declinedLegacyNotes)
        isPointerDisplayed = lenient(.isPointerDisplayed)
        pointerAppearance = lenient(.pointerAppearance)
        notesMode = lenient(.notesMode)
        notesPosition = lenient(.notesPosition)
        groupsBuildSteps = lenient(.groupsBuildSteps)
        timerMode = lenient(.timerMode)
        timerDuration = lenient(.timerDuration)
        timerEndTime = lenient(.timerEndTime)
    }
}

extension DocumentSettings {
    /// Where a setting goes besides this device's companion file.
    struct Reach: Sendable, Equatable {
        /// Whether it syncs between the user's devices through iCloud (SYNC-02, ADR 0025).
        let syncs: Bool
        /// Whether `.slidepilot` files hold it (NOTES-11, ADR 0019).
        let inFiles: Bool
    }
}

extension DocumentSettings.CodingKeys {
    /// The one place that decides, per setting, whether it syncs and whether `.slidepilot` files
    /// hold it. One row per setting and never a `default:` case, so a new setting does not compile
    /// until its row is decided.
    var reach: DocumentSettings.Reach {
        switch self {
        // This device's screen (LAY-05). Before this row could say `syncs: true`, `PresenterLayout`
        // needs a sorted encoding: it encodes dictionaries keyed by an enum as arrays in no fixed
        // order, so equal layouts would read as different.
        case .layout: .init(syncs: false, inFiles: true)
        // This device's screen (LAY-06).
        case .isNavigatorDisplayed: .init(syncs: false, inFiles: true)
        // About the legacy notes file next to this PDF (NOTES-08).
        case .declinedLegacyNotes: .init(syncs: true, inFiles: false)
        case .isPointerDisplayed: .init(syncs: true, inFiles: true)
        case .pointerAppearance: .init(syncs: true, inFiles: true)
        case .notesMode: .init(syncs: true, inFiles: true)
        case .notesPosition: .init(syncs: true, inFiles: true)
        case .groupsBuildSteps: .init(syncs: true, inFiles: true)
        case .timerMode: .init(syncs: true, inFiles: true)
        case .timerDuration: .init(syncs: true, inFiles: true)
        // The moment of one talk on this device (TIME-10).
        case .timerEndTime: .init(syncs: false, inFiles: false)
        }
    }
}

/// The text notes of a document (NOTES-10): one encoded document per page, in page order.
///
/// Core only stores the bytes and their format; SlidePilotRendering converts them
/// (`CompanionNotesRTF`). The page count is independent of the PDF's: after a reload with
/// fewer pages, notes of the missing pages are kept; pages beyond the stored ones have none.
public struct CompanionNotes: Codable, Sendable, Equatable {
    /// How the pages are encoded. A struct, not an enum, so a format added later still
    /// decodes and its notes are kept instead of being dropped.
    public struct Format: RawRepresentable, Codable, Sendable, Hashable {
        public let rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue
        }

        /// One RTF document per page; fonts are stored by name, so Mac and iPad read the same notes.
        public static let rtf = Format(rawValue: "rtf")
    }

    public var format: Format
    /// Empty data is a page without notes.
    public var pages: [Data]
    /// Pages whose frame does not share one note (NOTES-14). Not the frames themselves:
    /// like the notes, the choice belongs to the page numbers. Optional in the
    /// file: versions before 2.1 neither write nor need it.
    public var separatePages: Set<Int>

    public init(format: Format, pages: [Data], separatePages: Set<Int> = []) {
        self.format = format
        self.pages = pages
        self.separatePages = separatePages
    }

    private enum CodingKeys: String, CodingKey {
        case format, pages, separatePages
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = try container.decode(Format.self, forKey: .format)
        pages = try container.decode([Data].self, forKey: .pages)
        // Lenient: the notes are complete without it.
        separatePages = (try? container.decodeIfPresent(Set<Int>.self, forKey: .separatePages)) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(format, forKey: .format)
        try container.encode(pages, forKey: .pages)
        if !separatePages.isEmpty {
            try container.encode(separatePages.sorted(), forKey: .separatePages)
        }
    }

    public var isEmpty: Bool { pages.allSatisfy(\.isEmpty) }

    /// Whether `page` has notes; `false` for pages past the stored ones.
    public func hasNotes(onPage page: Int) -> Bool {
        pages.indices.contains(page) && !pages[page].isEmpty
    }
}

/// Everything SlidePilot stores for one PDF: one entry per companion file in the app
/// container (NOTES-10, ADR 0012).
public struct CompanionEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var pdf: PDFReference
    /// Updated on every open; the expiry counts from here, not from the last save (SET-03).
    public var lastOpened: Date
    public var settings: DocumentSettings
    /// Text notes (NOTES-10); `nil` until notes were written.
    public var notes: CompanionNotes?
    /// Drawings (DRAW-07); `nil` while "Save drawings" is off or nothing was drawn.
    public var drawings: CompanionDrawings?
    /// Entries for other PDFs whose orphaned data the user declined to take over for this
    /// PDF (NOTES-12), so the app does not ask again for that pair.
    public var declinedOrphans: Set<UUID>

    public init(
        id: UUID = UUID(),
        pdf: PDFReference,
        lastOpened: Date,
        settings: DocumentSettings = DocumentSettings(),
        notes: CompanionNotes? = nil,
        drawings: CompanionDrawings? = nil,
        declinedOrphans: Set<UUID> = []
    ) {
        self.id = id
        self.pdf = pdf
        self.lastOpened = lastOpened
        self.settings = settings
        self.notes = notes
        self.drawings = drawings
        self.declinedOrphans = declinedOrphans
    }

    private enum CodingKeys: String, CodingKey {
        case id, pdf, lastOpened, settings, notes, drawings, declinedOrphans
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Without these the entry cannot be matched to its PDF, so they are required.
        id = try container.decode(UUID.self, forKey: .id)
        pdf = try container.decode(PDFReference.self, forKey: .pdf)
        lastOpened = (try? container.decode(Date.self, forKey: .lastOpened)) ?? .distantPast
        settings = (try? container.decode(DocumentSettings.self, forKey: .settings)) ?? DocumentSettings()
        // Strict: damaged notes make the whole file unreadable, so a save never replaces
        // them with nothing.
        notes = try container.decodeIfPresent(CompanionNotes.self, forKey: .notes)
        drawings = try container.decodeIfPresent(CompanionDrawings.self, forKey: .drawings)
        declinedOrphans = (try? container.decode(Set<UUID>.self, forKey: .declinedOrphans)) ?? []
    }

    /// Whether the entry holds user content (notes, drawings) that never expires (ADR 0012).
    public var holdsUserContent: Bool {
        !(notes?.isEmpty ?? true) || !(drawings?.isEmpty ?? true)
    }

    /// Entries that hold only settings expire 12 months after the last open (SET-03).
    public static let settingsLifetime = DateComponents(month: 12)

    public func isExpired(at now: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Bool {
        Self.isExpired(holdsUserContent: holdsUserContent, lastOpened: lastOpened, at: now, calendar: calendar)
    }

    /// The rule for an entry and for its record in iCloud (`SyncedDeck.isExpired`).
    static func isExpired(
        holdsUserContent: Bool, lastOpened: Date, at now: Date, calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> Bool {
        guard !holdsUserContent, let expiry = calendar.date(byAdding: settingsLifetime, to: lastOpened) else { return false }
        return now >= expiry
    }
}

/// The versioned file format of a companion entry (NOTES-10).
///
/// The file is JSON: `{"formatVersion": 1, "entry": {…}}`. Readers ignore unknown keys, so
/// adding optional fields keeps the version. The version only goes up when a field changes
/// its meaning; `decode` then migrates older versions.
public enum CompanionFileFormat {
    public static let currentVersion = 1
    /// File extension of entries in the container.
    public static let fileExtension = "json"

    public enum DecodingError: Error, Equatable, Sendable {
        /// The data is not a companion file.
        case unreadable
    }

    /// A decoded file. `isFromNewerVersion` entries were written by a later app version;
    /// they are used but never overwritten, so fields this version does not know survive.
    public struct Decoded: Sendable, Equatable {
        public var entry: CompanionEntry
        public var formatVersion: Int
        public var isFromNewerVersion: Bool { formatVersion > CompanionFileFormat.currentVersion }
    }

    private struct Envelope: Codable {
        var formatVersion: Int
        var entry: CompanionEntry
    }

    private struct VersionOnly: Decodable {
        var formatVersion: Int
    }

    public static func encode(_ entry: CompanionEntry) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Envelope(formatVersion: currentVersion, entry: entry))
    }

    public static func decode(_ data: Data) throws(DecodingError) -> Decoded {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let version = try? decoder.decode(VersionOnly.self, from: data).formatVersion,
              version >= 1,
              let envelope = try? decoder.decode(Envelope.self, from: data)
        else { throw .unreadable }
        return Decoded(entry: envelope.entry, formatVersion: version)
    }
}
