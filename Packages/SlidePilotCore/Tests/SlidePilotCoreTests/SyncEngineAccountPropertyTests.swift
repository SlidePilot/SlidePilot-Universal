import Foundation
import Testing
@testable import SlidePilotCore

/// Random sequences of edits, removals from iCloud, resets, sign-outs, account switches,
/// takeovers and restarts on one device (SYNC-08, ADR 0025, "Account changes"). After every
/// step: no record of an account holds a note that was written while the entry belonged to
/// another account, unless a takeover brought it there; and after every restart an entry has at
/// most one link.
@Suite
struct SyncEngineAccountPropertyTests {
    private static let accounts = ["A", "B", "C"]

    private enum Step: CaseIterable {
        case edit, sync, signOut, switchAccount, removeFromICloud, resetEncryptedData, turnOnAgain, takeOver, restart
    }

    @Test(arguments: 0..<24)
    func nothingReachesAnAccountUnasked(seed: Int) async throws {
        var random = SyncGenerator(state: UInt64(seed) &* 7919)
        let cloud = FakeCloud()
        let device = await SyncDevice(cloud: cloud, clock: SyncTestClock())
        device.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        let entry = await device.createEntry { $0.setNote("e0") }
        await device.sync()
        // The account each note may reach: the one the entry belonged to when it was written,
        // and those it was taken over into later.
        var owner = "A"
        var allowed: [String: Set<String>] = ["e0": ["A"]]
        var edits = 0
        var current: String? = "A"
        var history: [String] = []

        for _ in 0..<30 {
            let step = Step.allCases.randomElement(using: &random)!
            history.append("\(step)")
            switch step {
            case .edit:
                edits += 1
                let text = "e\(edits)"
                allowed[text] = [owner]
                await device.setNote(text)
            case .sync:
                await device.sync()
            case .signOut:
                current = nil
                await device.setStatus(.paused(.signedOut, accountID: nil))
            case .switchAccount:
                let account = Self.accounts.randomElement(using: &random)!
                current = account
                history.append(account)
                await device.setStatus(.available(accountID: account))
                await device.sync()
            case .removeFromICloud, .resetEncryptedData:
                guard let current else { continue }
                await cloud.removeAll(account: current)
                let event: SyncTransportEvent = step == .removeFromICloud
                    ? .removedFromICloud(accountID: current) : .encryptedDataReset(accountID: current)
                await device.transport.deliver(event)
                await device.settle()
            case .turnOnAgain:
                await device.setEnabled(true)
            case .takeOver:
                guard let current else { continue }
                let status = await device.engine.status
                guard status.canTakeOver, status.takeableEntryIDs.contains(entry.id) else { continue }
                #expect(await device.engine.takeOverOtherAccountEntries([entry.id], into: current))
                await device.settle()
                owner = current
                for text in allowed.keys { allowed[text]?.insert(current) }
            case .restart:
                await device.restart()
                let store = SyncStateStore(directory: device.root.appending(path: "Sync"))
                let links = await store.loadState().accounts.flatMap { $0.links.values }.filter { $0.entryID == entry.id }
                #expect(links.count <= 1, "seed \(seed): \(history)")
            }
            for account in Self.accounts {
                let records = await cloud.decodedRecords(account: account)
                #expect(records.count <= 1, "seed \(seed), \(account): \(history)")
                for record in records {
                    let text = String(decoding: record.content.notes[0]?.text ?? Data(), as: UTF8.self)
                    guard !text.isEmpty else { continue }
                    #expect(allowed[text, default: []].contains(account), "seed \(seed), \(account) holds \(text): \(history)")
                }
            }
        }
        // The entry's data on the device is never lost.
        #expect(await device.entry()?.note() == "e\(edits)")
    }

    // MARK: - Two devices, two entries, damaged files and crashes

    private enum Event: CaseIterable {
        case edit, editOnSecond, sync, syncSecond, signOut, switchAccount, removeFromICloud, resetEncryptedData,
             switchOff, switchOn, takeOver, deleteSecondEntry, deleteOnSecond, damageLinkFile, damageAccountFile,
             damageAccountAndLinkFile, crashDuringWrites, restart
    }

    private static let other = "Other.pdf"

    /// The rule of `nothingReachesAnAccountUnasked` with more of what can happen: a second device
    /// in A, a second entry, sync switched off and on, deletions, damaged link and account files
    /// (also both in one downtime), and writes that fail, followed by a kill before they are
    /// written, a restart after the disk works again, or no restart at all. A takeover lets only
    /// the notes of the entries it took into the account. After every step each entry has at
    /// most one link on disk, on both devices.
    @Test(arguments: 0..<24)
    func nothingReachesAnAccountUnaskedOnTwoDevices(seed: Int) async throws {
        var random = SyncGenerator(state: UInt64(seed) &* 104_729 &+ 17)
        let cloud = FakeCloud()
        let clock = SyncTestClock()
        let first = await SyncDevice(cloud: cloud, clock: clock)
        first.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        first.pdfs[Self.other] = MatchingPDF.budget
        let talk = await first.createEntry { $0.setNote("t0") }.id
        await first.createEntry(named: Self.other) { $0.setNote("o0") }
        await first.sync()
        let second = await SyncDevice(cloud: cloud, clock: clock)
        second.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        second.pdfs[Self.other] = MatchingPDF.budget
        await second.createEntry(named: Self.other)
        await second.sync()

        // Where each note may go: the account its entry belonged to when it was written, and
        // every account the first device took entries over into since.
        var owner: [String: String] = [SyncDevice.pdfName: "A", Self.other: "A"]
        var allowed: [String: Set<String>] = ["t0": ["A"], "o0": ["A"]]
        // The PDF whose entry each note was written into: a takeover lets only its own in.
        var pdfOf: [String: String] = ["t0": SyncDevice.pdfName, "o0": Self.other]
        var edits = 0
        var lastTalkNote = "t0"
        var current: String? = "A"
        var history: [String] = []

        func edit(_ device: SyncDevice, _ name: String, prefix: String) async {
            guard await device.entry(named: name) != nil else { return }
            edits += 1
            let text = "\(prefix)\(edits)"
            allowed[text] = [device === first ? owner[name]! : "A"]
            pdfOf[text] = name
            await device.edit(named: name) { $0.setNote(text) }
            if device === first, name == SyncDevice.pdfName { lastTalkNote = text }
        }

        func damage(_ file: URL) throws {
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return }
            try Data("{".utf8).write(to: file)
        }

