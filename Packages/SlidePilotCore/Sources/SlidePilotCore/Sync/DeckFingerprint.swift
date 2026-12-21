import Foundation

/// How a PDF is recognized on another device (SYNC-01, ADR 0025): never by a path, only by its
/// names, title, page count and page texts. Computed in SlidePilotRendering (`DeckFingerprinter`),
/// compared in `DeckMatching.swift`.
///
/// The JSON shape is part of the iCloud record, so keys and value types must not change. Holds
/// file and folder names of the user: never log it.
public struct DeckFingerprint: Sendable, Equatable, Codable {
    /// The version of the text normalization and hash that this app computes. Raise it whenever
    /// `DeckPageText` changes, as hashes of different versions are not comparable.
    public static let currentAlgorithm = 1

    /// The version `pageHashes` were computed with; may be newer than `currentAlgorithm`.
    public var algorithm: Int
    /// With its extension.
    public var fileName: String
    /// The last two folder names, the outer one first; fewer if the system gives fewer.
    public var folderNames: [String]
    /// The PDF's Info title; `nil` if it is missing or blank.
    public var title: String?
    public var pageCount: Int
    /// One per page, `nil` for a page with no text left; empty if the PDF could not be read.
    /// Plain strings, so that hashes of a newer algorithm decode whatever they look like.
    public var pageHashes: [String?]
    /// One hash over the text of all pages, with digits and repeated lines: tells whether two
    /// PDFs have exactly the same text. `nil` if there is no text; then no match is exact.
    public var textHash: String?

    public init(
        algorithm: Int = currentAlgorithm, location: DeckLocation, title: String?, pageCount: Int,
        pageHashes: [String?], textHash: String? = nil
    ) {
        self.algorithm = algorithm
        fileName = location.fileName
        folderNames = location.folderNames
        self.title = title.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        self.pageCount = pageCount
        self.pageHashes = pageHashes
        self.textHash = textHash
    }

    /// `pageTexts` has the text of every page as PDFKit reads it.
    public init(location: DeckLocation, title: String?, pageTexts: [String]) {
        self.init(
            location: location, title: title, pageCount: pageTexts.count,
            pageHashes: DeckPageText.hashes(of: pageTexts), textHash: DeckPageText.strictHash(of: pageTexts)
        )
    }
}

/// The names of a PDF and its folders, without the rest of its path.
public struct DeckLocation: Sendable, Equatable {
    public var fileName: String
    /// The last two folder names, the outer one first.
    public var folderNames: [String]

    public init(fileName: String, folderNames: [String]) {
        self.fileName = fileName
        self.folderNames = folderNames
    }

    public init(url: URL) {
        fileName = url.lastPathComponent
        folderNames = url.deletingLastPathComponent().pathComponents.filter { $0 != "/" }.suffix(2)
    }
}
