import Foundation
import Observation

/// Why notes or drawings cannot be written to disk (NOTES-16).
public enum CompanionSaveProblem: Sendable, Equatable, CaseIterable {
    /// No space left: the app saves by itself once the user frees some.
    case storageFull
    /// Anything else, which the user can only get around with an export.
    case cannotWrite

    init(_ error: any Error) {
        self = Self.isOutOfSpace(error as NSError) ? .storageFull : .cannotWrite
    }

    /// Foundation reports most cases as its own error; some only carry the POSIX one underneath.
    private static func isOutOfSpace(_ error: NSError) -> Bool {
        switch (error.domain, error.code) {
        case (NSCocoaErrorDomain, CocoaError.fileWriteOutOfSpace.rawValue),
             (NSPOSIXErrorDomain, Int(ENOSPC)), (NSPOSIXErrorDomain, Int(EDQUOT)):
            true
        default:
            (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isOutOfSpace) ?? false
        }
    }
}

/// The notice that changes cannot be saved (NOTES-16): shown from the first failed retry until the
/// user closes it or everything is on disk. Until then each cause shows only once, as each has its
/// own remedy.
@MainActor
@Observable
public final class SaveProblemNotice {
    /// What to show now; `nil` shows nothing.
    public private(set) var shown: CompanionSaveProblem?
    private var acknowledged: Set<CompanionSaveProblem> = []

    public init() {}

    /// Follows the store until its stream ends.
    public func follow(_ store: CompanionStore) async {
        for await problem in await store.saveProblems() {
            update(problem)
        }
    }

    /// The user closed the notice.
    public func acknowledge() {
        if let shown { acknowledged.insert(shown) }
        shown = nil
    }

    func update(_ problem: CompanionSaveProblem?) {
        guard let problem else {
            acknowledged = []
            shown = nil
            return
        }
        shown = acknowledged.contains(problem) ? nil : problem
    }
}
