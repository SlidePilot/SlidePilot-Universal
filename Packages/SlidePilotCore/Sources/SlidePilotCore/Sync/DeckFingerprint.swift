import Foundation

/// How a PDF is recognized on another device (SYNC-01, ADR 0025): by its bytes, its text and its
/// names. Computed in SlidePilotRendering (`DeckFingerprinter`), compared in `DeckMatching.swift`.
///
/// The JSON shape is part of the iCloud record, so keys and value types must not change after the
/// first release. Holds file and folder names of the user: never log it.
public struct DeckFingerprint: Sendable, Equatable {
    /// The version of the text normalization and hashes that this app computes. Raise it whenever
    /// `DeckPageText` changes, as text hashes of different versions are not comparable.
    public static let currentAlgorithm = 1

    /// The version `pageHashes` and `textHash` were computed with; may be newer than `currentAlgorithm`.
    public private(set) var algorithm: Int
    public private(set) var location: DeckLocation
    /// The PDF's Info title; `nil` if it is missing or blank.
    public private(set) var title: String?
    /// Whether the PDF itself was read. If not, only its names count, and everything below is
    /// missing except perhaps the page count.
    public private(set) var isContentRead: Bool
    /// Always known if the content was read.
    public private(set) var pageCount: Int?
    /// SHA-256 of the file's bytes, in hex: equal only for copies of the same file.
    public private(set) var fileHash: String?
    public private(set) var pageHashes: DeckPageHashes
    /// One hash over the text of all pages, with digits and repeated lines: tells whether two PDFs
    /// have exactly the same text. `nil` if there is no text.
    public private(set) var textHash: String?
    /// See `DeckMatching.swift`. Follows from the rest; in memory only.
    private(set) var matchKeys: [Int] = []

    /// A PDF that was read.
    init(
        algorithm: Int = currentAlgorithm, location: DeckLocation, title: String?, pageCount: Int,
        fileHash: String? = nil, pageHashes: DeckPageHashes = DeckPageHashes(), textHash: String? = nil
    ) {
        self.algorithm = algorithm
        self.location = location
        self.title = Self.nonBlank(title)
        isContentRead = true
        self.pageCount = pageCount
        self.fileHash = fileHash
        self.pageHashes = pageHashes
        self.textHash = textHash
        matchKeys = makeMatchKeys()
    }

    /// `pageTexts` has the text of every page as PDFKit reads it.
    public init(location: DeckLocation, title: String?, fileHash: String?, pageTexts: [String]) {
        self.init(
            location: location, title: title, pageCount: pageTexts.count, fileHash: fileHash,
            pageHashes: DeckPageText.hashes(of: pageTexts), textHash: DeckPageText.strictHash(of: pageTexts)
        )
    }

    /// A PDF that was not read, like one that is not downloaded or not found. `pageCount` may be
    /// known from elsewhere.
    public init(unreadAt location: DeckLocation, title: String? = nil, pageCount: Int? = nil) {
        algorithm = Self.currentAlgorithm
        self.location = location
        self.title = Self.nonBlank(title)
        isContentRead = false
        self.pageCount = pageCount
        pageHashes = DeckPageHashes()
        matchKeys = makeMatchKeys()
    }

    private static func nonBlank(_ title: String?) -> String? {
        title.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    }
}

extension DeckFingerprint: Codable {
    /// More pages than any real PDF has; a larger number means a damaged record.
    static let validPageCounts = 0...100_000

    private enum CodingKeys: String, CodingKey {
        case algorithm, fileName, storage, folderNames, title, isContentRead, pageCount, fileHash, pageHashes, textHash
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        algorithm = try container.decode(Int.self, forKey: .algorithm)
        location = DeckLocation(
            fileName: try container.decode(String.self, forKey: .fileName),
            storage: try container.decodeIfPresent(String.self, forKey: .storage),
            folderNames: try container.decodeIfPresent([String].self, forKey: .folderNames) ?? []
        )
        title = Self.nonBlank(try container.decodeIfPresent(String.self, forKey: .title))
        isContentRead = try container.decode(Bool.self, forKey: .isContentRead)
        pageCount = try container.decodeIfPresent(Int.self, forKey: .pageCount)
        fileHash = try container.decodeIfPresent(String.self, forKey: .fileHash)
        pageHashes = try container.decodeIfPresent(DeckPageHashes.self, forKey: .pageHashes) ?? DeckPageHashes()
        textHash = try container.decodeIfPresent(String.self, forKey: .textHash)

