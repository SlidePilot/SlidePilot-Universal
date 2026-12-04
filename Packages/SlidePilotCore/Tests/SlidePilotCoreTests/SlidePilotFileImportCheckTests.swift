import Foundation
import SlidePilotCore
import Testing

// NOTES-11: when importing a .slidepilot file asks first, and why.
@Suite
struct SlidePilotFileImportCheckTests {
    private static let notes = CompanionNotes(format: .rtf, pages: [Data("{\\rtf1 a}".utf8), Data()])
    private static let drawings = CompanionDrawings(pages: [
        0: PageDrawing(strokes: [DrawingStroke(color: .blue, points: [RelativePoint(x: 0.25, y: 0.5), RelativePoint(x: 0.75, y: 0.5)])]),
    ])

    private static func entry(
        notes: CompanionNotes? = nil, drawings: CompanionDrawings? = nil, settings: DocumentSettings = DocumentSettings()
    ) -> CompanionEntry {
        CompanionEntry(
            pdf: PDFReference(bookmark: Data(), fileName: "talk.pdf", pageCount: 2),
            lastOpened: Date(timeIntervalSince1970: 0),
            settings: settings, notes: notes, drawings: drawings
        )
    }

    private static func file(
        pdfFileName: String = "talk.pdf", pageCount: Int = 2,
        drawings: CompanionDrawings? = nil, settings: DocumentSettings = DocumentSettings()
    ) -> SlidePilotFile {
        SlidePilotFile(
            pdfFileName: pdfFileName, pdfPageCount: pageCount, exportedAt: Date(timeIntervalSince1970: 0),
            settings: settings, notes: notes, drawings: drawings
        )
    }

    /// Every combination of the PDF's data, a mismatch, Save drawings and drawings in the file.
    @Test(arguments: [false, true], [false, true])
    func table(savesDrawings: Bool, fileHasDrawings: Bool) {
        struct Row {
            let entry: CompanionEntry
            let onScreen: Bool
            let pdfFileName: String?
            let pageCount: Int
            let replaced: SlidePilotFileImportCheck.Replaced
            let mismatch: [SlidePilotFileImportCheck.Reason]
        }
        let drawingsIfSaved: SlidePilotFileImportCheck.Replaced = savesDrawings ? .drawings : []
        let rows = [
            // No data, same PDF.
            Row(entry: Self.entry(), onScreen: false, pdfFileName: "talk.pdf", pageCount: 2, replaced: [], mismatch: []),
            // Notes, stored drawings, drawings only on screen, all of them.
            Row(entry: Self.entry(notes: Self.notes), onScreen: false, pdfFileName: "talk.pdf", pageCount: 2, replaced: .notes, mismatch: []),
            Row(entry: Self.entry(drawings: Self.drawings), onScreen: false, pdfFileName: "talk.pdf", pageCount: 2, replaced: drawingsIfSaved, mismatch: []),
            Row(entry: Self.entry(), onScreen: true, pdfFileName: "talk.pdf", pageCount: 2, replaced: drawingsIfSaved, mismatch: []),
            Row(entry: Self.entry(notes: Self.notes, drawings: Self.drawings), onScreen: true, pdfFileName: "talk.pdf", pageCount: 2, replaced: SlidePilotFileImportCheck.Replaced.notes.union(drawingsIfSaved), mismatch: []),
            // Mismatches: name, page count, both; no PDF name is no mismatch.
            Row(entry: Self.entry(), onScreen: false, pdfFileName: "other.pdf", pageCount: 2, replaced: [], mismatch: [.fileName]),
            Row(entry: Self.entry(), onScreen: false, pdfFileName: "talk.pdf", pageCount: 5, replaced: [], mismatch: [.pageCount]),
            Row(entry: Self.entry(notes: Self.notes), onScreen: false, pdfFileName: "other.pdf", pageCount: 5, replaced: .notes, mismatch: [.fileName, .pageCount]),
            Row(entry: Self.entry(), onScreen: false, pdfFileName: nil, pageCount: 2, replaced: [], mismatch: []),
        ]
        for row in rows {
            let check = SlidePilotFileImportCheck(
                file: Self.file(drawings: fileHasDrawings ? Self.drawings : nil),
                pdfFileName: row.pdfFileName, pageCount: row.pageCount,
                entry: row.entry, savesDrawings: savesDrawings, hasDrawingsOnScreen: row.onScreen
            )
            var reasons: [SlidePilotFileImportCheck.Reason] = row.replaced.isEmpty ? [] : [.replacesData]
            reasons += row.mismatch
            if fileHasDrawings && !savesDrawings { reasons.append(.skipsDrawings) }
            #expect(check.replaced == row.replaced)
            #expect(check.replacesData == !row.replaced.isEmpty)
            #expect(check.reasons == reasons)
            #expect(check.needsConfirmation == !reasons.isEmpty)
        }
    }

