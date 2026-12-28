import Foundation

extension CloudSyncTransport {
    public struct Options: Sendable {
        /// The waits before trying again after a failure, one after another; the last one repeats.
        /// The first again once every kind that failed (account check, fetch, send) worked and no
        /// record waits for a retry. Also tried when the app becomes active, at most once per
        /// `activationFetchInterval`; an activation never starts the waits over.
        public var retryDelays: [Duration]
        /// How long a full iCloud storage waits before the transport tries again (also when the
        /// app becomes active, as for `retryDelays`).
        public var storageRetryDelay: Duration
        /// After this long without a success since the first failure, a failure is shown.
        public var hintDelay: Duration
        /// The account check counts as failed when it does not answer within this time.
        public var accountCheckLimit: Duration
        /// A fetch counts as failed when its session reports nothing for this long. CKSyncEngine
        /// reports nothing while one page downloads, and a page's size is not known before, so the
        /// limit doubles with each fetch that timed out in a row, across sessions, until one
        /// works (up to 8 times): a large record still arrives on a slow line, after some tries.
        public var fetchLimit: Duration
        /// A send counts as failed when its session reports nothing for this long. CKSyncEngine
        /// reports nothing while a batch uploads, so a batch larger than `sendLimit` allows at
        /// `minimumBytesPerSecond` gets the time it needs at that speed.
        public var sendLimit: Duration
        /// The slowest line the time limits allow for: 8000 bytes per second (64 kbit/s).
        public var minimumBytesPerSecond: Int
        /// At most this many records per sent batch, and at most about this many payload bytes:
        /// small enough that a slow uplink sends a batch within `sendLimit` (4 MiB in 10 min
        /// needs about 0.06 Mbit/s). A larger record goes alone.
        public var batchLimit: Int
        public var batchBytes: Int
        /// The app becoming active fetches, or retries what failed, unless a fetch or retry started
        /// less than this long ago.
        public var activationFetchInterval: Duration
        /// Without pushes (their registration failed), the app fetches this often while active.
        public var pushFallbackInterval: Duration
        /// How long an account CloudKit confirmed for a batch counts for the check before it goes
        /// out, unless an account change was signalled meanwhile (`confirmAccount`).
        public var accountConfirmationReuse: Duration
        public var sleep: @Sendable (Duration) async throws -> Void
        public var now: @Sendable () -> ContinuousClock.Instant

        public init(
            retryDelays: [Duration] = [.seconds(15), .seconds(30), .seconds(60), .seconds(120), .seconds(300), .seconds(600)],
            storageRetryDelay: Duration = .seconds(600),
            hintDelay: Duration = .seconds(60),
            accountCheckLimit: Duration = .seconds(30),
            fetchLimit: Duration = .seconds(120),
            sendLimit: Duration = .seconds(600),
            minimumBytesPerSecond: Int = 8_000,
            batchLimit: Int = 100, batchBytes: Int = 4 << 20,
            activationFetchInterval: Duration = .seconds(30),
            pushFallbackInterval: Duration = .seconds(300),
            accountConfirmationReuse: Duration = .seconds(5),
            sleep: (@Sendable (Duration) async throws -> Void)? = nil,
            now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
        ) {
            self.retryDelays = retryDelays.isEmpty ? [.seconds(600)] : retryDelays
            self.storageRetryDelay = storageRetryDelay
            self.hintDelay = hintDelay
            self.accountCheckLimit = accountCheckLimit
            self.fetchLimit = fetchLimit
            self.sendLimit = sendLimit
            self.minimumBytesPerSecond = max(1, minimumBytesPerSecond)
            self.batchLimit = batchLimit
            self.batchBytes = batchBytes
            self.activationFetchInterval = activationFetchInterval
            self.pushFallbackInterval = pushFallbackInterval
            self.accountConfirmationReuse = accountConfirmationReuse
            // Not a default argument: Swift 6.3 can crash on an async closure there (architecture.md).
            self.sleep = sleep ?? { try await Task.sleep(for: $0) }
            self.now = now
        }
    }
}
