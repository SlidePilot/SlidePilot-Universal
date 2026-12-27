import Foundation
import Synchronization
import Testing
@testable import SlidePilotCore

/// Taking an orphan over (NOTES-12) is a link of the document's one chain: a request made while
/// the takeover waits runs after it, from the state it left. The chain is held with a rename open
/// at a fixed point (`StoreOpenGate`), so no test depends on scheduling.
@Suite(.timeLimit(.minutes(1)))
struct DocumentCompanionTakeoverTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()

    /// A document on a copy of a PDF whose stored entry (note "orphan") lost its PDF, with the
    /// orphan offered, and a takeover requested while a rename open holds the chain.
    @MainActor
    private func takeoverWaitingInTheChain() async throws -> Scenario {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        let original = device.locator.add("talk.pdf")
        let first = DocumentCompanion(store: device.companions, saveDelay: .zero)
        await first.open(pdfAt: original, pageCount: 3)
        first.setNote("orphan")
        await first.flush()
        await first.close()
        device.locator.files["talk.pdf"] = nil
        let copy = device.locator.add("talk.pdf", id: "copy")

        let document = DocumentCompanion(store: device.companions, saveDelay: .zero)
        await document.open(pdfAt: copy, pageCount: 3)
        let orphan = try #require(document.orphan)
        let ownID = try #require(document.entry?.id)
        let gate = StoreOpenGate()
        await gate.hold(at: .started, in: device.companions)
        let blocking = document.requestOpen(pdfAt: copy, pageCount: 3)
        await gate.waitForArrivals(1)
        let taking = try #require(document.requestTakeOver(orphan.id))
        #expect(document.isTakingOver)
        return Scenario(device: device, document: document, orphanID: orphan.id, ownID: ownID, gate: gate, blocking: blocking, taking: taking)
    }

    @MainActor
    private struct Scenario {
        let device: SyncDevice
        let document: DocumentCompanion
        let orphanID: UUID
        let ownID: UUID
        let gate: StoreOpenGate
        let blocking: Task<DocumentSettings?, Never>
        let taking: Task<DocumentSettings?, Never>

        func release() async -> DocumentSettings? {
            gate.releaseFirst()
            _ = await blocking.value
            return await taking.value
        }
    }

    /// The overview deletes the entry the user chose, requested while the takeover waits: the
    /// takeover replaced it, so the entry that took the PDF over is kept (review B).
    @MainActor
    @Test func aDeletionOfTheReplacedEntryKeepsTheTakenOverEntry() async throws {
        let scenario = try await takeoverWaitingInTheChain()
        let deleting = scenario.document.requestDeleteStoredData(ofEntry: scenario.ownID)
        #expect(await scenario.release() != nil)
        #expect(await deleting.value == false)
        let document = scenario.document
        #expect(document.entry?.id == scenario.orphanID)
        #expect(document.entry?.note() == "orphan")
        #expect(await scenario.device.companions.entries().map(\.id) == [scenario.orphanID])
        #expect(await document.invariantViolations().isEmpty)
    }

    /// Deleting the stored data of the document, requested while the takeover waits, deletes
    /// the entry that took the PDF over, and the document holds the PDF's new entry.
    @MainActor
    @Test func aDeletionOfTheDocumentsDataDuringATakeoverDeletesTheTakenOverEntry() async throws {
        let scenario = try await takeoverWaitingInTheChain()
        let deleting = scenario.document.requestDeleteStoredData()
        _ = await scenario.release()
        #expect(await deleting.value)
        let document = scenario.document
        #expect(!document.isTakingOver)
        #expect(document.entry?.id != scenario.orphanID)
        #expect(document.entry?.id != scenario.ownID)
        let ids = await scenario.device.companions.entries().map(\.id)
        #expect(!ids.contains(scenario.orphanID))
        #expect(await document.invariantViolations().isEmpty)
    }

    /// A deletion that does not apply any more schedules the superseded save again: the edit is
    /// stored.
    @MainActor
    @Test func aDeletionThatDoesNotApplyStillStoresTheEdit() async throws {
        let (device, document, _, ownID, _) = try await documentOfferingAnOrphan(saveDelay: .zero)
        document.setNote("edit")
        #expect(await document.requestDeleteStoredData(ofEntry: UUID()).value == false)
        await document.waitUntilSaved()
        #expect(await device.companions.entries().first { $0.id == ownID }?.note() == "edit")
        #expect(!document.isEdited)
    }

    /// "Delete all not found" while a document takes the orphan over: the store holds the orphan
    /// for that document before the document shows it, so the overview finds no document showing
    /// it. The store refuses the plain deletion, and the data is kept (review B).
    @MainActor
    @Test func theOverviewKeepsAnEntryADocumentHoldsWithoutShowingIt() async throws {
        let (device, document, orphanID, _, _) = try await documentOfferingAnOrphan(saveDelay: .zero)
        let overview = StoredDataOverview(store: device.companions, openCompanions: { [] })
        // As the store leaves it inside a takeover: the orphan held for the document.
        #expect(await device.companions.takeOver(orphanID, for: try #require(document.entry), owner: document) != nil)
        await overview.delete([orphanID])
        #expect(await device.companions.entries().map(\.id) == [orphanID])
    }

    /// Closed while the takeover waits: the takeover runs first and the close releases the entry
    /// that took the PDF over; nothing stays held.
    @MainActor
    @Test func aCloseRequestedDuringATakeoverReleasesTheTakenOverEntry() async throws {
        let scenario = try await takeoverWaitingInTheChain()
        let closing = scenario.document.requestClose()
        let settings = await scenario.release()
        await closing.value
        #expect(settings != nil)
        let document = scenario.document
        #expect(document.isReleased)
        #expect(document.entry?.id == scenario.orphanID)
        #expect(await scenario.device.companions.syncTarget(scenario.orphanID)?.owner == nil)
        #expect(await scenario.device.companions.entries().map(\.id) == [scenario.orphanID])
        #expect(await document.invariantViolations().isEmpty)
    }

    /// An edit saved while the takeover waits is saved after it, into the entry that took the PDF
    /// over: the replaced entry is never written again as a second entry (review 2c).
    @MainActor
    @Test func anEditDuringATakeoverDoesNotStoreTheReplacedEntryAgain() async throws {
        let scenario = try await takeoverWaitingInTheChain()
        scenario.document.setNote("edit")
        _ = await scenario.release()
        await scenario.document.flush()
        let document = scenario.document
        #expect(document.entry?.id == scenario.orphanID)
        #expect(await scenario.device.companions.entries().map(\.id) == [scenario.orphanID])
        #expect(await scenario.device.companions.syncTarget(scenario.orphanID)?.owner === document)
        #expect(await document.invariantViolations().isEmpty)
    }

    /// A second takeover requested while one waits is not requested at all.
    @MainActor
    @Test func aSecondTakeoverWhileOneWaitsIsRefused() async throws {
        let scenario = try await takeoverWaitingInTheChain()
        #expect(scenario.document.requestTakeOver(scenario.orphanID) == nil)
        #expect(await scenario.release() != nil)
        #expect(scenario.document.entry?.id == scenario.orphanID)
    }

    /// A document on a copy of a PDF whose stored entry (note "orphan") lost its PDF, with the
    /// orphan offered, and the given save delay.
    @MainActor
    private func documentOfferingAnOrphan(saveDelay: Duration) async throws -> (device: SyncDevice, document: DocumentCompanion, orphanID: UUID, ownID: UUID, copy: URL) {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        let original = device.locator.add("talk.pdf")
        let first = DocumentCompanion(store: device.companions, saveDelay: .zero)
        await first.open(pdfAt: original, pageCount: 3)
        first.setNote("orphan")
        await first.flush()
        await first.close()
        device.locator.files["talk.pdf"] = nil
        let copy = device.locator.add("talk.pdf", id: "copy")
        let document = DocumentCompanion(store: device.companions, saveDelay: saveDelay)
        await document.open(pdfAt: copy, pageCount: 3)
        let orphan = try #require(document.orphan)
        return (device, document, orphan.id, try #require(document.entry?.id), copy)
    }

    /// A takeover supersedes a delayed save: the replaced entry is not written just before the
    /// store deletes it (a write then only feeds sync a change of an entry that is gone), and the
    /// takeover does not wait for the delay (one hour here; the suite's time limit fails a wait).
    @MainActor
    @Test func aTakeoverSupersedesADelayedSave() async throws {
        let (device, document, orphanID, ownID, _) = try await documentOfferingAnOrphan(saveDelay: .seconds(3600))
        let changes = ChangeRecorder()
        await device.companions.setObserver({ changes.record($0) }, owner: ObjectIdentifier(changes))
        document.setNote("edit")
        let taking = try #require(document.requestTakeOver(orphanID))
        #expect(await taking.value != nil)
        #expect(document.entry?.id == orphanID)
        #expect(document.entry?.note() == "orphan")
        #expect(!document.isEdited)
        // Never written, so the store only let it go instead of deleting it.
        #expect(!changes.recorded.contains(.written(ownID)))
        #expect(changes.recorded.contains(.released(ownID)))
        #expect(await device.companions.entries().map(\.id) == [orphanID])
    }

    /// A takeover the store refuses schedules the superseded save again: the edit is stored.
    @MainActor
    @Test func aRefusedTakeoverStillStoresTheEdit() async throws {
        let (device, document, _, ownID, _) = try await documentOfferingAnOrphan(saveDelay: .zero)
        document.setNote("edit")
        // No such orphan: the store refuses.
        let taking = try #require(document.requestTakeOver(UUID()))
        #expect(await taking.value == nil)
        await document.waitUntilSaved()
        #expect(document.entry?.id == ownID)
        #expect(await device.companions.entries().first { $0.id == ownID }?.note() == "edit")
        #expect(!document.isEdited)
    }

    /// The user takes the orphan over while a takeover of it waits already: that one decides, and
    /// nothing tells sync the NOTES-12 decision is settled for an entry about to be replaced.
    @MainActor
    @Test func aTakeoverNotRequestedSettlesNothing() async throws {
        let scenario = try await takeoverWaitingInTheChain()
        let changes = ChangeRecorder()
        await scenario.device.companions.setObserver({ changes.record($0) }, owner: ObjectIdentifier(changes))
        #expect(await scenario.document.takeOverOrphan() == nil)
        #expect(await scenario.release() != nil)
        #expect(scenario.document.entry?.id == scenario.orphanID)
        #expect(!changes.recorded.contains(.orphanSettled(scenario.ownID)))
    }

    /// The takeover sync decided waits in the chain while the user edits: when it runs, the
    /// document's own entry holds data, so nothing is taken over and the edit is stored (review C).
    @MainActor
    @Test func aSyncTakeoverAfterAnEditKeepsBothEntries() async throws {
        let (device, document, orphanID, ownID, copy) = try await documentOfferingAnOrphan(saveDelay: .zero)
        let gate = StoreOpenGate()
        await gate.hold(at: .started, in: device.companions)
        let blocking = document.requestOpen(pdfAt: copy, pageCount: 3)
        await gate.waitForArrivals(1)
        let taking = try #require(document.requestSyncTakeOver(orphanID))
        document.setNote("edit")
        gate.releaseFirst()
        _ = await blocking.value
        #expect(await taking.value == nil)
        await document.waitUntilSaved()
        #expect(document.entry?.id == ownID)
        let entries = await device.companions.entries()
        #expect(Set(entries.map(\.id)) == [ownID, orphanID])
        #expect(entries.first { $0.id == ownID }?.note() == "edit")
        #expect(entries.first { $0.id == orphanID }?.note() == "orphan")
    }

    /// Taken over right after a deletion: the store never held the document's new entry, and it
    /// still holds the orphan for the document that asks (issue 453).
    @MainActor
    @Test func aTakeoverRightAfterADeletionHoldsTheOrphanForTheDocument() async throws {
        let (device, document, orphanID, _, _) = try await documentOfferingAnOrphan(saveDelay: .zero)
        await document.deleteStoredData()
        let entry = try #require(document.entry)
        #expect(await device.companions.takeOver(orphanID, for: entry, owner: document) != nil)
        #expect(await device.companions.syncTarget(orphanID)?.owner === document)
    }

    /// Edits that left the entry as it was written, then a takeover and a deletion that do nothing:
    /// nothing is left to save, so the document is not edited (issue 453).
    @MainActor
    @Test(arguments: [false, true])
    func aRequestThatDoesNothingEndsAnEditThatChangedNothing(deletes: Bool) async throws {
        let (_, document, _, _, _) = try await documentOfferingAnOrphan(saveDelay: .seconds(3600))
        document.markEdited()
        if deletes {
            #expect(await document.requestDeleteStoredData(ofEntry: UUID()).value == false)
        } else {
            let taking = try #require(document.requestTakeOver(UUID()))
            #expect(await taking.value == nil)
        }
        #expect(!document.isEdited)
    }

    /// An edit made while the store takes the orphan over is merged over the orphan's data: an edit
    /// of a page the orphan has notes on keeps both texts, another page its edit (issue 453).
    @MainActor
    @Test func anEditDuringTheStoreStepOfATakeoverIsKept() async throws {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        let original = device.locator.add("talk.pdf")
        let first = DocumentCompanion(store: device.companions, saveDelay: .zero)
        await first.open(pdfAt: original, pageCount: 3)
        first.setNote("orphan")
        await first.close()
        device.locator.files["talk.pdf"] = nil
        let copy = device.locator.add("talk.pdf", id: "copy")
        let document = DocumentCompanion(
            store: device.companions, saveDelay: .zero, joiningNotes: { first, second in first + Data(" ".utf8) + second }
        )
        await document.open(pdfAt: copy, pageCount: 3)
        let orphanID = try #require(document.orphan?.id)

        let gate = StoreOpenGate()
        await gate.hold(at: .tookOver, in: device.companions)
        let taking = try #require(document.requestTakeOver(orphanID))
        await gate.waitForArrivals(1)
        var edited = try #require(document.entry)
        edited.setNote("edit", page: 0)
        edited.setNote("two", page: 1)
        document.setNotes(try #require(edited.notes))
        gate.releaseFirst()
        #expect(await taking.value != nil)
        await document.waitUntilSaved()
        let stored = try #require(await device.companions.entry(withID: orphanID))
        for entry in [try #require(document.entry), stored] {
            #expect(entry.id == orphanID)
            #expect(entry.note(page: 0) == "edit orphan")
            #expect(entry.note(page: 1) == "two")
        }
        #expect(!document.isEdited)
    }

    /// A settings edit made while the store takes over an orphan whose notes sync cannot merge
    /// (another format): only the edited setting replaces the orphan's, its notes stay.
    @MainActor
    @Test func anUnmergeableEditDuringATakeoverKeepsTheOrphansNotes() async throws {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        let original = device.locator.add("talk.pdf")
        let first = DocumentCompanion(store: device.companions, saveDelay: .zero)
        await first.open(pdfAt: original, pageCount: 3)
        let notes = CompanionNotes(format: CompanionNotes.Format(rawValue: "future"), pages: [Data("orphan".utf8)])
        first.setNotes(notes)
        await first.close()
        device.locator.files["talk.pdf"] = nil
        let copy = device.locator.add("talk.pdf", id: "copy")
        let document = DocumentCompanion(store: device.companions, saveDelay: .zero)
        await document.open(pdfAt: copy, pageCount: 3)
        let orphanID = try #require(document.orphan?.id)

        let gate = StoreOpenGate()
        await gate.hold(at: .tookOver, in: device.companions)
        let taking = try #require(document.requestTakeOver(orphanID))
        await gate.waitForArrivals(1)
        document.updateSettings { $0.notesMode = .split }
        gate.releaseFirst()
        _ = await taking.value
        await document.waitUntilSaved()
        let stored = try #require(await device.companions.entry(withID: orphanID))
        for entry in [try #require(document.entry), stored] {
            #expect(entry.notes == notes)
            #expect(entry.settings.notesMode == .split)
        }
    }

    /// An entry never takes itself over: the store would delete it (review 3).
    @Test func anEntryDoesNotTakeItselfOver() async throws {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        let entry = await device.createEntry { $0.setNote("one") }
        #expect(await device.companions.takeOver(entry.id, for: entry) == nil)
        #expect(await device.companions.entries().map(\.id) == [entry.id])
    }
}

/// Records what the store reports, in place of the engine.
private final class ChangeRecorder: Sendable {
    private let changes = Mutex<[CompanionChange]>([])

    var recorded: [CompanionChange] { changes.withLock { $0 } }

    func record(_ change: CompanionChange) {
        changes.withLock { $0.append(change) }
    }
}
