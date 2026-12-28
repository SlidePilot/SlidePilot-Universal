/// One action that runs after a wait, unless it is cancelled or replaced by a newer one first.
/// Releasing it cancels the action, so a wait never outlives its owner.
///
/// For a single pending action, like a timeout or a check that is due later. A wait that is a
/// step of a longer task (a retry, a rate limit, a debounce in a view's `task`) stays a
/// `Task.sleep` there: it already ends with that task.
@MainActor
public final class DelayedAction {
    /// When the action is due; `nil` while none is pending, also while it runs.
    public private(set) var deadline: ContinuousClock.Instant?
    private var task: Task<Void, Never>?

    public nonisolated init() {}

    isolated deinit {
        task?.cancel()
    }

    /// Runs `action` after `delay`, instead of the pending one. The wait starts when the main
    /// actor is free, so work that is queued already gets the whole delay.
    public func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) {
        start(deadline: .now + delay, action) { try? await Task.sleep(for: delay) }
    }

    /// Runs `action` at `deadline`, or soon if that has passed, instead of the pending one.
    public func schedule(at deadline: ContinuousClock.Instant, _ action: @escaping @MainActor () -> Void) {
        start(deadline: deadline, action) { try? await Task.sleep(until: deadline, clock: .continuous) }
    }

    private func start(
        deadline: ContinuousClock.Instant,
        _ action: @escaping @MainActor () -> Void,
        wait: @escaping @MainActor () async -> Void
    ) {
        task?.cancel()
        self.deadline = deadline
        task = Task { [weak self] in
            await wait()
            // Cancelled also after the wait ended, but before this ran on the main actor.
            guard !Task.isCancelled, let self else { return }
            self.deadline = nil
            task = nil
            action()
        }
    }

    public func cancel() {
        task?.cancel()
        task = nil
        deadline = nil
    }
}
