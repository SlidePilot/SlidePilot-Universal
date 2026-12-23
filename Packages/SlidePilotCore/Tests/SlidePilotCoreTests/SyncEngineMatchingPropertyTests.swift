import Foundation
import Testing
@testable import SlidePilotCore

/// Generated scenarios for matching (SYNC-01, SYNC-04): three devices hold PDFs from a small pool
/// (identical, similar at the same place, similar elsewhere, different, names only), open and close
/// them, write notes and answer questions yes or no at random. Afterwards no note text is lost,
/// links are one to one, decks of different families share a record only after a yes, and devices
/// that hold the identical PDF end in one record with the same content.
@Suite
struct SyncEngineMatchingPropertyTests {
    private struct Item {
        var name: String
        var fingerprint: DeckFingerprint
        /// Decks that may join without a question; others join only after a yes.
        var family: Character
    }

    private static let pool = [
        Item(name: SyncDevice.pdfName, fingerprint: MatchingPDF.original, family: "A"),
        Item(name: SyncDevice.pdfName, fingerprint: MatchingPDF.recompiled, family: "A"),
        Item(name: "Optics handout.pdf", fingerprint: MatchingPDF.handout, family: "B"),
        Item(name: "Budget.pdf", fingerprint: MatchingPDF.budget, family: "C"),
        Item(name: SyncDevice.pdfName, fingerprint: MatchingPDF.namesOnly, family: "D"),
    ]

    /// Families joined by a yes, as a union-find.
    private struct Families {
        private var parent: [Character: Character] = [:]

        func root(_ family: Character) -> Character {
            var family = family
            while let next = parent[family], next != family { family = next }
            return family
        }

        mutating func join(_ families: Set<Character>) {
            guard let first = families.first else { return }
            for family in families where root(family) != root(first) { parent[root(family)] = root(first) }
        }

        /// No yes joined it with another family.
        func isAlone(_ family: Character) -> Bool {
            !"ABCD".contains { $0 != family && root($0) == root(family) }
        }
    }

    private struct Device {
        var sync: SyncDevice
        var items: [Int]
        var documents: [Int: DocumentCompanion] = [:]
    }

