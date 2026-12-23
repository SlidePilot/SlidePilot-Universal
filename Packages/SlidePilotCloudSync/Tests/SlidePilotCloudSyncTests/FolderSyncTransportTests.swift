#if DEBUG
import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotCloudSync

/// The debug transport (a folder as the server) with the real engine: two devices on one folder.
@Suite struct FolderSyncTransportTests {
    let folder = temporaryFolder()

    /// One device: its own companion store, sync state and transport, the server shared.
    struct Device {
        let companions: CompanionStore
        let engine: SyncEngine
        let transport: FolderSyncTransport

        init(_ name: String, in folder: URL, server: URL) {
            transport = FolderSyncTransport(folder: server, pollInterval: .milliseconds(10))
            companions = CompanionStore(directory: folder.appending(path: "\(name)/Documents"), locator: EngineFitTests.PathLocator())
            engine = SyncEngine(
                companions: companions, state: SyncStateStore(directory: folder.appending(path: "\(name)/Sync")), transport: transport,
                isEnabled: true, carriesDrawings: true,
                joiningNotes: { first, second in first + Data("\n\n".utf8) + second },
                // The same file on both devices: identical content, so its data attaches silently.
                fingerprints: { entry in
                    SyncPDF(
                        fingerprint: DeckFingerprint(
                            location: DeckLocation(fileName: entry.pdf.fileName), title: "Flows", fileHash: "same-file",
                            pageTexts: ["flow alpha", "flow beta", "flow gamma"]
                        ),
                        modified: nil as Date?
                    )
                }
            )
        }

        /// Stores the notes of the deck's entry, creating it if needed.
        func storeNotes(_ pages: [String]) async throws {
            let opening = try #require(await companions.open(pdfAt: URL(filePath: "/decks/Talk.pdf"), pageCount: 3))
            var entry = opening.entry
            entry.notes = CompanionNotes(format: .rtf, pages: pages.map { Data($0.utf8) })
            await companions.save(entry)
        }

        var notes: [String]? {
            get async {
                await companions.entries().first?.notes?.pages.map { String(decoding: $0, as: UTF8.self) }
            }
        }
    }

