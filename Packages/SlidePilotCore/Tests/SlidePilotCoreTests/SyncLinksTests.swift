import Foundation
import Testing
@testable import SlidePilotCore

/// The index from an entry to its links (`SyncLinks`) always says what a scan of the links says.
@Suite
struct SyncLinksTests {
    @Test(arguments: 1...20)
    func theIndexMatchesAScanAfterAnyChanges(seed: UInt64) {
        var generator = SyncGenerator(state: seed)
        let names = (0..<12).map { "record \($0)" }
        let entries = (0..<6).map { _ in UUID() }
        var links = SyncLinks()
        for _ in 0..<300 {
            let name = names.randomElement(using: &generator)!
            switch Int.random(in: 0..<5, using: &generator) {
            case 0: links[name] = nil
            case 1: links[name]?.unlink()
            case 2: links[name]?.entryID = entries.randomElement(using: &generator)!
            case 3: links[name] = SyncLink(name: name)
            // Often an entry that has a link already, as in state just loaded.
            default: links[name] = SyncLink(name: name, entryID: entries.randomElement(using: &generator)!)
            }
            for id in entries {
                #expect(links.names(ofEntry: id) == Set(links.byName.filter { $0.value.entryID == id }.keys))
            }
        }
    }

    @Test func anEntryWithTwoLinksKeepsTheOther() {
        let id = UUID()
        var links = SyncLinks()
        links["a"] = SyncLink(name: "a", entryID: id)
        links["b"] = SyncLink(name: "b", entryID: id)
        links["a"]?.unlink()
        #expect(links.names(ofEntry: id) == ["b"])
        links["b"] = nil
        #expect(links.names(ofEntry: id).isEmpty)
    }
}
