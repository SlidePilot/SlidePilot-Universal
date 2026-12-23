import SlidePilotCore
import SwiftUI

/// The iCloud section of the General pane (SYNC-03), next to Stored Document Data: the switch,
/// the status while it is on, and Turn On Again after the data was removed from iCloud. A build
/// that cannot sync shows one line instead.
struct SyncSettingsSection: View {
    @Environment(SyncService.self) private var sync: SyncService?
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let availability = sync?.settingsAvailability
            ?? SyncSettingsAvailability(hasEngine: false, transportSyncs: false, isFreeDownload: ProductEdition.isFreeDownload)
        if let sync, availability == .available {
            SyncSettingsContent(sync: sync, isOn: settings.syncsWithICloud)
        } else {
            Section("iCloud") {
                Group {
                    if availability == .notInFreeDownload {
                        Text("iCloud sync is available in the App Store version of SlidePilot.")
                    } else {
                        Text("This build does not sync with iCloud.")
                    }
                }
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// The section of a build that syncs; the status is passed in so previews and snapshots can
/// show every state without CloudKit.
struct SyncSettingsContent: View {
    let sync: SyncService?
    let isOn: Bool
    var status: SyncSettingsStatus?

    private var shownStatus: SyncSettingsStatus { status ?? sync?.settingsStatus ?? SyncSettingsStatus(nil) }

    var body: some View {
        Section {
            Toggle("iCloud sync", isOn: Binding {
                isOn
            } set: { newValue in
                sync?.setEnabledFromSettings(newValue)
            })
            if isOn {
                let shown = shownStatus
                SyncStatusRow(message: shown.message)
                if let notSynced = shown.notSynced {
                    Text(notSynced.text)
                        .foregroundStyle(.secondary)
                }
                if shown.offersTurnOnAgain {
                    Button("Turn On Again") {
                        sync?.turnOnAgain()
                    }
                }
            }
        } header: {
            Text("iCloud")
        } footer: {
            VStack(alignment: .leading) {
                Text("Notes, drawings and document settings sync between your devices signed in to the same iCloud account.")
                if !isOn {
                    Text("While sync is off, nothing is deleted, on this device or in iCloud.")
                } else if shownStatus.offersTurnOnAgain {
                    Text("Turn On Again uploads the data on this device to iCloud again.")
                }
            }
        }
    }
}

/// "Status" with a short value; while paused the reason wraps below it. One VoiceOver element.
private struct SyncStatusRow: View {
    let message: SyncSettingsStatus.Message

    var body: some View {
        LabeledContent {
            Text(message.value)
        } label: {
            Text("Status")
            if case .paused(let pause) = message {
                Text(pause.reason)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private extension SyncSettingsStatus.Message {
    var value: LocalizedStringResource {
        switch self {
        case .upToDate: LocalizedStringResource("SyncStatus.UpToDate", defaultValue: "Up to date")
        case .syncing: LocalizedStringResource("SyncStatus.Syncing", defaultValue: "Syncing…")
        case .paused: LocalizedStringResource("SyncStatus.Paused", defaultValue: "Paused")
        }
    }
}

private extension SyncSettingsStatus.Pause {
    /// The reason and, in every case, that the data on this device is safe.
    var reason: LocalizedStringResource {
        switch self {
        case .signedOut:
            LocalizedStringResource(
                "SyncStatus.SignedOut",
                defaultValue: "Not signed in to iCloud. The data on this device is safe and keeps working."
            )
        case .iCloudOff:
            LocalizedStringResource(
                "SyncStatus.ICloudOff",
                defaultValue: "iCloud is turned off for SlidePilot. The data on this device is safe and keeps working."
            )
        case .noNetwork:
            LocalizedStringResource(
                "SyncStatus.NoNetwork",
                defaultValue: "No network connection. The data on this device is safe and keeps working."
            )
        case .storageFull:
            LocalizedStringResource(
                "SyncStatus.StorageFull",
                defaultValue: "Your iCloud storage is full. The data on this device is safe and keeps working."
            )
        case .removedFromICloud:
            LocalizedStringResource(
                "SyncStatus.RemovedFromICloud",
                defaultValue: "SlidePilot's data was removed from iCloud. The data on this device is safe and keeps working."
            )
        case .needsNewerVersion:
            LocalizedStringResource(
                "SyncStatus.NeedsNewerVersion",
                defaultValue: "A newer version of SlidePilot synced with this iCloud account. Update SlidePilot to sync. The data on this device is safe and keeps working."
            )
        case .other:
            LocalizedStringResource(
                "SyncStatus.Other",
                defaultValue: "Sync will try again. The data on this device is safe and keeps working."
            )
        }
    }
}

private extension SyncSettingsStatus.NotSynced {
    var text: LocalizedStringResource {
        switch self {
        case .otherAccount(let count):
            LocalizedStringResource("\(count) documents belong to another iCloud account and are not synced.")
        case .documents(let count):
            LocalizedStringResource("\(count) documents are not synced right now.")
        }
    }
}

#Preview("Paused") {
    Form {
        SyncSettingsContent(sync: nil, isOn: true, status: SyncSettingsStatus(message: .paused(.noNetwork), notSynced: .otherAccount(2)))
    }
    .formStyle(.grouped)
}
