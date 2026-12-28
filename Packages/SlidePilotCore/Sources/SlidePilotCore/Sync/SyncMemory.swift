import Foundation

/// A link in the sync state: a record name in an iCloud account.
struct SyncLinkRef: Hashable, Sendable {
    var account: String
    var name: String
}

/// What the engine knows in memory, as one value: its accounts with their links, the entries
/// without one, and the transport's last news. The rules that only read it live here and in
/// `SyncMemory+Entries.swift` and `SyncMemory+Status.swift`; they need no transport and no files,
/// so tests can ask them directly. `SyncEngine` changes it, one step after another.
struct SyncMemory: Sendable {
    /// An entry as a record holds it, or why it cannot sync.
    enum EntryDeck {
        case deck(SyncedDeck)
        case blocked(SyncEntryBlock)
    }

    /// An entry without a link whose decision is to ask about a record (SYNC-04).
    struct Waiting: Sendable, Equatable {
        var recordName: String
        var fileName: String
        var joinsData: Bool
        /// An open document holds the entry: only then is the user asked.
        var isOpen: Bool
        var hasContent: Bool
    }

    /// Which account an entry belongs to (ADR 0025, "Account changes").
    enum EntryAccount: Equatable {
        /// Also when it is stamped too: the link wins until the release (`reconcile`).
        case linked(SyncLinkRef)
        /// Released for that account by a takeover, or for an unknown one (`unknownAccount`).
        case stamped(String)
        case noAccount
    }

    /// The stamp of an entry linked in an account folder whose account file cannot be read: no
    /// account is ever this one (account IDs are hashes), so it is decided nowhere until that
    /// account's links are loaded again or the user takes it over.
    static let unknownAccount = ""

    // MARK: - State

    var accounts: [String: SyncAccountState] = [:]
    /// `nil` until the transport's first status: the engine shows that it is syncing (the launch).
    var transportStatus: SyncTransportStatus?
    var transportHealth = SyncTransportHealth.fine
    /// Records whose save keeps failing, by account (`SyncTransportEvent.recordsFailing`).
    var failingRecords: [String: Set<String>] = [:]
    var isEnabled: Bool
    var carriesDrawings: Bool
    /// Fingerprints of entries without a link: from `pdfDidOpen`, from an ended link, or from the
    /// `FingerprintSource`, which is asked at most once per entry and run. The full ones are kept
    /// in the sync state for later runs (`SyncStateStore.saveUnlinkedPDFs` drops those of names
    /// only), and one of names only never replaces a full one (`noteUnlinked`).
    var unlinkedPDFs: [UUID: SyncPDF] = [:]
    /// The account a takeover released an entry for (SYNC-08), stored with `unlinkedPDFs`: written
    /// before the link is released, and gone once the entry has a link. Such an entry is decided
    /// only in that account and counts as an entry of another account everywhere else, exactly
    /// as a linked one. While the entry still has its old link, the link wins.
    var released: [UUID: String] = [:]
    /// The file of `unlinkedPDFs` and `released` is of a later version: never written, sync paused.
    var isUnlinkedStateOfLaterVersion = false
    /// Entries that can only be decided with their fingerprint, which is not known: `pdfReader`
    /// reads them one after another. The first is the one being read; until none is left the
    /// status is never Up to Date.
    var unreadPDFs = SyncMarks<UUID>()
    /// Entries without a link that wait for an answer (SYNC-04).
    var waiting: [UUID: Waiting] = [:]
    /// Record names known in this run to hold a deletion mark: never the name of a new record.
    var markedNames: Set<SyncLinkRef> = []
    var held: [SyncLinkRef: SyncHoldReason] = [:]
    /// Entries that could not be decided as entries without a link when last read (`isTakeable`).
    var notTakeable: Set<UUID> = []
    /// Per account, whether a fetch finished since sync last became able to run in this process,
    /// and whether one is under way (from its first change until it finished). Entries without a
    /// link are decided only when one finished and none runs: the record list of an earlier run,
    /// of the time before a pause, or a partial one could turn an ambiguous match into a wrong
    /// single one. Not stored: records other devices created meanwhile arrive first.
    var fetches: [String: (hasFinished: Bool, isRunning: Bool)] = [:]
    /// State that could not be written yet: kept in memory and tried again at every step, and until
    /// then the status is never Up to Date.
    var hasUnstoredState = false

    init(isEnabled: Bool, carriesDrawings: Bool) {
        self.isEnabled = isEnabled
        self.carriesDrawings = carriesDrawings
    }

    // MARK: - Accounts

    var currentAccountID: String? { transportStatus?.accountID }

