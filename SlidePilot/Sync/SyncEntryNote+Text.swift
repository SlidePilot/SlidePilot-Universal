import SlidePilotCore
import SwiftUI

extension SyncEntryNote {
    /// What is the case and what helps (SYNC-08). The data on this device is safe in every case;
    /// the iCloud section says so, not each row.
    var text: LocalizedStringResource {
        switch self {
        case .otherAccount:
            "Belongs to another iCloud account. Sync with This Account syncs it here."
        case .otherAccountNeedsUpdate:
            "Belongs to another iCloud account and needs a newer version of SlidePilot. Update SlidePilot on this device."
        case .otherAccountUnsupportedData:
            "Belongs to another iCloud account and holds data that SlidePilot can’t sync. It stays on this device only."
        case .waitingForAnswer:
            "Waits for your answer. SlidePilot asks when you open the PDF."
        case .waitingForAnswerPDFNotFound:
            "Waits for your answer. SlidePilot asks once you open the PDF again."
        case .needsUpdate:
            "A newer version of SlidePilot saved it. Update SlidePilot on this device."
        case .damagedRecord:
            "Its copy in iCloud can’t be read, so SlidePilot leaves it as it is. Choose Sync as New Copy to sync this device’s data again."
        case .notesNotJoined(let page?):
            "The notes of page \(page + 1) changed here and on another device and can’t be combined. It syncs again once they’re the same on both."
        case .notesNotJoined(nil):
            "The notes of a page changed here and on another device and can’t be combined. It syncs again once they’re the same on both."
        case .unsupportedData:
            "Holds data that SlidePilot can’t sync. It stays on this device only."
        case .notEncodable:
            "SlidePilot couldn’t prepare it for iCloud. It syncs once it changes here or on another device, or after an update of SlidePilot."
        case .notUploadedYet:
            "Couldn’t be uploaded to iCloud yet. SlidePilot keeps trying."
        }
    }
}