        func check(_ isValid: Bool, _ key: CodingKeys, _ problem: String) throws {
            if !isValid { throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: problem) }
        }
        try check(pageCount.map(Self.validPageCounts.contains) ?? !isContentRead, .pageCount, "Missing or impossible page count")
        try check(
            pageHashes.variants.allSatisfy { $0.isEmpty || $0.count == pageCount }, .pageHashes, "Not one hash per page"
        )
        let hasContent = fileHash != nil || textHash != nil || pageHashes.variants.contains { !$0.isEmpty }
        try check(isContentRead || !hasContent, .isContentRead, "Content of a PDF that was not read")
        matchKeys = makeMatchKeys()
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(algorithm, forKey: .algorithm)
        try container.encode(location.fileName, forKey: .fileName)
        if let storage = location.storage {
            try container.encode(storage, forKey: .storage)
            try container.encode(location.folderNames, forKey: .folderNames)
        }
        try container.encodeIfPresent(title, forKey: .title)
        try container.encode(isContentRead, forKey: .isContentRead)
        try container.encodeIfPresent(pageCount, forKey: .pageCount)
        try container.encodeIfPresent(fileHash, forKey: .fileHash)
        if isContentRead { try container.encode(pageHashes, forKey: .pageHashes) }
        try container.encodeIfPresent(textHash, forKey: .textHash)
    }
}

/// One hash per page in three variants, `nil` for a page with no text left; empty if there are
/// none. Which lines repeat on most pages can change when a slide is added, so a single limit
/// could change every hash; two versions are compared by the variant that fits best.
///
/// Plain strings, so that hashes of a newer algorithm decode whatever they look like.
public struct DeckPageHashes: Sendable, Equatable, Codable {
    /// Every line counts.
    var allLines: [String?] = []
    /// Without the lines whose words are all on at least 90 % of the pages.
    var without90: [String?] = []
    /// The same with 70 %.
    var without70: [String?] = []

    var variants: [[String?]] { [allLines, without90, without70] }

    init(allLines: [String?] = [], without90: [String?] = [], without70: [String?] = []) {
        self.allLines = allLines
        self.without90 = without90
        self.without70 = without70
    }

    public init(from decoder: any Decoder) throws {
        // A newer algorithm may have other variants.
        let container = try decoder.container(keyedBy: CodingKeys.self)
        allLines = try container.decodeIfPresent([String?].self, forKey: .allLines) ?? []
        without90 = try container.decodeIfPresent([String?].self, forKey: .without90) ?? []
        without70 = try container.decodeIfPresent([String?].self, forKey: .without70) ?? []
    }
}

/// The name of a PDF and, in a storage whose paths are the same on every device, its folder there.
/// Folders on the device itself are left out: they are no sign of the same deck and can hold the
/// user's name.
public struct DeckLocation: Sendable, Equatable {
    /// With its extension.
    public let fileName: String
    /// The iCloud container, such as "com~apple~CloudDocs" for iCloud Drive; `nil` for a local file.
    public let storage: String?
    /// The folders from the root of the storage down to the PDF; empty at the top level.
    public let folderNames: [String]

    public init(fileName: String, storage: String? = nil, folderNames: [String] = []) {
        self.fileName = fileName
        self.storage = storage
        self.folderNames = storage == nil ? [] : folderNames
    }

    /// Only parses the path. The Mac's Desktop and Documents folders have local paths also when
    /// they are in iCloud, so the caller has to map them (#400).
    public init(url: URL) {
        let folders = url.deletingLastPathComponent().pathComponents
        let root = folders.indices.dropFirst().first { folders[$0 - 1] == "Library" && folders[$0] == "Mobile Documents" }
        let inStorage = root.map { folders[($0 + 1)...] } ?? []
        self.init(fileName: url.lastPathComponent, storage: inStorage.first, folderNames: Array(inStorage.dropFirst()))
    }
}
