import Foundation
import Testing
@testable import SlidePilotCore

/// When the user hears that notes or drawings are not on disk (NOTES-16).
@MainActor
@Suite struct SaveProblemTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "SaveProblems-\(UUID().uuidString)")
    private let locator = FakeLocator()
    private let failures = SyncWriteFailures()

    private func store(retryDelay: Duration = .seconds(3600)) -> CompanionStore {
        CompanionStore(directory: directory, locator: locator, retryDelay: retryDelay, writeError: { [failures] in failures.error($0) })
    }

    /// The stored entry of a new PDF with the note "one".
    private func storedEntry(in store: CompanionStore) async throws -> CompanionEntry {
        let url = locator.add("Talk.pdf")
        var entry = try #require(await store.open(pdfAt: url, pageCount: 3)).entry
        entry.setNote("one")
        await store.save(entry)
        return entry
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: - What counts as a loss

    enum Change: CaseIterable {
        case note, noteRemoved, drawing, settings, opened, deleted
    }

    @Test(arguments: [
        (Change.note, true), (.noteRemoved, true), (.drawing, true),
        (.settings, false), (.opened, false), (.deleted, false)
    ])
    func onlyNotesAndDrawingsCount(change: Change, isLost: Bool) async throws {
        let store = store()
        var entry = try await storedEntry(in: store)
        failures.isOn = true
        switch change {
        case .note: entry.setNote("two")
        case .noteRemoved: entry.notes = nil
        case .drawing: entry.drawings = CompanionDrawings(pages: [0: PageDrawing(strokes: [DrawingStroke(color: .blue, points: [RelativePoint(x: 0.1, y: 0.2)])])])
        case .settings: entry.settings.isPointerDisplayed = true
        case .opened: entry.lastOpened += 60
        case .deleted: break
        }
        if change == .deleted { await store.delete(entry.id) } else { await store.save(entry) }
        #expect(await store.isEverythingWritten == false)
        #expect(await store.saveProblem == (isLost ? .storageFull : nil))
    }

    @Test func firstNoteOfANewPDFCounts() async throws {
        let store = store()
        failures.isOn = true
        _ = try await storedEntry(in: store)
        #expect(await store.saveProblem == .storageFull)
    }

    /// Compared with the file, not with the write before.
    @Test func laterSettingsDoNotHideAnUnsavedNote() async throws {
        let store = store()
        var entry = try await storedEntry(in: store)
        failures.isOn = true
        entry.setNote("two")
        await store.save(entry)
        entry.settings.isPointerDisplayed = true
        await store.save(entry)
        #expect(await store.saveProblem == .storageFull)

        entry.setNote("one")
        await store.save(entry)
        #expect(await store.saveProblem == nil, "The file has this note")
    }

    // MARK: - The cause

    @Test func causeOfTheError() {
        func problem(_ domain: String, _ code: Int, under: NSError? = nil) -> CompanionSaveProblem {
            CompanionSaveProblem(NSError(domain: domain, code: code, userInfo: under.map { [NSUnderlyingErrorKey: $0] } ?? [:]))
        }
        #expect(CompanionSaveProblem(CocoaError(.fileWriteOutOfSpace)) == .storageFull)
        #expect(CompanionSaveProblem(CocoaError(.fileWriteNoPermission)) == .cannotWrite)
        #expect(problem(NSPOSIXErrorDomain, Int(ENOSPC)) == .storageFull)
        #expect(problem(NSPOSIXErrorDomain, Int(EIO)) == .cannotWrite)
        let full = NSError(domain: NSPOSIXErrorDomain, code: Int(EDQUOT))
        #expect(problem(NSCocoaErrorDomain, CocoaError.fileWriteUnknown.rawValue, under: full) == .storageFull)
    }

    // MARK: - The notice

    @Test func noticeComesWithAFailedRetryAndGoesWithTheWrite() async throws {
        let store = store(retryDelay: .milliseconds(10))
        let notice = SaveProblemNotice()
        let following = Task { await notice.follow(store) }
        defer { following.cancel() }
        var entry = try await storedEntry(in: store)
        failures.code = .fileWriteNoPermission
        failures.isOn = true
        entry.setNote("two")
        await store.save(entry)
        try await waitUntil { notice.shown != nil }
        #expect(notice.shown == .cannotWrite)

        failures.isOn = false
        try await waitUntil { notice.shown == nil }
        #expect(notice.shown == nil)
        #expect(await store.isEverythingWritten)
    }

    /// The first failure alone is silent: a retry may already succeed.
    @Test func firstFailureIsSilent() async throws {
        let store = store()
        var problems = await store.saveProblems().makeAsyncIterator()
        #expect(await problems.next() == .some(nil))
        failures.isOn = true
        _ = try await storedEntry(in: store)
        failures.isOn = false
        #expect(await store.retryFailedWrites())
        // Another reader ends the first stream, which reported nothing in between.
        _ = await store.saveProblems()
        #expect(await problems.next() == nil)
    }

    @Test func noticeShowsOncePerProblem() {
        let notice = SaveProblemNotice()
        notice.update(.storageFull)
        #expect(notice.shown == .storageFull)
        notice.acknowledge()
        notice.update(.storageFull)
        #expect(notice.shown == nil, "Still the same problem")
        notice.update(.cannotWrite)
        #expect(notice.shown == .cannotWrite, "Another remedy")
        notice.acknowledge()
        notice.update(.storageFull)
        #expect(notice.shown == nil, "Known already")
        notice.update(nil)
        notice.update(.storageFull)
        #expect(notice.shown == .storageFull, "A new problem")
    }
}
