import SlidePilotCore

/// What the iCloud section in Settings needs from the service (SYNC-03).
extension SyncService {
    /// Whether Settings offers the switch: an engine with a transport that syncs.
    var settingsAvailability: SyncSettingsAvailability {
        // Without an engine, whether the build would sync: then it could not start.
        let wouldSync = engine == nil ? SyncTransportFactory.containerIdentifier() != nil : usesCloudKit
        return SyncSettingsAvailability(
            hasEngine: engine != nil, transportSyncs: wouldSync || usesDebugFolder,
            isFreeDownload: ProductEdition.isFreeDownload
        )
    }

    /// The status row and the line about documents that do not sync.
    var settingsStatus: SyncSettingsStatus { SyncSettingsStatus(status) }

    /// The switch in Settings. Starts at once, so the stored setting changes before the
    /// toggle draws again; the engine follows when it is ready.
    func setEnabledFromSettings(_ isEnabled: Bool) {
        Task.immediate { await setEnabled(isEnabled) }
    }

    /// Turn On Again after the data was removed from iCloud (ADR 0025, rule 8): the engine
    /// ends that pause only on a call to turn sync on, also while the switch is on.
    func turnOnAgain() {
        setEnabledFromSettings(true)
    }

    private var usesDebugFolder: Bool {
        #if DEBUG
        SyncTransportFactory.debugServerFolder() != nil
        #else
        false
        #endif
    }
}
