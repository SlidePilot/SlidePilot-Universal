import Foundation
import Testing
@testable import SlidePilotCore

/// Matching in the sync engine (SYNC-01, SYNC-04, NOTES-12; ADR 0025, "How a match is carried
/// out"), with the fake transport and the PDFs of `MatchingPDF`.
@Suite
struct SyncEngineMatchingTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()

    /// A device whose PDFs have these fingerprints; "Optics.pdf" is the original unless given.
    private func device(_ pdfs: [String: DeckFingerprint] = [:]) async -> SyncDevice {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        device.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        for (name, fingerprint) in pdfs { device.pdfs[name] = fingerprint }
        return device
    }

    /// Opens a PDF in a document, as the app does with sync on: the NOTES-12 offer waits for the
    /// engine's outcome.
    @MainActor
    private func open(_ name: String = SyncDevice.pdfName, at url: URL? = nil, on device: SyncDevice) async throws -> (DocumentCompanion, SyncOpenOutcome) {
        let url = url ?? device.locator.files[name]?.url ?? device.locator.add(name)
        let document = DocumentCompanion(store: device.companions, saveDelay: .zero)
        document.holdsOrphanOfferForSync = true
        await document.open(pdfAt: url, pageCount: 3)
        let id = try #require(document.entry?.id)
        let outcome = await device.engine.pdfDidOpen(entry: id, pdf: MatchingPDF.pdf(device.pdfs[name]))
        _ = await document.applySyncOutcome(outcome)
        if case .takeOver(let taker) = outcome {
            await device.engine.pdfDidOpen(entry: taker, pdf: MatchingPDF.pdf(device.pdfs[name]))
        }
        await device.settle()
        return (document, outcome)
    }

    private func notes(_ device: SyncDevice, _ name: String = SyncDevice.pdfName) async -> Set<String> {
        Set((await device.entry(named: name)?.note() ?? "").split(separator: "|").map(String.init))
    }

    private func recordNotes() async -> [Set<String>] {
        await cloud.decodedRecords().map { Set(String(decoding: $0.content.notes[0]?.text ?? Data(), as: UTF8.self).split(separator: "|").map(String.init)) }
    }

    /// A fingerprint of names only, as when the PDF could not be read at a later open, does not
    /// replace the full one of an entry without a link: its decision still has the full one.
    @Test func aFingerprintOfNamesOnlyDoesNotReplaceAFullOne() async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let second = await device()
        await second.transport.setFailsFetches(true)
        let entry = await second.createEntry()
        _ = await second.engine.pdfDidOpen(entry: entry.id, pdf: MatchingPDF.pdf(MatchingPDF.original))
        _ = await second.engine.pdfDidOpen(entry: entry.id, pdf: MatchingPDF.pdf(MatchingPDF.namesOnly))
        await second.transport.setFailsFetches(false)
        await second.sync()
        #expect(await second.engine.links().values.contains(entry.id))
        #expect(await notes(second) == ["one"])
    }

    // MARK: - One device

    @Test func twoIdenticalPDFsOnOneDeviceKeepTheirOwnRecords() async {
        let device = await device(["Optics copy.pdf": MatchingPDF.copy])
        await device.createEntry { $0.setNote("one") }
        await device.createEntry(named: "Optics copy.pdf") { $0.setNote("two") }
        await device.sync()
        await device.sync()
        #expect(await cloud.records().count == 2)
        #expect(await notes(device) == ["one"])
        #expect(await notes(device, "Optics copy.pdf") == ["two"])
        let entries = await device.engine.links().values.compactMap { $0 }
        #expect(entries.count == 2 && Set(entries).count == 2)
    }

    @Test func twoSimilarPDFsOnOneDeviceKeepTheirOwnRecords() async {
        let device = await device(["Optics handout.pdf": MatchingPDF.handout])
        await device.createEntry { $0.setNote("one") }
        await device.sync()
        await device.createEntry(named: "Optics handout.pdf") { $0.setNote("two") }
        await device.sync()
        #expect(await cloud.records().count == 2)
        #expect(await recordNotes().sorted { $0.description < $1.description } == [["one"], ["two"]])
        #expect(await device.engine.questions.isEmpty)
    }

    // MARK: - Lost bookmarks (NOTES-12)

    enum Unreachable: CaseIterable {
        case noNetwork, beforeTheFirstStatus, duringAFetch
    }

    /// A moved and renamed PDF takes its lost entry over without iCloud, so a note written then
    /// goes to that entry and its record: the deck never gets a second record.
    @MainActor
    @Test(arguments: Unreachable.allCases)
    func aLostEntryIsTakenOverWithoutICloud(_ state: Unreachable) async throws {
        let moved = "Moved.pdf"
        let device = await device([moved: MatchingPDF.read(moved, inCloud: false, hash: "h-original", texts: MatchingPDF.texts)])
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        device.locator.files[SyncDevice.pdfName] = nil
        switch state {
        case .noNetwork:
            await device.setStatus(.paused(.noNetwork, accountID: "A"))
        case .beforeTheFirstStatus:
            await device.transport.setReportsStatusOnStart(false)
            await device.restart()
        case .duringAFetch:
            let records = Array(await cloud.records().values)
            await device.transport.deliver(.fetched(changed: records, deleted: [], accountID: "A"))
            await device.settle()
        }

        let (document, outcome) = try await open(moved, on: device)
        #expect(outcome == .takeOver(entry.id))
        #expect(document.entry?.id == entry.id)
        document.setNotes(CompanionNotes(format: .rtf, pages: [Data("one|two".utf8)]))
        await document.flush()
        switch state {
        case .noNetwork: await device.setStatus(.available(accountID: "A"))
        case .beforeTheFirstStatus: await device.transport.reportStatus()
        case .duringAFetch: await device.transport.deliver(.fetchFinished(accountID: "A"))
        }
        await device.settle()
        await device.sync()
        #expect(await device.companions.entries().map(\.id) == [entry.id])
        #expect(await cloud.records().count == 1)
        #expect(await device.engine.links().values.compactMap { $0 } == [entry.id])
        #expect(await recordNotes() == [["one", "two"]])
    }

    /// The lost entry comes back first; the table then joins it with the record of the
    /// identical file, and both notes stay.
    @MainActor
    @Test func aTakenOverEntryIsThenAttachedToTheRecordOfItsFile() async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()

        let moved = "Moved.pdf"
        let second = await device([moved: MatchingPDF.read(moved, inCloud: false, hash: "h-original", texts: MatchingPDF.texts)])
        await second.setStatus(.paused(.noNetwork, accountID: "A"))
        let (lost, _) = try await open(on: second)
        lost.setNotes(CompanionNotes(format: .rtf, pages: [Data("lost".utf8)]))
        await lost.close()
        await second.settle()
        let lostID = try #require(await second.entry()?.id)
        second.locator.files[SyncDevice.pdfName] = nil

        let (document, outcome) = try await open(moved, on: second)
        #expect(outcome == .takeOver(lostID))
        await second.setStatus(.available(accountID: "A"))
        await second.sync()
        #expect(await second.companions.entries().map(\.id) == [lostID])
        #expect(await cloud.records().count == 1)
        #expect(await second.engine.links().values.compactMap { $0 } == [lostID])
        #expect(Set(document.notes.map { String(decoding: $0.pages.first ?? Data(), as: UTF8.self) }?.split(separator: "|").map(String.init) ?? []) == ["one", "lost"])
    }

    /// A lost entry with a record keeps it when taken over; a free record of the same file stays
    /// free, and records are never merged into each other.
    @MainActor
    @Test func aTakenOverEntryKeepsItsRecordAndAFreeRecordStaysFree() async throws {
        let moved = "Moved.pdf"
        let device = await device([moved: MatchingPDF.read(moved, inCloud: false, hash: "h-original", texts: MatchingPDF.texts)])
        let entry = await device.createEntry { $0.setNote("lost") }
        await device.sync()
        let own = try #require(await device.engine.links().first { $0.value == entry.id }?.key)
        // A record of the same file under another name, as another device may have created it.
        let record = try #require(await cloud.decodedRecords().first)
        var otherEntry = entry
        otherEntry.setNote("other")
        let other = SyncRecord(
            fingerprint: record.fingerprint, pdfModified: record.pdfModified,
            content: try #require(SyncedDeck(otherEntry, includingDrawings: true)), dates: record.dates
        )
        _ = await cloud.put("other record", payload: try other.encoded(), account: "A")
        await device.fetch()
        device.locator.files[SyncDevice.pdfName] = nil

        let (document, outcome) = try await open(moved, on: device)
        #expect(outcome == .takeOver(entry.id))
        await device.sync()
        #expect(await device.companions.entries().map(\.id) == [entry.id])
        #expect(await device.engine.links() == [own: entry.id, "other record": nil])
        #expect(document.notes.map { String(decoding: $0.pages.first ?? Data(), as: UTF8.self) } == "lost")
        #expect(Set(await recordNotes()) == [["lost"], ["other"]])
    }

    @MainActor
    @Test func twoStrongLostEntriesAreNotTakenOver() async throws {
        let names = ["One.pdf", "Two.pdf"]
        var pdfs = Dictionary(uniqueKeysWithValues: names.map { ($0, MatchingPDF.read($0, inCloud: false, hash: "h-original", texts: MatchingPDF.texts)) })
        pdfs["Moved.pdf"] = MatchingPDF.read("Moved.pdf", inCloud: false, hash: "h-original", texts: MatchingPDF.texts)
        let device = await device(pdfs)
        for name in names { await device.createEntry(named: name) { $0.setNote(name) } }
        await device.sync()
        for name in names { device.locator.files[name] = nil }
        await device.setStatus(.paused(.noNetwork, accountID: "A"))
        let (_, outcome) = try await open("Moved.pdf", on: device)
        #expect(outcome == .none)
    }

    @MainActor
    @Test func aWeakLostEntryIsNotTakenOverWithoutICloud() async throws {
        let handout = "Optics handout.pdf"
        let device = await device([handout: MatchingPDF.handout])
        await device.createEntry(named: handout) { $0.setNote("one") }
        await device.sync()
        device.locator.files[handout] = nil
        await device.setStatus(.paused(.noNetwork, accountID: "A"))
        let (_, outcome) = try await open(on: device)
        #expect(outcome == .none)
    }

    @MainActor
    @Test func aLostBookmarkIsTakenOverWithoutASecondEntryOrRecord() async throws {
        let device = await device(["Moved.pdf": MatchingPDF.read("Moved.pdf", inCloud: false, hash: "h-original", texts: MatchingPDF.texts)])
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        device.locator.files[SyncDevice.pdfName] = nil

        let (document, outcome) = try await open("Moved.pdf", on: device)
        #expect(outcome == .takeOver(entry.id))
        #expect(document.entry?.id == entry.id)
        #expect(document.orphan == nil)
        await device.sync()
        #expect(await device.companions.entries().map(\.id) == [entry.id])
        #expect(await cloud.records().count == 1)
        #expect(await device.engine.links().values.compactMap { $0 } == [entry.id])
        #expect(await device.entry(named: "Moved.pdf")?.note() == "one")
    }

    // An outcome that arrives after the document closed takes nothing over: the closed
    // document's entry is the store's again.
    @MainActor
    @Test func aClosedDocumentTakesNothingOver() async throws {
        let device = await device(["Moved.pdf": MatchingPDF.read("Moved.pdf", inCloud: false, hash: "h-original", texts: MatchingPDF.texts)])
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        device.locator.files[SyncDevice.pdfName] = nil
        let url = device.locator.add("Moved.pdf")
        let document = DocumentCompanion(store: device.companions, saveDelay: .zero)
        document.holdsOrphanOfferForSync = true
        await document.open(pdfAt: url, pageCount: 3)
        let id = try #require(document.entry?.id)
        let outcome = await device.engine.pdfDidOpen(entry: id, pdf: MatchingPDF.pdf(device.pdfs["Moved.pdf"]))
        #expect(outcome == .takeOver(entry.id))
        await document.close()
        #expect(await document.applySyncOutcome(outcome) == nil)
        #expect(document.entry?.id == id)
        #expect(await device.companions.entries().contains { $0.id == entry.id })
    }

    @MainActor
    @Test func aWeakMatchOfALostEntryIsOfferedInsteadOfTheStoresCandidate() async throws {
        let device = await device(["Optics handout.pdf": MatchingPDF.handout])
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        device.locator.files[SyncDevice.pdfName] = nil

        let (document, outcome) = try await open("Optics handout.pdf", on: device)
        #expect(outcome == .offer(entry.id))
        #expect(document.orphan?.id == entry.id)
        // Nothing changed before the answer.
        #expect(await device.companions.entries().map(\.id) == [entry.id])
    }

    /// The outcome can arrive after the user has typed: replacing that is not offered.
    @MainActor
    @Test(arguments: [false, true])
    func nothingIsOfferedOnceTheUserHasEnteredData(saved: Bool) async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        device.locator.files[SyncDevice.pdfName] = nil
        let url = device.locator.add(SyncDevice.pdfName, id: "downloaded again")
        for outcome in [SyncOpenOutcome.none, .offer(entry.id)] {
            let document = DocumentCompanion(store: device.companions, saveDelay: .seconds(60))
            document.holdsOrphanOfferForSync = true
            await document.open(pdfAt: url, pageCount: 3)
            document.setNotes(CompanionNotes(format: .rtf, pages: [Data("typed".utf8)]))
            if saved { await document.flush() }
            _ = await document.applySyncOutcome(outcome)
            #expect(document.orphan == nil)
            #expect(document.entry?.note() == "typed")
            await document.close()
        }
        #expect(await device.companions.entries().contains { $0.id == entry.id })
    }

    @MainActor
    @Test func anAcceptedOfferKeepsTheRecord() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        let saves = await cloud.saveCount
        // The PDF was downloaded again: the old bookmark is lost, the file has the same name.
        device.locator.files[SyncDevice.pdfName] = nil
        let url = device.locator.add(SyncDevice.pdfName, id: "downloaded again")
        let document = DocumentCompanion(store: device.companions, saveDelay: .zero)
        await document.open(pdfAt: url, pageCount: 3)
        #expect(document.orphan?.id == entry.id)
        _ = await document.takeOverOrphan()
        await device.settle()
        document.setNotes(CompanionNotes(format: .rtf, pages: [Data("one|two".utf8)]))
        await document.flush()
        await device.settle()
        await device.sync()
        #expect(await cloud.records().count == 1)
        #expect(await cloud.saveCount == saves + 1)
        #expect(await recordNotes() == [["one", "two"]])
        #expect(await device.engine.links().values.compactMap { $0 } == [entry.id])
    }

    // MARK: - Asking before joining

    @MainActor
    @Test(arguments: [true, false])
    func notesOnBothSidesOfAStrongMatchWaitForTheAnswer(answer: Bool) async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let second = await device([SyncDevice.pdfName: MatchingPDF.recompiled])
        await second.createEntry { $0.setNote("two") }
        await second.sync()

        // Not open: it waits, with no record and no question.
        #expect(await cloud.records().count == 1)
        #expect(await second.transport.pending.isEmpty)
        #expect(await second.engine.questions.isEmpty)
        #expect(await second.engine.status.waitingEntryCount == 1)

        let (document, outcome) = try await open(on: second)
        #expect(outcome == .synced)
        let question = try #require(await second.engine.questions.first)
        #expect(question.joinsData)
        #expect(question.fileName == MatchingPDF.original.location.fileName)
        #expect(await recordNotes() == [["one"]])

        await second.engine.answer(question, use: answer)
        await second.sync()
        await first.sync()
        await second.sync()
        #expect(await second.engine.questions.isEmpty)
        #expect(await second.engine.status.waitingEntryCount == 0)
        if answer {
            #expect(await cloud.records().count == 1)
            #expect(await notes(first) == ["one", "two"])
            #expect(await notes(second) == ["one", "two"])
            #expect(document.notes.map { Set(String(decoding: $0.pages[0], as: UTF8.self).split(separator: "|").map(String.init)) } == ["one", "two"])
        } else {
            #expect(await cloud.records().count == 2)
            #expect(await notes(first) == ["one"])
            #expect(await notes(second) == ["two"])
            // Remembered: no question after a restart either.
            await document.close()
            await second.restart()
            await second.sync()
            _ = try await open(on: second)
            #expect(await second.engine.questions.isEmpty)
            #expect(await cloud.records().count == 2)
        }
    }

    @Test func identicalPDFsJoinWithoutAQuestion() async {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let second = await device()
        await second.createEntry { $0.setNote("two") }
        await second.sync()
        await first.sync()
        #expect(await cloud.records().count == 1)
        #expect(await notes(first) == ["one", "two"])
        #expect(await notes(second) == ["one", "two"])
        #expect(await second.engine.questions.isEmpty)
    }

    @Test func notesOnOneSideJoinWithoutAQuestion() async {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let second = await device([SyncDevice.pdfName: MatchingPDF.recompiled])
        await second.createEntry { $0.settings.groupsBuildSteps = true }
        await second.sync()
        await first.sync()
        #expect(await cloud.records().count == 1)
        #expect(await notes(second) == ["one"])
        #expect(await first.entry()?.settings.groupsBuildSteps == true)
    }

    // MARK: - Records without an entry

    @MainActor
    @Test func aRecordCreatesNoEntryUntilAPDFMatches() async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let second = await device()
        await second.sync()
        #expect(await second.companions.entries().isEmpty)

        let (document, outcome) = try await open(on: second)
        #expect(outcome == .synced)
        #expect(document.notes?.pages.first == Data("one".utf8))
        #expect(await second.companions.entries().count == 1)
        #expect(await second.entry()?.note() == "one")
        #expect(await cloud.records().count == 1)
    }

    @Test func aNeverStoredEntryGivesItsRecordBackWhenItsDocumentCloses() async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let second = await device()
        await second.sync()
        let owner = RefusingOwner()
        let opening = try #require(await second.companions.open(pdfAt: second.pdfURL, pageCount: 3, owner: owner))
        await second.engine.pdfDidOpen(entry: opening.entry.id, pdf: MatchingPDF.pdf(MatchingPDF.original))
        await second.settle()
        #expect(await second.engine.links().values.compactMap { $0 } == [opening.entry.id])

        await second.companions.release(opening.entry.id, owner: owner)
        await second.settle()
        #expect(await second.engine.links().values.compactMap { $0 }.isEmpty)
        #expect(await second.companions.entries().isEmpty)
    }

    @Test func twoDevicesThatEachCreatedAnEntryEndWithOneRecord() async {
        let first = await device()
        let second = await device()
        await first.fetch()
        await second.fetch()
        await first.createEntry { $0.setNote("one") }
        await second.createEntry { $0.setNote("two") }
        await first.send()
        // The same name, derived from the file: the second save is refused and merged.
        await second.send()
        for _ in 0..<2 {
            await first.sync()
            await second.sync()
        }
        #expect(await cloud.records().count == 1)
        #expect(await recordNotes() == [["one", "two"]])
        #expect(await notes(first) == ["one", "two"])
        #expect(await notes(second) == ["one", "two"])
    }

    // MARK: - Weak matches

    @MainActor
    @Test(arguments: [true, false])
    func aWeakMatchAsksOnlyWhenItsPDFIsOpen(answer: Bool) async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let saves = await cloud.saveCount
        let handout = "Optics handout.pdf"
        let second = await device([handout: MatchingPDF.handout])
        await second.createEntry(named: handout) { $0.setNote("two") }
        await second.sync()
        #expect(await cloud.saveCount == saves)
        #expect(await second.transport.payloads().isEmpty)
        #expect(await second.engine.questions.isEmpty)

        _ = try await open(handout, on: second)
        let question = try #require(await second.engine.questions.first)
        #expect(question.joinsData)
        await second.engine.answer(question, use: answer)
        await second.sync()
        await first.sync()
        #expect(await cloud.records().count == (answer ? 1 : 2))
        #expect(await notes(first) == (answer ? ["one", "two"] : ["one"]))
        #expect(await notes(second, handout) == (answer ? ["one", "two"] : ["two"]))
    }

    @MainActor
    @Test func aWeakMatchWithoutNotesInTheRecordIsNotAsked() async throws {
        let first = await device()
        await first.createEntry { $0.settings.groupsBuildSteps = true }
        await first.sync()
        let handout = "Optics handout.pdf"
        let second = await device([handout: MatchingPDF.handout])
        await second.createEntry(named: handout) { $0.setNote("two") }
        await second.sync()
        _ = try await open(handout, on: second)
        #expect(await second.engine.questions.isEmpty)
        #expect(await cloud.records().count == 2)
    }

    // MARK: - When entries are decided

    @Test func nothingIsDecidedBeforeTheFirstFetchOrWhileAFetchIsUnderWay() async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()

        let second = await device()
        await second.createEntry { $0.setNote("two") }
        #expect(await second.engine.links().isEmpty)
        #expect(await second.transport.pending.isEmpty)

        let records = Array(await cloud.records().values)
        await second.transport.deliver(.fetched(changed: records, deleted: [], accountID: "A"))
        await second.settle()
        await second.edit { $0.setNote("two|three") }
        #expect(await second.engine.links().values.compactMap { $0 }.isEmpty)
        #expect(await second.transport.pending.isEmpty)

        await second.transport.deliver(.fetchFinished(accountID: "A"))
        await second.settle()
        let entry = try #require(await second.entry())
        #expect(await second.engine.links() == [records[0].name: entry.id])
    }

    /// At launch windows open before the transport reports its status. With an entry whose PDF is
    /// lost but no NOTES-12 offer for this PDF, the record fetched later is attached and applied.
    @MainActor
    @Test func aRecordFetchedAfterLaunchIsAttachedToAnOpenPDF() async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()

        let second = await SyncDevice(cloud: cloud, clock: clock, account: nil)
        second.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        second.pdfs["Lost.pdf"] = MatchingPDF.budget
        await second.createEntry(named: "Lost.pdf") { $0.setNote("lost") }
        second.locator.files["Lost.pdf"] = nil

        let (document, outcome) = try await open(on: second)
        #expect(outcome == .none)
        #expect(document.orphan == nil)
        await second.setStatus(.available(accountID: "A"))
        let opened = try #require(document.entry?.id)
        #expect(await second.engine.links().values.contains(opened))
        #expect(document.notes.map { String(decoding: $0.pages.first ?? Data(), as: UTF8.self) } == "one")
    }

    /// A PDF opened while a fetch is under way gets the store's NOTES-12 offer. Until the user
    /// answers it, the empty entry takes no record, so a takeover replaces nothing synced; after a
    /// decline it is decided as any other.
    @MainActor
    @Test func anOpenNOTES12OfferHoldsTheEntryUntilItIsDeclined() async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()

        // An entry of another deck under the same name, whose PDF is then lost.
        let second = await device([SyncDevice.pdfName: MatchingPDF.budget])
        await second.createEntry { $0.setNote("lost") }
        await second.sync()
        second.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        second.locator.files[SyncDevice.pdfName] = nil
        let url = second.locator.add(SyncDevice.pdfName, id: "copy")

        let records = Array(await cloud.records().values)
        await second.transport.deliver(.fetched(changed: records, deleted: [], accountID: "A"))
        await second.settle()
        let (document, outcome) = try await open(at: url, on: second)
        #expect(outcome == .none)
        #expect(document.orphan != nil)
        await second.transport.deliver(.fetchFinished(accountID: "A"))
        await second.settle()
        let opened = try #require(document.entry?.id)
        #expect(!(await second.engine.links().values.contains(opened)))

        await document.declineOrphan()
        await second.settle()
        #expect(await second.engine.links().values.contains(opened))
        #expect(document.notes.map { String(decoding: $0.pages.first ?? Data(), as: UTF8.self) } == "one")
    }

    /// A record created while the PDF is open is attached once the open settled NOTES-12.
    @MainActor
    @Test func aRecordThatArrivesWhileThePDFIsOpenIsAttached() async throws {
        let second = await device(["Lost.pdf": MatchingPDF.budget])
        await second.createEntry(named: "Lost.pdf") { $0.setNote("lost") }
        await second.sync()
        second.locator.files["Lost.pdf"] = nil
        let (document, _) = try await open(on: second)

        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        await second.sync()
        let opened = try #require(document.entry?.id)
        #expect(await second.engine.links().values.contains(opened))
        #expect(document.notes.map { String(decoding: $0.pages.first ?? Data(), as: UTF8.self) } == "one")
    }

    // MARK: - A no

    /// A no stores the PDF's entry, so the PDF keeps it and is not asked again at the next open.
    @MainActor
    @Test func aNoHoldsAfterTheDocumentCloses() async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let saves = await cloud.saveCount
        let handout = "Optics handout.pdf"
        let second = await device([handout: MatchingPDF.handout])
        await second.fetch()

        let (document, _) = try await open(handout, on: second)
        let question = try #require(await second.engine.questions.first)
        #expect(!question.joinsData)
        await second.engine.answer(question, use: false)
        await second.settle()
        let id = try #require(document.entry?.id)
        await document.close()
        await second.settle()
        #expect(await second.companions.entries().map(\.id) == [id])

        let (reopened, _) = try await open(handout, on: second)
        #expect(reopened.entry?.id == id)
        #expect(await second.engine.questions.isEmpty)
        await second.sync()
        #expect(!(await second.engine.links().values.contains(id)))
        #expect(await cloud.saveCount == saves)
        #expect(await second.engine.declinedPairs().map(\.entryID) == [id])

        await reopened.close()
        await second.companions.delete(id)
        await second.settle()
        #expect(await second.engine.declinedPairs().isEmpty)
    }

    /// A no is about the PDF: when the PDF takes a lost entry over, that entry keeps the no.
    @MainActor
    @Test func aNoPassesToTheEntryThatTakesThePDFOver() async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let record = try #require(await cloud.records().keys.first)

        let handout = "Optics handout.pdf"
        let old = "Old handout.pdf"
        let second = await device([
            handout: MatchingPDF.handout,
            old: MatchingPDF.read(old, inCloud: false, hash: "h-handout", texts: ["Handout cover"] + MatchingPDF.changed(MatchingPDF.texts).dropFirst()),
        ])
        await second.fetch()
        // An entry of the same file elsewhere, with notes and without a record (it waits).
        let (oldDocument, _) = try await open(old, on: second)
        oldDocument.setNotes(CompanionNotes(format: .rtf, pages: [Data("x".utf8)]))
        await oldDocument.close()
        await second.settle()
        let lostID = try #require(await second.entry(named: old)?.id)

        let (document, _) = try await open(handout, on: second)
        let question = try #require(await second.engine.questions.first { $0.recordName == record })
        await second.engine.answer(question, use: false)
        await second.settle()
        let id = try #require(document.entry?.id)
        await document.close()
        await second.settle()

        second.locator.files[old] = nil
        let (reopened, outcome) = try await open(handout, on: second)
        #expect(outcome == .takeOver(lostID))
        #expect(reopened.entry?.id == lostID)
        #expect(await second.engine.questions.isEmpty)
        #expect(await second.engine.declinedPairs() == [SyncDeclinedPair(entryID: lostID, recordName: record)])
        #expect(!(await second.engine.declinedPairs().contains(SyncDeclinedPair(entryID: id, recordName: record))))
        await second.sync()
        let links = await second.engine.links()
        #expect(links[record] == .some(nil))
        #expect(links.values.contains(lostID))
        #expect(await cloud.records().count == 2)
    }

    /// The setup of `aNoPassesToTheEntryThatTakesThePDFOver` without the reopen: the handout's
    /// entry declined the first device's record and was stored; its PDF then lost to a lost entry
    /// of the same file, which waits with notes. Returns the record, the handout's entry and the
    /// lost one.
    @MainActor
    private func declinedHandoutAndLostEntry() async throws -> (device: SyncDevice, record: String, id: UUID, lostID: UUID) {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let record = try #require(await cloud.records().keys.first)

        let handout = "Optics handout.pdf"
        let old = "Old handout.pdf"
        let second = await device([
            handout: MatchingPDF.handout,
            old: MatchingPDF.read(old, inCloud: false, hash: "h-handout", texts: ["Handout cover"] + MatchingPDF.changed(MatchingPDF.texts).dropFirst()),
        ])
        await second.fetch()
        let (oldDocument, _) = try await open(old, on: second)
        oldDocument.setNotes(CompanionNotes(format: .rtf, pages: [Data("x".utf8)]))
        await oldDocument.close()
        await second.settle()
        let lostID = try #require(await second.entry(named: old)?.id)

        let (document, _) = try await open(handout, on: second)
        let question = try #require(await second.engine.questions.first { $0.recordName == record })
        await second.engine.answer(question, use: false)
        await second.settle()
        let id = try #require(document.entry?.id)
        await document.close()
        await second.settle()
        second.locator.files[old] = nil
        return (second, record, id, lostID)
    }

    /// The takeover is one fact for the engine, whatever was queued before it: a save of the
    /// handout's entry that the engine handles only after the store deleted that entry (or before
    /// the takeover) never drops the no, and the lost entry is not asked about the record again.
    @MainActor
    @Test(arguments: [false, true])
    func aNoPassesOverASaveQueuedBeforeTheTakeover(engineHandledTheSave: Bool) async throws {
        let (second, record, id, lostID) = try await declinedHandoutAndLostEntry()
        let handout = "Optics handout.pdf"
        let owner = RefusingOwner()
        let url = try #require(second.locator.files[handout]?.url)
        let opening = try #require(await second.companions.open(pdfAt: url, pageCount: 3, owner: owner))
        #expect(opening.entry.id == id)
        let outcome = await second.engine.pdfDidOpen(entry: id, pdf: MatchingPDF.pdf(second.pdfs[handout]))
        #expect(outcome == .takeOver(lostID))
        await second.settle()

        var saved = opening.entry
        saved.lastOpened = saved.lastOpened.addingTimeInterval(1)
        if engineHandledTheSave {
            await second.companions.save(saved, owner: owner)
            await second.settle()
            #expect(await second.companions.takeOver(lostID, for: saved, owner: owner) != nil)
        } else {
            // One step of the store: the engine reads the store only after the deletion.
            #expect(await second.companions.saveThenTakeOver(saved, owner: owner, orphan: lostID) != nil)
        }
        await second.settle()
        #expect(await second.engine.questions.isEmpty)
        #expect(await second.engine.declinedPairs() == [SyncDeclinedPair(entryID: lostID, recordName: record)])

        await second.engine.pdfDidOpen(entry: lostID, pdf: MatchingPDF.pdf(second.pdfs[handout]))
        await second.settle()
        await second.sync()
        #expect(await second.engine.questions.isEmpty)
        #expect(await second.engine.declinedPairs() == [SyncDeclinedPair(entryID: lostID, recordName: record)])
        let links = await second.engine.links()
        #expect(links[record] == .some(nil))
        #expect(links.values.contains(lostID))
        withExtendedLifetime(owner) {}
    }

    /// The window closes between the takeover and the `pdfDidOpen` of the entry that took the PDF
    /// over: that entry still gets the PDF's fingerprint, from the replaced entry, unless it has a
    /// newer one of the same PDF already (issue 453).
    @MainActor
    @Test(arguments: [false, true])
    func theFingerprintPassesToTheEntryThatTakesThePDFOver(successorOpenedFirst: Bool) async throws {
        let (second, _, id, lostID) = try await declinedHandoutAndLostEntry()
        let handout = "Optics handout.pdf"
        let owner = RefusingOwner()
        let url = try #require(second.locator.files[handout]?.url)
        let opening = try #require(await second.companions.open(pdfAt: url, pageCount: 3, owner: owner))
        let pdf = MatchingPDF.pdf(second.pdfs[handout])
        #expect(await second.engine.pdfDidOpen(entry: id, pdf: pdf) == .takeOver(lostID))
        await second.settle()
        let newer = SyncPDF(fingerprint: pdf.fingerprint, modified: Date(timeIntervalSince1970: 1_900_000_000))
        if successorOpenedFirst {
            await second.engine.pdfDidOpen(entry: lostID, pdf: newer)
        }
        #expect(await second.companions.takeOver(lostID, for: opening.entry, owner: owner) != nil)
        await second.companions.release(lostID, owner: owner)
        await second.settle()
        await second.sync()
        let name = try #require(await second.engine.links().first { $0.value == lostID }?.key)
        let payload = try #require(await cloud.records()[name]?.payload)
        guard case .record(let record) = SyncRecord.decode(payload) else {
            Issue.record("No record")
            return
        }
        #expect(record.fingerprint == pdf.fingerprint)
        #expect(record.pdfModified == (successorOpenedFirst ? newer.modified : nil))
        withExtendedLifetime(owner) {}
    }

    /// An entry the store does not find but never reported gone (its document went away without
    /// releasing it) is not taken for deleted: it keeps its no and fingerprint, and is not asked
    /// again once it is back.
    @MainActor
    @Test func aMissingEntryWithoutADeletionKeepsItsNo() async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let record = try #require(await cloud.records().keys.first)
        let handout = "Optics handout.pdf"
        let second = await device([handout: MatchingPDF.handout])
        await second.fetch()

        // Held before its first save by an owner that will not store it.
        let url = second.locator.add(handout)
        var owner: RefusingOwner? = RefusingOwner()
        let opening = try #require(await second.companions.open(pdfAt: url, pageCount: 3, owner: owner))
        let id = opening.entry.id
        await second.engine.pdfDidOpen(entry: id, pdf: MatchingPDF.pdf(second.pdfs[handout]))
        await second.settle()
        let question = try #require(await second.engine.questions.first { $0.entryID == id && $0.recordName == record })
        await second.engine.answer(question, use: false)
        await second.settle()
        #expect(await second.engine.declinedPairs() == [SyncDeclinedPair(entryID: id, recordName: record)])

        // The owner goes without a release: the store neither finds the entry nor reports it gone.
        owner = nil
        await second.companions.orphanSettled(id)
        await second.settle()
        #expect(await second.companions.syncTarget(id) == nil)
        #expect(await second.engine.declinedPairs() == [SyncDeclinedPair(entryID: id, recordName: record)])
        #expect(await second.engine.questions.isEmpty)

        // Back, held by a document again: still declined, no question.
        let back = RefusingOwner()
        await second.companions.save(opening.entry, owner: back)
        await second.settle()
        await second.sync()
        #expect(await second.engine.questions.isEmpty)
        #expect(await second.engine.declinedPairs() == [SyncDeclinedPair(entryID: id, recordName: record)])
        #expect(!(await second.engine.links().values.contains(id)))
        withExtendedLifetime(back) {}
    }

    // MARK: - A refused first save

    @Test func aRefusedFirstSaveOfAnotherVersionGivesTheNameUp() async throws {
        let first = await device()
        let second = await device()
        await second.fetch()
        let entry = await first.createEntry { $0.setNote("one") }
        await first.sync()
        // The first device's PDF was recompiled at the same place; its record says so.
        await first.engine.pdfDidOpen(entry: entry.id, pdf: MatchingPDF.pdf(MatchingPDF.recompiled))
        await first.engine.documentDidClose(entry: entry.id)
        await first.sync()
        #expect(await cloud.decodedRecords().first?.fingerprint == MatchingPDF.recompiled)

        // The second device still has the original, the name of the first record.
        await second.createEntry { $0.setNote("two") }
        await second.send()
        await second.sync()
        let saves = await cloud.saveCount
        await second.sync()
        await second.sync()
        #expect(await cloud.saveCount == saves)
        #expect(await cloud.records().count == 1)
        #expect(await recordNotes() == [["one"]])
        #expect(await notes(second) == ["two"])
        #expect(await second.engine.status.waitingEntryCount == 1)
        #expect(await second.engine.links().values.compactMap { $0 }.isEmpty)
    }

    /// The entry that gave the name up waits in its account: an account change takes nothing
    /// of it along, also after a relaunch there.
    @Test(arguments: [false, true])
    func anEntryThatGaveItsNameUpStaysInItsAccount(relaunches: Bool) async throws {
        let first = await device()
        let second = await device()
        await second.fetch()
        let entry = await first.createEntry { $0.setNote("one") }
        await first.sync()
        await first.engine.pdfDidOpen(entry: entry.id, pdf: MatchingPDF.pdf(MatchingPDF.recompiled))
        await first.engine.documentDidClose(entry: entry.id)
        await first.sync()
        await second.createEntry { $0.setNote("two") }
        await second.send()
        #expect(await second.engine.links().values.compactMap { $0 }.isEmpty)

        await second.setStatus(.available(accountID: "B"))
        if relaunches { await second.restart() }
        for _ in 0..<2 { await second.sync() }
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await notes(second) == ["two"])
    }

    /// The same name is the same file: a version this app cannot read keeps the name and the
    /// link, holds the entry, and merges once it is readable.
    @Test func aRefusedFirstSaveOfAnUnreadableVersionKeepsTheName() async throws {
        let first = await device()
        let second = await device()
        await second.fetch()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let (name, readable) = try #require(await cloud.records().first.map { ($0.key, $0.value.payload) })
        _ = await cloud.put(name, payload: Data(#"{ "formatVersion": 99 }"#.utf8), account: "A")

        let entry = await second.createEntry { $0.setNote("two") }
        await second.send()
        for _ in 0..<2 { await second.sync() }
        #expect(await second.engine.links() == [name: entry.id])
        #expect(await cloud.records().count == 1)
        #expect(await cloud.records()[name]?.payload == Data(#"{ "formatVersion": 99 }"#.utf8))
        #expect(await notes(second) == ["two"])

        _ = await cloud.put(name, payload: readable, account: "A")
        for _ in 0..<2 { await second.sync() }
        #expect(await second.engine.links() == [name: entry.id])
        #expect(await cloud.records().count == 1)
        #expect(await notes(second) == ["one", "two"])
        #expect(await recordNotes() == [["one", "two"]])
    }

    @Test func aRefusedFirstSaveOnADeletionMarkTakesARandomName() async throws {
        let first = await device()
        let second = await device()
        await second.fetch()
        let entry = await first.createEntry { $0.setNote("one") }
        await first.sync()
        await first.companions.delete(entry.id)
        await first.settle()
        await first.send()
        let markName = try #require(await cloud.marks().first)

        await second.createEntry { $0.setNote("two") }
        // Sent before the mark is fetched: the save is refused with the mark.
        await second.send()
        #expect(await second.engine.links()[markName] == nil)
        for _ in 0..<3 { await second.sync() }
        let saves = await cloud.saveCount
        await second.sync()
        #expect(await cloud.saveCount == saves)
        #expect(await cloud.marks() == [markName])
        #expect(await recordNotes() == [["two"]])
        #expect(await notes(second) == ["two"])
        #expect(await second.engine.links().count == 1)
        #expect(await second.engine.links()[markName] == nil)
    }
}

extension CompanionStore {
    /// A document's queued save and its takeover in one step of the store, so the engine reads
    /// the store only once both changes are made: the order a serial chain can produce.
    func saveThenTakeOver(_ entry: CompanionEntry, owner: any CompanionEntryOwner, orphan orphanID: UUID) async -> CompanionEntry? {
        save(entry, owner: owner)
        return await takeOver(orphanID, for: entry, owner: owner)
    }
}