    /// The engine decides entries without a record only after a fetch since sync could run
    /// again: the first fetch after start and after switching on ends even if nothing changed.
    @Test func everyActivationEndsAFetchAlsoWithNothingNew() async throws {
        let transport = FolderSyncTransport(folder: folder.appending(path: "Server"), pollInterval: .milliseconds(10))
        let delegate = RecordingDelegate()
        await transport.setActive(true)
        await transport.start(delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        #expect(await delegate.statuses == [.available(accountID: FolderSyncTransport.accountID)])

        await transport.setActive(false)
        await eventually { await delegate.statuses.last == .paused(.switchedOff, accountID: FolderSyncTransport.accountID) }
        await transport.setActive(true)
        await eventually { await delegate.fetchFinishedCount == 2 }
        await transport.stop(delegate: delegate)
    }

    @Test func twoDevicesOnOneFolderEndWithTheSameContent() async throws {
        let server = folder.appending(path: "Server")
        let first = Device("First", in: folder, server: server)
        let second = Device("Second", in: folder, server: server)
        try await first.storeNotes(["first page", "", ""])
        try await second.storeNotes(["", "second page", ""])
        await first.engine.start()
        await second.engine.start()

        await eventually {
            let (notes, other) = (await first.notes, await second.notes)
            return notes == ["first page", "second page", ""] && other == notes
        }
        // One record for the deck: both devices met in the name derived from the file.
        #expect(try FileManager.default.contentsOfDirectory(atPath: server.path(percentEncoded: false)).filter { !$0.hasPrefix(".") }.count == 1)

        // An edit on one device reaches the other.
        try await second.storeNotes(["first page", "second page", "third page"])
        await eventually { await first.notes == ["first page", "second page", "third page"] }

        await first.engine.stop()
        await second.engine.stop()
    }

    @Test func aConcurrentSaveIsRefusedAndMerged() async throws {
        let server = folder.appending(path: "Server")
        let first = Device("First", in: folder, server: server)
        let second = Device("Second", in: folder, server: server)
        try await first.storeNotes(["shared", "", ""])
        await first.engine.start()
        await second.engine.start()
        try await second.storeNotes(["", "", ""])
        await eventually { await second.notes == ["shared", "", ""] }

        // Both change the same page while the second device is off; the second save is refused,
        // merged with the server's version (both texts kept) and sent again.
        await first.engine.waitUntilIdle()
        await second.engine.setEnabled(false)
        let before = Self.newestVersion(in: server)
        try await first.storeNotes(["from first", "", ""])
        try await second.storeNotes(["from second", "", ""])
        await eventually { Self.newestVersion(in: server) > before }
        await second.engine.setEnabled(true)

        await eventually {
            guard let notes = await first.notes, let other = await second.notes else { return false }
            return notes == other && notes[0].contains("from first") && notes[0].contains("from second")
        }
        await first.engine.stop()
        await second.engine.stop()
    }

    @Test func aStaleSaveReturnsTheServersVersion() async throws {
        let transport = FolderSyncTransport(folder: folder, pollInterval: .milliseconds(10))
        let delegate = OneSaveDelegate()
        await delegate.setOutgoing(SyncOutgoingRecord(name: "deck", payload: Data("one".utf8), changeTag: nil))
        await transport.setActive(true)
        await transport.start(delegate: delegate)
        await transport.schedule([.save("deck")], accountID: FolderSyncTransport.accountID)
        await eventually { await delegate.events.contains(.saved([SyncFetchedRecord(name: "deck", payload: Data("one".utf8), changeTag: "1")], accountID: FolderSyncTransport.accountID)) }

        // Another instance saved version 2 meanwhile.
        try Data("two".utf8).write(to: folder.appending(path: "deck/2.record"))
        await delegate.setOutgoing(SyncOutgoingRecord(name: "deck", payload: Data("stale".utf8), changeTag: "1"))
        await transport.schedule([.save("deck")], accountID: FolderSyncTransport.accountID)
        let server = SyncFetchedRecord(name: "deck", payload: Data("two".utf8), changeTag: "2")
        await eventually { await delegate.events.contains(.saveConflicts([server], accountID: FolderSyncTransport.accountID)) }
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "deck/3.record").path(percentEncoded: false)))

        // A deletion, then a save of the old version: the record is missing.
        await transport.schedule([.delete("deck")], accountID: FolderSyncTransport.accountID)
        await eventually { await delegate.events.contains(.deleted(["deck"], accountID: FolderSyncTransport.accountID)) }
        await delegate.setOutgoing(SyncOutgoingRecord(name: "deck", payload: Data("late".utf8), changeTag: "2"))
        await transport.schedule([.save("deck")], accountID: FolderSyncTransport.accountID)
        await eventually { await delegate.events.contains(.savedRecordsMissing(["deck"], accountID: FolderSyncTransport.accountID)) }
        await transport.stop(delegate: delegate)
    }

    private static func newestVersion(in server: URL) -> Int {
        let manager = FileManager.default
        let records = (try? manager.contentsOfDirectory(atPath: server.path(percentEncoded: false))) ?? []
        return records.filter { !$0.hasPrefix(".") }.flatMap { name in
            ((try? manager.contentsOfDirectory(atPath: server.appending(path: name).path(percentEncoded: false))) ?? [])
                .compactMap { Int($0.split(separator: ".").first ?? "") }
        }.max() ?? 0
    }
}

/// Records what the transport reports and hands out one prepared save.
actor OneSaveDelegate: SyncTransportDelegate {
    private(set) var events: [SyncTransportEvent] = []
    private var outgoing: SyncOutgoingRecord?

    func setOutgoing(_ record: SyncOutgoingRecord) {
        outgoing = record
    }

    func transport(didReport event: SyncTransportEvent) async throws {
        events.append(event)
    }

    func transport(payloadForRecord name: String, accountID: String) async throws -> SyncOutgoingRecord? {
        outgoing
    }

    func transport(shouldDeleteRecord name: String, accountID: String) async throws -> Bool {
        true
    }
}
#endif