    @MainActor
    @Test(arguments: 0..<30)
    func matchingKeepsDecksApartAndLosesNothing(seed: Int) async throws {
        var random = SyncGenerator(state: UInt64(seed) &* 104_729 &+ 7)
        let cloud = FakeCloud()
        let clock = SyncTestClock()
        var devices: [Device] = []
        for _ in 0..<3 {
            let device = await SyncDevice(cloud: cloud, clock: clock)
            var items = [[0, 1, 4].randomElement(using: &random)!]
            if Bool.random(using: &random) { items.append(2) }
            if Bool.random(using: &random) { items.append(3) }
            for index in items {
                let item = Self.pool[index]
                device.pdfs[item.name] = item.fingerprint
                if item.name != SyncDevice.pdfName { device.locator.add(item.name) }
            }
            devices.append(Device(sync: device, items: items))
        }
        var written: [(device: Int, item: Int, token: String)] = []
        var families = Families()
        var answeredNo = false
        var log: [String] = ["items \(devices.map(\.items))"]
        var nextToken = 1

        func open(_ index: Int, item: Int) async throws {
            guard devices[index].documents[item] == nil else { return }
            let device = devices[index].sync
            let name = Self.pool[item].name
            let document = DocumentCompanion(store: device.companions, saveDelay: .zero)
            document.holdsOrphanOfferForSync = true
            await document.open(pdfAt: try #require(device.locator.files[name]?.url), pageCount: 3)
            let id = try #require(document.entry?.id)
            let outcome = await device.engine.pdfDidOpen(entry: id, pdf: MatchingPDF.pdf(Self.pool[item].fingerprint))
            _ = await document.applySyncOutcome(outcome)
            await device.settle()
            devices[index].documents[item] = document
            log.append("d\(index) open \(item): \(outcome)")
        }

        func answer(_ index: Int) async {
            let device = devices[index].sync
            for question in await device.engine.questions {
                let use = Bool.random(using: &random)
                log.append("d\(index) answers \(use) about \(question.fileName)")
                if use {
                    // An open document's entry may not be stored yet.
                    let open = devices[index].documents.first { $0.value.entry?.id == question.entryID }
                    let stored = await device.companions.entries().first { $0.id == question.entryID }
                    let entry = open?.value.entry ?? stored
                    let item = open?.key ?? devices[index].items.first { Self.pool[$0].name == entry?.pdf.fileName }
                    let record = await cloud.records()[question.recordName].flatMap {
                        if case .record(let record) = SyncRecord.decode($0.payload) { record } else { nil }
                    }
                    var joined = Self.families(in: String(decoding: record?.content.notes[0]?.text ?? Data(), as: UTF8.self))
                    joined.formUnion(Self.families(in: entry?.note() ?? ""))
                    if let item { joined.insert(Self.pool[item].family) }
                    log.append("d\(index) joins \(joined.sorted())")
                    families.join(joined)
                } else {
                    answeredNo = true
                }
                await device.engine.answer(question, use: use)
                await device.settle()
            }
        }

        for _ in 0..<50 {
            let index = Int.random(in: 0..<devices.count, using: &random)
            let device = devices[index].sync
            let item = devices[index].items.randomElement(using: &random)!
            switch Int.random(in: 0..<9, using: &random) {
            case 0:
                try await open(index, item: item)
            case 1:
                if let document = devices[index].documents.removeValue(forKey: item) {
                    await document.close()
                    await device.settle()
                    log.append("d\(index) close \(item)")
                }
            case 2, 3:
                let token = "\(Self.pool[item].family)\(nextToken)"
                nextToken += 1
                written.append((index, item, token))
                log.append("d\(index) writes \(token) for \(item)")
                let name = Self.pool[item].name
                if let document = devices[index].documents[item] {
                    let current = document.notes.map { String(decoding: $0.pages.first ?? Data(), as: UTF8.self) } ?? ""
                    let text = current.isEmpty ? token : current + "|" + token
                    document.setNotes(CompanionNotes(format: .rtf, pages: [Data(text.utf8)]))
                    await document.flush()
                    await device.settle()
                } else if var entry = await device.entry(named: name) {
                    let current = entry.note()
                    entry.setNote(current.isEmpty ? token : current + "|" + token)
                    await device.companions.save(entry)
                    await device.settle()
                } else {
                    let url = try #require(device.locator.files[name]?.url)
                    var entry = try #require(await device.companions.open(pdfAt: url, pageCount: 3)).entry
                    entry.setNote(token)
                    await device.companions.save(entry)
                    await device.settle()
                }
            case 4, 5:
                await device.fetch()
            case 6, 7:
                await device.send()
            default:
                await answer(index)
            }
        }

        // Every PDF opened and every question answered, until no new question comes up.
        for _ in 0..<6 {
            for index in devices.indices {
                for item in devices[index].items { try await open(index, item: item) }
            }
            for index in devices.indices {
                await devices[index].sync.sync()
                await answer(index)
                await devices[index].sync.sync()
            }
            var isQuiet = true
            for device in devices {
                if !(await device.sync.engine.questions.isEmpty) { isQuiet = false }
            }
            if isQuiet { break }
        }
        for index in devices.indices {
            for (_, document) in devices[index].documents { await document.close() }
            devices[index].documents = [:]
            await devices[index].sync.settle()
        }
        var saves = -1
        for _ in 0..<10 where saves != (await cloud.saveCount) {
            saves = await cloud.saveCount
            for device in devices { await device.sync.sync() }
        }
        let trace = log.joined(separator: "\n")

        // No note text is lost on the device that wrote it.
        for (index, item, token) in written {
            let note = await devices[index].sync.entry(named: Self.pool[item].name)?.note() ?? ""
            #expect(note.split(separator: "|").contains(Substring(token)), "\(token) gone on d\(index)\n\(trace)")
        }
        // A record has at most one entry and an entry at most one record, on every device.
        for (index, device) in devices.enumerated() {
            let entries = await device.sync.engine.links().values.compactMap { $0 }
            #expect(Set(entries).count == entries.count, "an entry with two records on d\(index)\n\(trace)")
        }
        // Decks of different families share a record only after a yes.
        for record in await cloud.decodedRecords() {
            let present = Self.families(in: String(decoding: record.content.notes[0]?.text ?? Data(), as: UTF8.self))
            #expect(Set(present.map(families.root)).count <= 1, "families \(present) joined without a yes\n\(trace)")
        }
        // Devices that hold the identical PDF end in one record with the same content, unless a
        // yes joined its family or another version of it is on a device (it may take the PDF).
        let held = Set(devices.flatMap(\.items))
        for item in [0, 1, 2, 3] where families.isAlone(Self.pool[item].family) && !(held.contains(0) && held.contains(1)) && !answeredNo {
            var recordNames: Set<String> = []
            var notes: Set<String> = []
            for device in devices where device.items.contains(item) {
                guard let entry = await device.sync.entry(named: Self.pool[item].name), entry.holdsUserContent else { continue }
                let links = await device.sync.engine.links()
                let name = links.first { $0.value == entry.id }?.key
                #expect(name != nil, "an entry of item \(item) has no record\n\(trace)")
                if let name { recordNames.insert(name) }
                notes.insert(entry.note().split(separator: "|").sorted().joined(separator: "|"))
            }
            #expect(recordNames.count <= 1, "item \(item) is in several records\n\(trace)")
            #expect(notes.count <= 1, "item \(item) differs between devices\n\(trace)")
        }
    }

    private static func families(in note: String) -> Set<Character> {
        Set(note.split(separator: "|").compactMap(\.first))
    }
}