    var isActive: Bool {
        guard isEnabled, case .available(let id)? = transportStatus, !hasLaterVersionState else { return false }
        return accounts[id]?.isFromLaterVersion == false && accounts[id]?.isRemovedFromICloud == false
    }

    /// A sync state file on this device of a later app version (an account, a link, or the stamps
    /// of entries without a link) pauses sync as a whole: this version cannot read it, so it
    /// cannot know which entries belong to which account, and nothing is decided, sent or asked
    /// (SYNC-08).
    var hasLaterVersionState: Bool {
        isUnlinkedStateOfLaterVersion
            || accounts.values.contains { $0.isFromLaterVersion || !$0.laterVersionFiles.isEmpty }
    }

    /// The account in which entries without a link may be decided now: sync on, a fetch finished
    /// since sync last became able to run in this process, and no fetch under way.
    func decidingAccount() -> String? {
        guard isActive, let accountID = currentAccountID, let fetch = fetches[accountID], fetch.hasFinished, !fetch.isRunning
        else { return nil }
        return accountID
    }

    // MARK: - Links and entries

    func link(_ ref: SyncLinkRef) -> SyncLink? { accounts[ref.account]?.links[ref.name] }

    func refs(inAccount accountID: String?) -> [SyncLinkRef] {
        guard let accountID, let account = accounts[accountID], !account.isFromLaterVersion else { return [] }
        return account.links.byName.keys.sorted().map { SyncLinkRef(account: accountID, name: $0) }
    }

    /// The link of an entry, in whichever account it is.
    func ref(ofEntry id: UUID) -> SyncLinkRef? {
        for (accountID, account) in accounts where !account.isFromLaterVersion {
            if let name = account.links.names(ofEntry: id).min() {
                return SyncLinkRef(account: accountID, name: name)
            }
        }
        return nil
    }

    func account(of id: UUID) -> EntryAccount {
        if let ref = ref(ofEntry: id) { return .linked(ref) }
        return released[id].map(EntryAccount.stamped) ?? .noAccount
    }

    /// Whether the entry is one without a link that may be decided in `accountID`.
    func mayDecide(_ id: UUID, in accountID: String?) -> Bool {
        switch account(of: id) {
        case .linked: false
        case .stamped(let stamp): stamp == accountID
        case .noAccount: true
        }
    }

    /// Links of the accounts other than `accountID` that this version can read, with or without an
    /// entry.
    func otherAccountRefs(than accountID: String) -> [SyncLinkRef] {
        accounts.keys.sorted().filter { $0 != accountID }.flatMap { refs(inAccount: $0) }
    }

    /// Entries without a link that a takeover released for an account other than `accountID`.
    func releasedEntries(otherThan accountID: String) -> [UUID] {
        released.keys.filter { if case .stamped(let stamp) = account(of: $0) { stamp != accountID } else { false } }.sorted()
    }

    /// The entry as a record holds it, unless it is of a later companion version or holds data a
    /// record cannot hold.
    func deck(of target: SyncTarget) -> EntryDeck {
        if target.isReadOnly { return .blocked(.laterAppVersion) }
        if let deck = SyncedDeck(target.entry, includingDrawings: carriesDrawings) { return .deck(deck) }
        // A later version wrote the entry, or its notes in a format this one does not sync.
        return .blocked(target.entry.notes.map { $0.format != .rtf } == true ? .laterAppVersion : .unsupportedData)
    }

    /// Notes for `isTakeable` whether the entry could be decided as an entry without a link: it
    /// exists for sync (`deck` is not `nil`) and is not blocked.
    mutating func noteTakeable(_ id: UUID, _ deck: EntryDeck?) {
        if case .deck? = deck {
            notTakeable.remove(id)
        } else {
            notTakeable.insert(id)
        }
    }

    /// Whether an entry could be decided as an entry without a link (SYNC-08): it exists for sync,
    /// is not of a later companion version, and holds only data a record can hold. The one rule
    /// for what the status offers and what a takeover or Sync as New Copy does: both read it, an
    /// action after `refreshTakeable`. Noted by every reconcile and decision of the entry.
    func isTakeable(_ id: UUID) -> Bool { !notTakeable.contains(id) }

    /// The entry of a link that Sync as New Copy releases (SYNC-08): its record is damaged, it
    /// waits for no deletion mark, and it could be decided anew. The one rule for the status and
    /// the action.
    func newCopyEntry(of ref: SyncLinkRef) -> UUID? {
        guard held[ref] == .unreadableRecord(isLaterVersion: false), let link = link(ref), let id = link.entryID,
              link.due != .deletionMark, isTakeable(id)
        else { return nil }
        return id
    }
}
