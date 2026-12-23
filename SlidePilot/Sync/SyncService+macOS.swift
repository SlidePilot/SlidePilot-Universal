#if os(macOS)
extension SyncService {
    /// The app left the foreground: the engine sends what it held back.
    func appLeftForeground() {
        Task { await appDidEnterBackground() }
    }
}
#endif