    /// #329: with Save drawings off the import keeps the drawings on screen, so they are not
    /// data to replace, and a matching file imports without a question.
    @Test func drawingsOnScreenAreKeptWithSaveDrawingsOff() {
        let check = SlidePilotFileImportCheck(
            file: Self.file(), pdfFileName: "talk.pdf", pageCount: 2,
            entry: Self.entry(), savesDrawings: false, hasDrawingsOnScreen: true
        )
        #expect(!check.needsConfirmation)
    }

    @Test func notesThatOnlyKeepBuildStepsApartAreReplaced() {
        let notes = CompanionNotes(format: .rtf, pages: [], separatePages: [1])
        let check = SlidePilotFileImportCheck(
            file: Self.file(), pdfFileName: "talk.pdf", pageCount: 2,
            entry: Self.entry(notes: notes), savesDrawings: false
        )
        #expect(check.replaced == .notes)
    }

    /// Settings ask only when a stored value would change: settings the PDF does not have yet,
    /// or equal values, lose nothing.
    @Test func settingsAskOnlyWhenAStoredValueChanges() {
        let single = DocumentSettings(layout: PresenterLayout(arrangement: .single))
        let double = DocumentSettings(layout: PresenterLayout(arrangement: .double))
        let navigator = DocumentSettings(isNavigatorDisplayed: true)
        let cases: [(stored: DocumentSettings, inFile: DocumentSettings, replaces: Bool)] = [
            (DocumentSettings(), single, false),
            (single, DocumentSettings(), false),
            (single, single, false),
            (single, navigator, false),
            (single, double, true),
            (DocumentSettings(declinedLegacyNotes: true), DocumentSettings(), false),
        ]
        for (stored, inFile, replaces) in cases {
            let check = SlidePilotFileImportCheck(
                file: Self.file(settings: inFile), pdfFileName: "talk.pdf", pageCount: 2,
                entry: Self.entry(settings: stored), savesDrawings: false
            )
            #expect(check.replaced == (replaces ? .settings : []))
            #expect(stored.isChanged(byOverriding: inFile) == replaces)
        }
    }

    @Test func everyOverriddenFieldCounts() {
        var stored = DocumentSettings(
            layout: PresenterLayout(arrangement: .single), isNavigatorDisplayed: false,
            isPointerDisplayed: false
        )
        stored.notesMode = .text
        stored.groupsBuildSteps = false
        var other = DocumentSettings(isNavigatorDisplayed: true)
        #expect(stored.isChanged(byOverriding: other))
        other = DocumentSettings(isPointerDisplayed: true)
        #expect(stored.isChanged(byOverriding: other))
        other = DocumentSettings()
        other.notesMode = .split
        #expect(stored.isChanged(byOverriding: other))
        other = DocumentSettings()
        other.groupsBuildSteps = true
        #expect(stored.isChanged(byOverriding: other))
    }
}
