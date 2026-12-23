import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotCloudSync

/// The engine of SlidePilotCore against this transport, with the fake backend and a server in
/// memory: the two fit (a save, a fetch, a conflict, a record that disappeared).
@Suite struct EngineFitTests {
    let folder = temporaryFolder()

    /// Bookmarks are paths; every PDF exists.
    struct PathLocator: PDFLocator {
        func bookmark(for url: URL) throws -> Data { Data(url.path.utf8) }
        func resolve(_ bookmark: Data) -> ResolvedBookmark? { ResolvedBookmark(url: URL(filePath: String(decoding: bookmark, as: UTF8.self)), isStale: false) }
        func isSameFile(_ first: URL, _ second: URL) -> Bool { first == second }
        func documentIdentifier(of url: URL) -> Int? { nil }
    }

    @Test func engineSavesFetchesAndMergesThroughTheTransport() async throws {
        let server = FakeServer()
        let backend = FakeBackend(server: server)
        let transport = CloudSyncTransport(backend: backend, folder: folder.appending(path: "Transport"))
        let companions = CompanionStore(directory: folder.appending(path: "Documents"), locator: PathLocator())
        let engine = SyncEngine(
            companions: companions, state: SyncStateStore(directory: folder.appending(path: "Sync")), transport: transport,
            isEnabled: true, carriesDrawings: true, joiningNotes: { first, _ in first },
            fingerprints: { entry in
                SyncPDF(fingerprint: DeckFingerprint(unreadAt: DeckLocation(fileName: entry.pdf.fileName), pageCount: entry.pdf.pageCount), modified: nil)
            }
        )
        // The transport starts inactive; SyncEngine.start() switches it on before it starts it.
        await engine.start()
        await eventually { backend.session != nil }
        let session = try #require(backend.session)
        await eventually { await engine.status.state == .upToDate }

        // A deck setting makes the entry's synced content not empty: it gets a record.
        let opening = try #require(await companions.open(pdfAt: URL(filePath: "/decks/Talk.pdf"), pageCount: 3))
        var entry = opening.entry
        entry.settings.notesMode = .split
        await companions.save(entry)
        await engine.waitUntilIdle()
        await eventually { session.pending.count == 1 }
        await session.send()
        await engine.waitUntilIdle()
        let saved = try #require(await server.allRecords.first)
        #expect(Self.notesMode(saved) == .split)
        await eventually { await engine.status.state == .upToDate }

        // A fetch brings the device's own record back: nothing changes, nothing is sent.
        try await session.fetch()
        await engine.waitUntilIdle()
        #expect(session.pending.isEmpty)

        // Another device saved meanwhile: the save is refused, merged with the server's version
        // and sent again with its change tag.
        await server.put(saved.name, payload: saved.payload)
        entry = try #require(await companions.entries().first)
        entry.settings.notesMode = .text
        await companions.save(entry)
        await engine.waitUntilIdle()
        await eventually { session.pending.count == 1 }
        await session.send()
        await engine.waitUntilIdle()
        await eventually { session.pending.count == 1 }
        await session.send()
        await engine.waitUntilIdle()
        let merged = try #require(await server.record(saved.name))
        #expect(Self.notesMode(merged) == .text)
        #expect(merged.changeTag != saved.changeTag)

        // The record disappears without a mark: the entry keeps its data and goes up again.
        _ = await server.apply(CloudBatch(deletions: [saved.name]))
        try await session.fetch()
        await engine.waitUntilIdle()
        await eventually { session.pending.count == 1 }
        await session.send()
        await engine.waitUntilIdle()
        let again = try #require(await server.record(saved.name))
        #expect(Self.notesMode(again) == .text)
        #expect(await companions.entries().first?.settings.notesMode == .text)
        await eventually { await engine.status.state == .upToDate }
        await engine.stop()
    }

    /// The synced settings are JSON values by name, in the setting's own encoding.
    static func notesMode(_ record: SyncFetchedRecord) -> NotesMode? {
        guard case .record(let decoded) = SyncRecord.decode(record.payload),
              case .string(let rawValue) = decoded.content.settings["notesMode"]
        else { return nil }
        return NotesMode(rawValue: rawValue)
    }
}
