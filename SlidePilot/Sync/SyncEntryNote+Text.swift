import SlidePilotCore
import SwiftUI

extension SyncEntryNote {
    /// What is the case and, where the user can end it, what helps (SYNC-08); as short as
    /// possible.
    var text: LocalizedStringResource {
        switch self {
        case .otherAccount:
            "Belongs to another iCloud account."
        case .otherAccountNeedsUpdate:
            "Belongs to another iCloud account. Update SlidePilot to sync it."
        case .otherAccountUnsupportedData:
            "Belongs to another iCloud account. Can’t be synced."
        case .waitingForAnswer:
            "Waits for your answer. SlidePilot asks when you open the PDF."
        case .waitingForAnswerPDFNotFound:
            "Waits for your answer. SlidePilot asks once you open the PDF again."
        case .needsUpdate:
            "A newer version of SlidePilot saved it. Update SlidePilot on this device."
        case .damagedRecord:
            "Its copy in iCloud can’t be read. Choose Sync as New Copy."
        case .notesNotJoined(let page?):
            "The notes of page \(page + 1) differ on two devices and can’t be combined. Make them the same on both."
        case .notesNotJoined(nil):
            "The notes of a page differ on two devices and can’t be combined. Make them the same on both."
        case .unsupportedData:
            "Holds data that SlidePilot can’t sync. It stays on this device only."
        case .notEncodable:
            "Can’t be synced yet. Change it or update SlidePilot."
        case .notUploadedYet:
            "Couldn’t be uploaded to iCloud yet. SlidePilot keeps trying."
        }
    }
}