        func perform(_ event: Event) async throws {
            switch event {
            case .edit:
                await edit(first, Bool.random(using: &random) ? SyncDevice.pdfName : Self.other, prefix: "f")
            case .editOnSecond:
                if await second.entry(named: Self.other) == nil { await second.createEntry(named: Self.other) }
                await edit(second, Self.other, prefix: "s")
            case .sync:
                await first.sync()
            case .syncSecond:
                await second.sync()
            case .signOut:
                current = nil
                await first.setStatus(.paused(.signedOut, accountID: nil))
            case .switchAccount:
                let account = Self.accounts.randomElement(using: &random)!
                current = account
                history.append(account)
                await first.setStatus(.available(accountID: account))
                await first.sync()
            case .removeFromICloud, .resetEncryptedData:
                guard let current else { return }
                await cloud.removeAll(account: current)
                let notice: SyncTransportEvent = event == .removeFromICloud
                    ? .removedFromICloud(accountID: current) : .encryptedDataReset(accountID: current)
                for device in [first, second] where current == "A" || device === first {
                    await device.transport.deliver(notice)
                    await device.settle()
                }
            case .switchOff:
                await first.setEnabled(false)
            case .switchOn:
                await first.setEnabled(true)
                if current == "A" { await second.setEnabled(true) }
            case .takeOver:
                guard let current else { return }
                let status = await first.engine.status
                guard status.canTakeOver, !status.takeableEntryIDs.isEmpty else { return }
                let ids = status.takeableEntryIDs
                if await first.engine.takeOverOtherAccountEntries(Set(ids), into: current) {
                    for name in [SyncDevice.pdfName, Self.other] {
                        guard let id = await first.entry(named: name)?.id, ids.contains(id) else { continue }
                        owner[name] = current
                        for (text, pdf) in pdfOf where pdf == name { allowed[text]?.insert(current) }
                    }
                }
                await first.settle()
            case .deleteSecondEntry:
                guard let id = await first.entry(named: Self.other)?.id else { return }
                await first.companions.delete(id)
                await first.settle()
            case .deleteOnSecond:
                guard let id = await second.entry(named: Self.other)?.id else { return }
                await second.companions.delete(id)
                await second.settle()
            case .damageLinkFile, .damageAccountFile, .damageAccountAndLinkFile:
                guard let current else { return }
                await first.engine.stop()
                let folder = first.root.appending(path: "Sync").appending(path: SyncStateStore.folderName(of: current))
                if event != .damageAccountFile {
                    let records = folder.appending(path: "records")
                    let files = ((try? FileManager.default.contentsOfDirectory(atPath: records.path(percentEncoded: false))) ?? []).sorted()
                    if let file = files.randomElement(using: &random) { try damage(records.appending(path: file)) }
                }
                if event != .damageLinkFile { try damage(folder.appending(path: "account.json")) }
                await first.restart()
            case .crashDuringWrites:
                first.writeFailures.file = [nil, "records", "unlinked-pdfs.json", "account.json"].randomElement(using: &random)!
                first.writeFailures.isOn = true
                let inner: [Event] = [.edit, .sync, .switchAccount, .removeFromICloud, .resetEncryptedData, .takeOver, .deleteSecondEntry]
                let step = inner.randomElement(using: &random)!
                history.append("\(step)")
                try await perform(step)
                switch Int.random(in: 0..<3, using: &random) {
                case 0:
                    // Killed: what failed is never written.
                    history.append("kill")
                    await first.engine.stop()
                    first.writeFailures.isOn = false
                    await first.restart()
                case 1:
                    history.append("restart")
                    first.writeFailures.isOn = false
                    await first.restart()
                default:
                    // The disk works again; the next step writes what failed.
                    history.append("continue")
                    first.writeFailures.isOn = false
                }
            case .restart:
                await first.restart()
            }
        }

        for _ in 0..<40 {
            let event = Event.allCases.randomElement(using: &random)!
            history.append("\(event)")
            try await perform(event)
            for (device, label) in [(first, "first"), (second, "second")] {
                let store = SyncStateStore(directory: device.root.appending(path: "Sync"))
                let ids = await store.loadState().accounts.flatMap { $0.links.values }.compactMap(\.entryID)
                #expect(ids.count == Set(ids).count, "seed \(seed), \(label): two links of one entry after \(history)")
            }
            for account in Self.accounts {
                for record in await cloud.decodedRecords(account: account) {
                    let text = String(decoding: record.content.notes[0]?.text ?? Data(), as: UTF8.self)
                    for part in text.split(separator: "|").map(String.init) {
                        #expect(allowed[part, default: []].contains(account), "seed \(seed), \(account) holds \(part): \(history)")
                    }
                }
            }
        }
        // The talk's newest note on the first device is never lost.
        let note = await first.entry()?.note() ?? ""
        #expect(note.split(separator: "|").map(String.init).contains(lastTalkNote), "seed \(seed): \(note) \(history)")
        _ = talk
    }
}
