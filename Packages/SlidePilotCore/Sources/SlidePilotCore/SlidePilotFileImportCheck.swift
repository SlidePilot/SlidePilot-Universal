import Foundation

/// What importing a `.slidepilot` file into a PDF would do (NOTES-11): it imports at once
/// when no stored data is replaced, nothing differs and nothing is left out; otherwise the
/// app asks first and says why, in the order of `reasons`.
public struct SlidePilotFileImportCheck: Sendable, Equatable {
    /// The PDF's data that the import replaces.
    public struct Replaced: OptionSet, Sendable, Hashable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        public static let notes = Replaced(rawValue: 1 << 0)
        /// Only with Save drawings on: otherwise the import keeps the drawings.
        public static let drawings = Replaced(rawValue: 1 << 1)
        /// A stored setting that the file sets to another value.
        public static let settings = Replaced(rawValue: 1 << 2)
    }

    /// Why the app asks before importing.
    public enum Reason: Sendable, Hashable {
        /// Stored data is replaced (`replaced`).
        case replacesData
        /// The file was exported for a PDF with another name.
        case fileName
        /// The file was exported for a PDF with another page count.
        case pageCount
        /// The file has drawings, but Save drawings is off.
        case skipsDrawings
    }

    public let replaced: Replaced
    public let reasons: [Reason]

    public var replacesData: Bool { !replaced.isEmpty }
    public var needsConfirmation: Bool { !reasons.isEmpty }

    /// - Parameters:
    ///   - pdfFileName: The PDF's file name; `nil` when it has none, which is no mismatch.
    ///   - entry: The PDF's stored data.
    ///   - savesDrawings: Whether Save drawings is on: only then are drawings imported.
    ///   - hasDrawingsOnScreen: Whether the open PDF shows drawings, which an import with
    ///     Save drawings on replaces too.
    public init(
        file: SlidePilotFile, pdfFileName: String?, pageCount: Int,
        entry: CompanionEntry, savesDrawings: Bool, hasDrawingsOnScreen: Bool = false
    ) {
        var replaced: Replaced = []
        if let notes = entry.notes, !notes.isEmpty || !notes.separatePages.isEmpty {
            replaced.insert(.notes)
        }
        if savesDrawings && (entry.drawings?.isEmpty == false || hasDrawingsOnScreen) {
            replaced.insert(.drawings)
        }
        if entry.settings.isChanged(byOverriding: file.settings) {
            replaced.insert(.settings)
        }
        self.replaced = replaced

        let mismatch = file.mismatch(withPDFNamed: pdfFileName, pageCount: pageCount)
        var reasons: [Reason] = []
        if !replaced.isEmpty { reasons.append(.replacesData) }
        if mismatch.contains(.fileName) { reasons.append(.fileName) }
        if mismatch.contains(.pageCount) { reasons.append(.pageCount) }
        if file.drawings != nil && !savesDrawings { reasons.append(.skipsDrawings) }
        self.reasons = reasons
    }
}

extension DocumentSettings {
    /// Whether `overridden(by: other)` replaces a value stored here with another one. A
    /// value that is not stored yet is not replaced: nothing of the user's is lost.
    public func isChanged(byOverriding other: DocumentSettings) -> Bool {
        func changes<Value: Equatable>(_ key: KeyPath<DocumentSettings, Value?>) -> Bool {
            guard let stored = self[keyPath: key], let new = other[keyPath: key] else { return false }
            return stored != new
        }
        // The fields of `overridden(by:)`.
        return changes(\.layout) || changes(\.isNavigatorDisplayed)
            || changes(\.isPointerDisplayed) || changes(\.pointerAppearance)
            || changes(\.notesMode) || changes(\.notesPosition) || changes(\.groupsBuildSteps)
            || changes(\.timerMode) || changes(\.timerDuration)
    }
}
