import Foundation
@testable import SlidePilotCore

/// Readable access to the synced settings of a deck, for the tests. The code under test names no
/// setting; these helpers only spare the tests the canonical form.
extension SyncedDeck {
    init(
        notesMode: NotesMode? = nil, notesPosition: NotesPosition? = nil, groupsBuildSteps: Bool? = nil,
        timerMode: TimeMode? = nil, timerDuration: Int? = nil, timerEndTime: Date? = nil,
        notes: [Int: SyncedPageNotes] = [:], drawings: [Int: SyncedPageDrawing]? = [:], lastOpened: SyncTimestamp
    ) {
        var settings = DocumentSettings()
        settings.notesMode = notesMode
        settings.notesPosition = notesPosition
        settings.groupsBuildSteps = groupsBuildSteps
        settings.timerMode = timerMode
        settings.timerDuration = timerDuration
        settings.timerEndTime = timerEndTime
        self.init(settings: settings.syncedValues()!, notes: notes, drawings: drawings, lastOpened: lastOpened)
    }

    var documentSettings: DocumentSettings { DocumentSettings(canonicalValues: settings) }
    var notesMode: NotesMode? { documentSettings.notesMode }
    var notesPosition: NotesPosition? { documentSettings.notesPosition }
    var groupsBuildSteps: Bool? { documentSettings.groupsBuildSteps }
    var timerMode: TimeMode? { documentSettings.timerMode }
    var timerDuration: Int? { documentSettings.timerDuration }
    var timerEndTime: Date? { documentSettings.timerEndTime }
}

extension SyncChangeDates {
    var notesMode: SyncTimestamp? {
        get { settings["notesMode"] }
        set { settings["notesMode"] = newValue }
    }

    var notesPosition: SyncTimestamp? {
        get { settings["notesPosition"] }
        set { settings["notesPosition"] = newValue }
    }

    var groupsBuildSteps: SyncTimestamp? {
        get { settings["groupsBuildSteps"] }
        set { settings["groupsBuildSteps"] = newValue }
    }

    var timerMode: SyncTimestamp? {
        get { settings["timerMode"] }
        set { settings["timerMode"] = newValue }
    }

    var timerDuration: SyncTimestamp? {
        get { settings["timerDuration"] }
        set { settings["timerDuration"] = newValue }
    }

    var timerEndTime: SyncTimestamp? {
        get { settings["timerEndTime"] }
        set { settings["timerEndTime"] = newValue }
    }
}
