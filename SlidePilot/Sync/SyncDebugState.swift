#if DEBUG
import Foundation
// The memberwise initializer of SyncStatus is internal to Core: only Debug builds, which are
// compiled for testing, can make one. Nothing of this file is in a Release build.
@testable import SlidePilotCore

/// Every state of the sync UI without iCloud (SYNC-03, SYNC-08), for checking and screenshots:
/// chosen in the Debug menu on the Mac (`SyncDebugCommands`) or with
/// `-SlidePilotSyncDebugState <name>` on iPad and iPhone. A fixed state replaces the engine's
/// status until Live is chosen again; the engine keeps running meanwhile.
enum SyncDebugState: String, CaseIterable, Identifiable {
    case live
    case upToDate, syncing, retrying
    case signedOut, accountNeedsConfirmation, restricted, noNetwork, storageFull, removedFromICloud, needsNewerVersion
    case couldNotStart, notInFreeDownload, notInThisBuild
    case takeOverLine, otherAccountLine, notSyncedLine
    case heldLaterVersion, heldDamaged, heldNotesNotJoined, heldNotEncodable
    case entryNotes, accountQuestion
    /// The tallest the section gets: paused with Turn On Again, the take-over line and button,
    /// the count line and every held deletion.
    case longest

    var id: Self { self }

    /// The menu's name; not localized, as nothing of this reaches a user.
    var title: String {
        switch self {
        case .live: "Live (engine)"
        case .upToDate: "Up to Date"
        case .syncing: "Syncing"
        case .retrying: "Retrying"
        case .signedOut: "Paused: Signed Out"
        case .accountNeedsConfirmation: "Paused: Account Needs Confirmation"
        case .restricted: "Paused: Restricted"
        case .noNetwork: "Paused: No Network"
        case .storageFull: "Paused: Storage Full"
        case .removedFromICloud: "Paused: Removed from iCloud"
        case .needsNewerVersion: "Paused: Needs Newer Version"
        case .couldNotStart: "Couldn’t Start"
        case .notInFreeDownload: "Not in Free Download"
        case .notInThisBuild: "Not in This Build"
        case .takeOverLine: "Other Account, Takeable"
        case .otherAccountLine: "Other Account, Not Takeable"
        case .notSyncedLine: "Documents Not Synced"
        case .heldLaterVersion: "Held Deletions: Later Version"
        case .heldDamaged: "Held Deletions: Damaged"
        case .heldNotesNotJoined: "Held Deletions: Notes Not Joined"
        case .heldNotEncodable: "Held Deletions: Not Encodable"
        case .entryNotes: "Every Entry Note"
        case .accountQuestion: "Account Question"
        case .longest: "Longest"
        }
    }

