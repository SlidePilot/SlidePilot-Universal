import Foundation

/// Tells after a crash whether an apply reached the entry, by the units it changes.
enum SyncApplyCheck {
    enum State: Equatable {
        case applied
        case notApplied
        /// Some units have neither value: the entry changed after the apply.
        case unknown
    }

    static func state(of content: SyncedDeck, expected: SyncedDeck, applied: SyncedDeck) -> State {
        let units = changedUnits(expected, applied)
        if units.allSatisfy({ !$0.differs(content, applied) }) { return .applied }
        if units.allSatisfy({ !$0.differs(content, expected) }) { return .notApplied }
        return .unknown
    }

    private enum Unit {
        case lastOpened
        case setting(String)
        case notes(Int)
        case drawing(Int)

        func differs(_ first: SyncedDeck, _ second: SyncedDeck) -> Bool {
            switch self {
            case .setting(let key): first.settings[key] != second.settings[key]
            case .lastOpened: first.lastOpened != second.lastOpened
            case .notes(let page): first.notes[page] != second.notes[page]
            case .drawing(let page): first.drawings?[page] != second.drawings?[page]
            }
        }
    }

    private static func changedUnits(_ expected: SyncedDeck, _ applied: SyncedDeck) -> [Unit] {
        var units: [Unit] = [.lastOpened]
        units += Set(expected.settings.keys).union(applied.settings.keys).sorted().map(Unit.setting)
        units += Set(expected.notes.keys).union(applied.notes.keys).sorted().map(Unit.notes)
        if let new = applied.drawings, let old = expected.drawings {
            units += Set(old.keys).union(new.keys).sorted().map(Unit.drawing)
        }
        return units.filter { $0.differs(expected, applied) }
    }
}
