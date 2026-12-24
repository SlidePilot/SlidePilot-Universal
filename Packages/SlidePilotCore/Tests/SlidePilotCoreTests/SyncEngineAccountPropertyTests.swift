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
                let links = await store.loadAccounts().flatMap { $0.links.values }.filter { $0.entryID == entry.id }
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
}