    /// The state named by `-SlidePilotSyncDebugState`, if any.
    static var launchArgument: Self? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-SlidePilotSyncDebugState"), arguments.indices.contains(index + 1) else {
            return nil
        }
        return Self(rawValue: arguments[index + 1])
    }

    /// The override for the listed entries; `nil` for Live.
    func override(entries: [StoredDataItem]) -> SyncDebugOverride? {
        let ids = entries.map(\.id)
        var status = SyncStatus(state: .upToDate, otherAccountEntryCount: 0, heldEntryCount: 0, waitingEntryCount: 0)
        status.accountID = "debug-fixed"
        status.canTakeOver = true
        var availability: SyncSettingsAvailability?
        var showsNoteSamples = false

        func mark(_ exception: SyncEntryException, _ entryIDs: ArraySlice<UUID>) {
            for id in entryIDs { status.exceptions[id] = exception }
            if exception == .otherAccount {
                status.takeableEntryIDs.formUnion(entryIDs)
                status.otherAccountEntryIDs.formUnion(entryIDs)
            }
            if case .otherAccountCannotSync = exception { status.otherAccountEntryIDs.formUnion(entryIDs) }
            if exception == .damagedRecord { status.newCopyEntryIDs.formUnion(entryIDs) }
        }

        switch self {
        case .live: return nil
        case .upToDate: break
        case .syncing: status.state = .syncing
        case .retrying: status.state = .notResponding
        case .signedOut: status.state = .paused(.signedOut)
        case .accountNeedsConfirmation: status.state = .paused(.accountNeedsConfirmation)
        case .restricted: status.state = .paused(.restricted)
        case .noNetwork: status.state = .paused(.noNetwork)
        case .storageFull: status.state = .paused(.storageFull)
        case .removedFromICloud: status.state = .paused(.removedFromICloud)
        case .needsNewerVersion: status.state = .paused(.needsNewerVersion)
        case .couldNotStart: availability = .couldNotStart
        case .notInFreeDownload: availability = .notInFreeDownload
        case .notInThisBuild: availability = .notInThisBuild
        case .takeOverLine:
            // The takeable ones, and one the account can't take, as the count line next to it.
            mark(.otherAccount, ids.prefix(2))
            mark(.otherAccountCannotSync(.unsupportedData), ids.dropFirst(2).prefix(1))
        case .otherAccountLine: mark(.otherAccountCannotSync(.laterAppVersion), ids[...])
        case .notSyncedLine:
            mark(.damagedRecord, ids.prefix(1))
            mark(.recordOfLaterVersion, ids.dropFirst(1))
        case .heldLaterVersion: status.heldDeletions = [.recordOfLaterVersion: 2]
        case .heldDamaged: status.heldDeletions = [.damagedRecord: 1]
        case .heldNotesNotJoined: status.heldDeletions = [.notesNotJoined: 3]
        case .heldNotEncodable: status.heldDeletions = [.notEncodable: 1]
        case .entryNotes:
            // The listed entries get the notes with an action, the samples below show them all.
            mark(.otherAccount, ids.prefix(1))
            mark(.damagedRecord, ids.dropFirst(1).prefix(1))
            mark(.notesNotJoined(page: 2), ids.dropFirst(2))
            showsNoteSamples = true
        case .accountQuestion:
            mark(.otherAccount, ids[...])
            status.otherAccountQuestionCount = max(ids.count, 1)
        case .longest:
            status.state = .paused(.removedFromICloud)
            mark(.otherAccount, ids.prefix(1))
            mark(.recordOfLaterVersion, ids.dropFirst(1))
            status.heldDeletions = [.recordOfLaterVersion: 2, .damagedRecord: 1, .notesNotJoined: 1, .notEncodable: 1]
        }
        status.otherAccountEntryCount = status.otherAccountEntryIDs.count
        status.heldEntryCount = status.exceptions.count - status.otherAccountEntryCount
        // A fixed status shows as in a build that syncs, also in the Mac test build.
        return SyncDebugOverride(
            state: self, status: availability == nil ? status : nil, availability: availability ?? .available,
            showsNoteSamples: showsNoteSamples
        )
    }
}

/// What a fixed debug state replaces in `SyncService`.
struct SyncDebugOverride: Equatable {
    let state: SyncDebugState
    /// `nil`: the engine's status stays.
    let status: SyncStatus?
    let availability: SyncSettingsAvailability?
    /// The sample rows of every note below Stored Document Data (`StoredDataNoteSamples`).
    let showsNoteSamples: Bool
}

extension SyncService {
    /// Puts the sync UI into `state`, with the entries listed now.
    /// The pick made last wins, also when an earlier one's store read finishes later.
    func applyDebugState(_ state: SyncDebugState) async {
        SyncDebugLaunch.request += 1
        let request = SyncDebugLaunch.request
        let entries = await CompanionStore.app?.storedData() ?? []
        guard request == SyncDebugLaunch.request else { return }
        debugOverride = state.override(entries: entries)
    }

    /// Applies `-SlidePilotSyncDebugState` once per launch, after the seconds of
    /// `-SlidePilotSyncDebugStateDelay` if given: so a state can arrive while a document or a
    /// sheet is open. Not tied to the caller's task, which ends when a document opens.
    func applyDebugLaunchArgument() {
        guard !SyncDebugLaunch.isApplied, let state = SyncDebugState.launchArgument else { return }
        SyncDebugLaunch.isApplied = true
        let delay = UserDefaults.standard.double(forKey: "SlidePilotSyncDebugStateDelay")
        Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            await applyDebugState(state)
        }
    }
}

@MainActor
private enum SyncDebugLaunch {
    static var isApplied = false
    static var request = 0
}
#endif
