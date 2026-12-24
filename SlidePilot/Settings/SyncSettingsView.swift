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
            SyncUnavailableSection(availability: availability)
                .onAppear {
                    // The app always has a service; without it this line would be wrong.
                    if sync == nil { MissingService.report(SyncService.self, in: Self.self) }
                }
        }
    }
}

/// The one line of a build that does not sync, or could not start syncing.
struct SyncUnavailableSection: View {
    let availability: SyncSettingsAvailability

    var body: some View {
        Section("iCloud") {
            Group {
                switch availability {
                case .notInFreeDownload:
                    Text("iCloud sync is available in the App Store version of SlidePilot.")
                case .couldNotStart:
                    // Opening the data happens only at launch: a new launch is the one retry.
                    Text("iCloud sync couldn’t start because SlidePilot couldn’t open its sync data. Restart SlidePilot to try again.")
                case .available, .notInThisBuild:
                    Text("This build does not sync with iCloud.")
                }
            }
            .foregroundStyle(.secondary)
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
                SyncStatusRow(status: shown)
                if shown.takeOver != nil {
                    // Documents of another iCloud account (SYNC-08); the line above counts them.
                    // Shown only while the action works.
                    Button("Sync with This Account") {
                        sync?.takeOverEntries()
                    }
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

/// "Status" with a short value; the pause reason and the count of documents that do not sync
/// wrap below it. One VoiceOver element that reads the state first.
private struct SyncStatusRow: View {
    let status: SyncSettingsStatus

    var body: some View {
        LabeledContent {
            Text(status.message.value)
        } label: {
            Text("Status")
            ForEach(details.indices, id: \.self) { index in
                // Every line is a cause with its remedy: one style for all, not tertiary from the
                // third line on, as LabeledContent would make them.
                Text(details[index])
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Status"))
        // The state first, then the reason and the count, so the short value is not read last.
        .accessibilityValue(([status.message.value] + details).map { String(localized: $0) }.joined(separator: ", "))
    }

    private var details: [LocalizedStringResource] {
        var lines: [LocalizedStringResource] = []
        switch status.message {
        case .paused(let pause): lines.append(pause.reason)
        case .retrying:
            lines.append(LocalizedStringResource(
                "SyncStatus.Retrying.Reason",
                defaultValue: "iCloud doesn’t respond right now. SlidePilot keeps trying; nothing needs doing. The data on this device is safe and keeps working."
            ))
        case .upToDate, .syncing: break
        }
        if let takeOver = status.takeOver {
            // Sync with This Account is right below, so this line needs no pointer to the list.
            lines.append(LocalizedStringResource("\(takeOver.count) documents belong to another iCloud account and are not synced."))
        }
        if let notSynced = status.notSynced { lines.append(notSynced.text) }
        lines += status.heldDeletions.map(\.text)
        return lines
    }
}

private extension SyncSettingsStatus.Message {
    var value: LocalizedStringResource {
        switch self {
        case .upToDate: LocalizedStringResource("SyncStatus.UpToDate", defaultValue: "Up to date")
        case .syncing: LocalizedStringResource("SyncStatus.Syncing", defaultValue: "Syncing…")
        case .retrying: LocalizedStringResource("SyncStatus.Retrying", defaultValue: "Retrying…")
        case .paused: LocalizedStringResource("SyncStatus.Paused", defaultValue: "Paused")
        }
    }
}

private extension SyncSettingsStatus.Pause {
    /// The reason and, in every case, that the data on this device is safe.
    var reason: LocalizedStringResource {
        switch self {
        // Apple does not document which account status the per-app iCloud switch gives, and
        // reports say it can be "no account" while signed in: this text covers both.
        case .signedOut:
            #if os(macOS)
            LocalizedStringResource(
                "SyncStatus.SignedOut.macOS",
                defaultValue: "Not signed in to iCloud, or iCloud is turned off for SlidePilot under iCloud in System Settings. The data on this device is safe and keeps working."
            )
            #else
            LocalizedStringResource(
                "SyncStatus.SignedOut.iOS",
                defaultValue: "Not signed in to iCloud, or iCloud is turned off for SlidePilot under iCloud in Settings. The data on this device is safe and keeps working."
            )
            #endif
        case .accountNeedsConfirmation:
            #if os(macOS)
            LocalizedStringResource(
                "SyncStatus.AccountNeedsConfirmation.macOS",
                defaultValue: "Your Apple Account needs to be confirmed. Open iCloud in System Settings and follow the steps there; sync then continues by itself. The data on this device is safe and keeps working."
            )
            #else
            LocalizedStringResource(
                "SyncStatus.AccountNeedsConfirmation.iOS",
                defaultValue: "Your Apple Account needs to be confirmed. Open iCloud in Settings and follow the steps there; sync then continues by itself. The data on this device is safe and keeps working."
            )
            #endif
        case .restricted:
            LocalizedStringResource(
                "SyncStatus.Restricted",
                defaultValue: "iCloud is restricted on this device, for example by Screen Time or device management. Whoever manages this device can allow it. The data on this device is safe and keeps working."
            )
        case .noNetwork:
            LocalizedStringResource(
                "SyncStatus.NoNetwork",
                defaultValue: "No network connection. The data on this device is safe and keeps working."
            )
        case .storageFull:
            LocalizedStringResource(
                "SyncStatus.StorageFull.Remedy",
                defaultValue: "Your iCloud storage is full. Free up iCloud storage or get more; sync then continues by itself. The data on this device is safe and keeps working."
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
        case .unavailable:
            // Never in a build that syncs; the line such a build shows instead.
            LocalizedStringResource("This build does not sync with iCloud.")
        }
    }
}

private extension SyncSettingsStatus.NotSynced {
    var text: LocalizedStringResource {
        switch self {
        case .otherAccount(let count):
            LocalizedStringResource("\(count) documents belong to another iCloud account and are not synced. Stored Document Data shows why.")
        case .documents(let count):
            LocalizedStringResource("\(count) documents are not synced right now. Stored Document Data shows why.")
        }
    }
}

private extension SyncSettingsStatus.HeldDeletions {
    /// That the deletions have not reached the other devices, and what ends it.
    var text: LocalizedStringResource {
        switch hold {
        case .recordOfLaterVersion:
            LocalizedStringResource("\(count) deletions haven’t reached your other devices yet. A newer version of SlidePilot saved these documents in iCloud: update SlidePilot on this device.")
        case .damagedRecord:
            LocalizedStringResource("\(count) deletions haven’t reached your other devices yet. Their copy in iCloud can’t be read, so SlidePilot leaves it as it is. They reach your other devices once another device saves a readable copy.")
        case .notesNotJoined:
            LocalizedStringResource("\(count) deletions haven’t reached your other devices yet. Another device changed their notes meanwhile: delete the data on your other devices too.")
        case .notEncodable:
            LocalizedStringResource("\(count) deletions haven’t reached your other devices yet. SlidePilot couldn’t prepare them for iCloud. They reach your other devices once these documents change on another device, or after an update of SlidePilot.")
        }
    }
}

#Preview("Paused") {
    Form {
        SyncSettingsContent(sync: nil, isOn: true, status: SyncSettingsStatus(message: .paused(.noNetwork), notSynced: .otherAccount(2)))
    }
    .formStyle(.grouped)
}
