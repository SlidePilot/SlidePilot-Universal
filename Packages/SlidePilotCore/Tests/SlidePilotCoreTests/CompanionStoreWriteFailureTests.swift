import Foundation
import Testing
@testable import SlidePilotCore

/// A companion file that cannot be written or removed, as on a full disk (NOTES-10, DOC-09).
@MainActor
@Suite struct CompanionStoreWriteFailureTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "WriteFailures-\(UUID().uuidString)")
    private let locator = FakeLocator()
    private let failures = SyncWriteFailures()

    private func store(retryDelay: Duration = .seconds(3600)) -> CompanionStore {
        CompanionStore(directory: directory, locator: locator, retryDelay: retryDelay, writeFails: { [failures] in failures.fails($0) })
    }

    /// The note of the PDF as the next launch reads it.
    private func noteOnDisk() async -> String? {
        await CompanionStore(directory: directory, locator: locator).entries().first?.note()
    }

    private func notes(_ text: String) -> CompanionNotes {
        CompanionNotes(format: .rtf, pages: [Data(text.utf8)], separatePages: [])
    }

    @Test func editStaysUnsavedUntilItIsOnDisk() async {
        let store = store()
        let url = locator.add("Talk.pdf")
        let document = DocumentCompanion(store: store, saveDelay: .zero)
        await document.open(pdfAt: url, pageCount: 3)
        failures.isOn = true
        document.setNotes(notes("one"))
        await document.flush()
        #expect(document.isEdited)
        #expect(await noteOnDisk() == nil)

        failures.isOn = false
        await document.flush()
        #expect(!document.isEdited)
        #expect(await noteOnDisk() == "one")
        await document.close()
    }

    /// Without another edit, and also after the window closed.
    @Test(arguments: [false, true])
    func editIsWrittenAgainOnItsOwn(closes: Bool) async throws {
        let store = store(retryDelay: .milliseconds(10))
        let url = locator.add("Talk.pdf")
        let document = DocumentCompanion(store: store, saveDelay: .zero)
        await document.open(pdfAt: url, pageCount: 3)
        failures.isOn = true
        document.setNotes(notes("one"))
        await document.flush()
        if closes { await document.close() }
        #expect(document.isEdited)

        failures.isOn = false
        for _ in 0..<500 where document.isEdited { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!document.isEdited)
        #expect(await noteOnDisk() == "one")
        #expect(await store.isEverythingWritten)
        if !closes { await document.close() }
    }

    @Test func storeWritesAgainWithoutADocument() async throws {
        let store = store(retryDelay: .milliseconds(10))
        let url = locator.add("Talk.pdf")
        var entry = try #require(await store.open(pdfAt: url, pageCount: 3)).entry
        entry.setNote("one")
        failures.isOn = true
        await store.save(entry)
        #expect(await store.isWritten(entry.id) == false)
        #expect(await store.entry(withID: entry.id)?.note() == "one", "Kept while the app runs")

        failures.isOn = false
        for _ in 0..<500 {
            if await store.isEverythingWritten { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await noteOnDisk() == "one")
    }

    /// Deleted data does not come back with the next launch (SET-07).
    @Test func failedRemovalIsTriedAgain() async throws {
        let store = store()
        let url = locator.add("Talk.pdf")
        var entry = try #require(await store.open(pdfAt: url, pageCount: 3)).entry
        entry.setNote("one")
        await store.save(entry)
        failures.isOn = true
        await store.delete(entry.id)
        #expect(await store.entries().isEmpty)
        #expect(await noteOnDisk() == "one")

        failures.isOn = false
        #expect(await store.retryFailedWrites())
        #expect(await noteOnDisk() == nil)
    }
}
