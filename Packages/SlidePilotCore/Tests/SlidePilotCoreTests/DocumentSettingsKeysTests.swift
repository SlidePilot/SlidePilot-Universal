import Foundation
import Testing
@testable import SlidePilotCore

/// The guard that lets `DocumentSettings` alone decide what syncs and what goes into `.slidepilot`
/// files (SYNC-02, NOTES-11): a new field cannot be forgotten in the sample, and with every field
/// set, every one is stored, decided and carried through.
@Suite("Document settings keys (SET-02, SYNC-02)") struct DocumentSettingsKeysTests {
    /// Every field set. Dates in whole seconds, as the companion file stores them.
    static func everyField() -> DocumentSettings {
        var settings = DocumentSettings(
            layout: PresenterLayout(arrangement: .single), isNavigatorDisplayed: false, declinedLegacyNotes: true,
            isPointerDisplayed: true, pointerAppearance: .targetRed
        )
        settings.notesMode = .split
        settings.notesPosition = .bottom
        settings.groupsBuildSteps = false
        settings.timerMode = .timer
        settings.timerDuration = 1_500
        settings.timerEndTime = Date(timeIntervalSince1970: 1_800_000_000)
        return settings
    }

    private static func entry(_ settings: DocumentSettings = DocumentSettings()) -> CompanionEntry {
        CompanionEntry(
            pdf: PDFReference(bookmark: Data([1]), fileName: "Talk.pdf", pageCount: 3),
            lastOpened: Date(timeIntervalSince1970: 1_000), settings: settings
        )
    }

    private var propertyNames: Set<String> {
        Set(Mirror(reflecting: Self.everyField()).children.compactMap(\.label))
    }

    private func encodedKeys(_ settings: DocumentSettings) throws -> Set<String> {
        Set(try #require(settings.canonicalValues()).keys)
    }

    @Test func theSampleSetsEveryField() {
        let children = Mirror(reflecting: Self.everyField()).children
        #expect(!children.isEmpty)
        for child in children {
            let value = Mirror(reflecting: child.value)
            #expect(value.displayStyle == .optional && value.children.count == 1, "\(child.label ?? "?") is nil in the sample")
        }
    }

    @Test func everyFieldIsStoredUnderAKey() throws {
        #expect(try encodedKeys(Self.everyField()) == propertyNames)
        #expect(Set(DocumentSettings.Key.allCases.map(\.rawValue)) == propertyNames)
        // And the companion file holds them all.
        let data = try CompanionFileFormat.encode(Self.entry(Self.everyField()))
        #expect(try CompanionFileFormat.decode(data).entry.settings == Self.everyField())
    }

    @Test func everyKeySyncsOrIsNamedAsNeverSyncing() {
        for key in DocumentSettings.Key.allCases {
            #expect(DocumentSettings.syncedKeys.contains(key.rawValue) != DocumentSettings.neverSynced.contains(key), "\(key)")
        }
    }

    @Test func theListsNameExistingKeys() {
        #expect(DocumentSettings.neverSynced.allSatisfy { propertyNames.contains($0.rawValue) })
        #expect(DocumentSettings.notInFiles.allSatisfy { propertyNames.contains($0.rawValue) })
        #expect(DocumentSettings.syncedKeys.isSubset(of: propertyNames))
        #expect(DocumentSettings.fileKeys.isSubset(of: propertyNames))
    }

    @Test func everySyncedSettingGoesThroughARecord() throws {
        let deck = try #require(SyncedDeck(Self.entry(Self.everyField()), includingDrawings: true))
        let record = SyncSample.record(deck, SyncChangeDates().stamped(from: SyncedDeck(lastOpened: deck.lastOpened), to: deck, at: Date()))
        guard case .record(let decoded) = SyncRecord.decode(try record.encoded(lineage: .replacing(nil))) else {
            Issue.record("not decoded")
            return
        }
        #expect(decoded == record && decoded.passThrough.isEmpty)
        let applied = decoded.content.applied(to: Self.entry()).settings
        #expect(try encodedKeys(applied) == DocumentSettings.syncedKeys)
        #expect(Set(decoded.dates.settings.keys) == DocumentSettings.syncedKeys)
        // Equal to the sample without the settings that never sync.
        for key in DocumentSettings.neverSynced {
            #expect(applied.canonicalValues()?[key.rawValue] == nil)
        }
        #expect(applied.canonicalValues() == Self.everyField().syncedValues())
        #expect(DocumentSettings(canonicalValues: try #require(Self.everyField().syncedValues())) == applied)
    }

    @Test func everyFileSettingGoesThroughAFile() throws {
        let file = SlidePilotFile(entry: Self.entry(Self.everyField()), exportedAt: Date(timeIntervalSince1970: 5))
        let decoded = try SlidePilotFileFormat.decode(SlidePilotFileFormat.encode(file))
        #expect(try encodedKeys(decoded.settings) == DocumentSettings.fileKeys)
        var entry = Self.entry()
        entry.importFile(decoded, includingDrawings: true)
        #expect(try encodedKeys(entry.settings) == DocumentSettings.fileKeys)
        // The settings a file leaves out stay as the entry has them.
        var stored = DocumentSettings()
        stored.declinedLegacyNotes = false
        stored.timerEndTime = Date(timeIntervalSince1970: 7.5)
        let overridden = stored.overridden(by: Self.everyField())
        #expect(overridden.declinedLegacyNotes == false && overridden.timerEndTime == Date(timeIntervalSince1970: 7.5))
        for key in DocumentSettings.fileKeys {
            #expect(overridden.canonicalValues()?[key] == Self.everyField().canonicalValues()?[key], "\(key)")
        }
    }
}
