import Foundation
import Testing
@testable import SlidePilotCore

/// Generated scenarios for the sync engine (SYNC-02): random edits on three devices, deliveries
/// in random order, pauses, account changes, restarts and crashes at every point of an apply.
/// Afterwards every device and the record hold the same content, every stroke that was added
/// and never removed is there, no removed stroke is back, no text stands twice, and nothing is
/// sent any more.
@Suite
struct SyncEnginePropertyTests {
    private static let pages = 0..<3
    private static let pauses: [SyncPauseReason] = [.signedOut, .iCloudOff, .noNetwork, .storageFull, .switchedOff]

    @Test(arguments: 0..<40)
    func devicesConverge(seed: Int) async throws {
        var random = SyncGenerator(state: UInt64(seed) &* 7919 &+ 1)
        let cloud = FakeCloud()
        let clock = SyncTestClock()
        var scenario = Scenario()

        let devices = [
            await SyncDevice(cloud: cloud, clock: clock),
            await SyncDevice(cloud: cloud, clock: clock),
            await SyncDevice(cloud: cloud, clock: clock),
        ]
        await devices[0].createEntry { $0.setNote("t0") }
        await devices[0].editDrawing(page: 0, adding: [0])
        scenario.added[0] = 0
        await devices[0].sync()
        for device in devices.dropFirst() {
            await device.createEntry()
            await device.sync()
        }
        var accounts = ["A", "A", "A"]
        var paused: [SyncPauseReason?] = [nil, nil, nil]
        // Devices whose last send was not confirmed. Such a device fetches before any other
        // device acts, as an app does when it starts again: a device cannot tell a stroke that
        // never reached iCloud from one that another device removed before it fetched (a limit
        // of ADR 0025, "The engine").
        var unconfirmed: Set<Int> = []

        for _ in 0..<50 {
            let index = Int.random(in: 0..<devices.count, using: &random)
            let device = devices[index]
            let operation = Int.random(in: 0..<14, using: &random)
            scenario.log.append("d\(index) op\(operation)")
            for other in unconfirmed.sorted() where other != index || [10, 11].contains(operation) {
                await devices[other].restart()
                await devices[other].fetch()
                unconfirmed.remove(other)
            }
            switch operation {
            case 0, 1:
                await scenario.editNote(on: device, using: &random)
            case 2, 3:
                let page = Int.random(in: Self.pages, using: &random)
                let number = scenario.newStroke(onPage: page)
                scenario.log.append("added \(number)")
                await device.editDrawing(page: page, adding: [number])
            case 4:
                let page = Int.random(in: Self.pages, using: &random)
                if let number = await device.entry()?.strokeNumbers(page: page).randomElement(using: &random) {
                    scenario.removed.insert(number)
                    scenario.log.append("removed \(number)")
                    await device.editDrawing(page: page, removing: [number])
                }
            case 5:
                await device.edit { $0.settings.groupsBuildSteps = [nil, true, false].randomElement(using: &random)! }
            case 6, 7:
                await device.fetch()
            case 8, 9:
                let drops = Int.random(in: 0..<5, using: &random) == 0
                if drops, paused[index] == nil, accounts[index] == "A" {
                    scenario.log.append("drops confirmations")
                    unconfirmed.insert(index)
                }
                await device.send(dropsConfirmations: drops)
            case 10:
                if let reason = paused[index] {
                    paused[index] = nil
                    await Self.resume(device, from: reason, account: accounts[index])
                } else {
                    let reason = Self.pauses.randomElement(using: &random)!
                    paused[index] = reason
                    await Self.pause(device, for: reason, account: accounts[index])
                }
            case 11:
                guard paused[index] == nil else { break }
                accounts[index] = accounts[index] == "A" ? "B" : "A"
                await device.setStatus(.available(accountID: accounts[index]))
            case 12:
                await device.restart()
            default:
                let point = [SyncEngine.Checkpoint.applyNoted, .entryWritten, .committed].randomElement(using: &random)!
                device.crashes.crash(at: point)
                await device.fetch()
                await device.send()
                device.crashes.disarm()
                if device.crashes.didCrash {
                    scenario.crashes += 1
                    scenario.log.append("crashed")
                    await device.restart()
                }
            }
        }

        // Every device back online with the first account, then deliveries until nothing moves.
        for (index, device) in devices.enumerated() {
            if let reason = paused[index] {
                await Self.resume(device, from: reason, account: accounts[index])
            }
            if accounts[index] != "A" {
                await device.setStatus(.available(accountID: "A"))
            }
        }
        var saves = -1
        for _ in 0..<20 where saves != (await cloud.saveCount) {
            saves = await cloud.saveCount
            for device in devices {
                await device.fetch()
                await device.send()
            }
        }
        for device in devices {
            await device.fetch()
        }
        for device in devices {
            await device.send()
            await device.fetch()
        }
        #expect(await cloud.saveCount == saves, "devices still send after they settled")

        let records = await cloud.decodedRecords()
        try #require(records.count == 1)
        let record = records[0]
        for (index, device) in devices.enumerated() {
            let deck = try #require(await device.deck())
            #expect(deck.notes == record.content.notes, "notes of device \(index)")
            #expect(deck.drawings == record.content.drawings, "drawings of device \(index)")
            #expect(deck.groupsBuildSteps == record.content.groupsBuildSteps, "settings of device \(index)")
        }
        for (number, page) in scenario.added {
            let isThere = record.content.drawings?[page]?.slideStrokes.contains { $0.identity == SyncSample.stroke(number).identity } ?? false
            #expect(isThere == !scenario.removed.contains(number), "stroke \(number)\n\(scenario.log.joined(separator: "\n"))")
        }
        for (page, notes) in record.content.notes {
            let parts = String(decoding: notes.text, as: UTF8.self).split(separator: "|")
            #expect(Set(parts).count == parts.count, "a text stands twice on page \(page)")
        }
    }

    private static func pause(_ device: SyncDevice, for reason: SyncPauseReason, account: String) async {
        if reason == .switchedOff {
            await device.setEnabled(false)
        } else {
            await device.setStatus(.paused(reason, accountID: [.noNetwork, .storageFull].contains(reason) ? account : nil))
        }
    }

    private static func resume(_ device: SyncDevice, from reason: SyncPauseReason, account: String) async {
        if reason == .switchedOff {
            await device.setEnabled(true)
        } else {
            await device.setStatus(.available(accountID: account))
        }
    }

    /// What the scenario did, to check the result.
    private struct Scenario {
        /// Each stroke number with its page.
        var added: [Int: Int] = [:]
        var removed: Set<Int> = []
        var crashes = 0
        var log: [String] = []
        private var nextNumber = 1
        private var nextText = 1

        mutating func newStroke(onPage page: Int) -> Int {
            defer { nextNumber += 1 }
            added[nextNumber] = page
            return nextNumber
        }

        /// A new text, more text, or none.
        mutating func editNote(on device: SyncDevice, using random: inout SyncGenerator) async {
            let page = Int.random(in: SyncEnginePropertyTests.pages, using: &random)
            let token = "t\(nextText)"
            nextText += 1
            let current = await device.entry()?.note(page: page) ?? ""
            let text = switch Int.random(in: 0..<3, using: &random) {
            case 0: token
            case 1: current.isEmpty ? token : current + "|" + token
            default: ""
            }
            await device.setNote(text, page: page)
        }
    }
}
