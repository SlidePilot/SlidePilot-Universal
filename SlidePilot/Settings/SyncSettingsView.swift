import SlidePilotCore
import SwiftUI

/// The iCloud section of the General pane (SYNC-03), next to Stored Document Data: the switch,
/// the status while it is on, and Turn On Again after the data was removed from iCloud. A build
/// that cannot sync shows one line instead.
struct SyncSettingsSection: View {
    @Environment(SyncService.self) private var sync: SyncService?
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let availability = debugAvailability ?? sync?.settingsAvailability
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

private extension SyncSettingsSection {
    /// The availability of a fixed state of the Debug menu (`SyncDebugState`).
    var debugAvailability: SyncSettingsAvailability? {
        #if DEBUG
        sync?.debugOverride?.availability
        #else
        nil
        #endif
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
                    Text("iCloud sync couldn’t start. Restart SlidePilot.")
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
                Text("Syncs notes, drawings and document settings between your devices.")
                if !isOn {
                    Text("While sync is off, nothing is deleted, on this device or in iCloud.")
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
        // The lines below the row, not in its label: as label lines, LabeledContent makes the
        // third line on tertiary and smaller, and on a narrow iPhone it moves the value below
        // them all. Here the value stays next to "Status" and every line looks the same.
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent {
                Text(status.message.value)
            } label: {
                Text("Status")
            }
            ForEach(details.indices, id: \.self) { index in
                Text(verbatim: details[index])
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Status"))
        // The state first, then the reason and the count, so the short value is not read last.
        .accessibilityValue(([String(localized: status.message.value) + ","] + details).joined(separator: " "))
    }

    private var details: [String] {
        var lines: [LocalizedStringResource] = []
        switch status.message {
        case .paused(let pause): lines.append(pause.reason)
        // Retrying ends by itself: the status word says all (ADR 0025, "Status").
        case .upToDate, .syncing, .retrying: break
        }
        if let takeOver = status.takeOver {
            // Sync with This Account is right below, so this line needs no pointer to the list.
            lines.append(LocalizedStringResource("\(takeOver.count) documents belong to another iCloud account and are not synced."))
        }
        if let notSynced = status.notSynced { lines.append(notSynced.text) }
        var texts = lines.map { String(localized: $0) }
        texts += SyncSettingsStatus.HeldDeletions.texts(for: status.heldDeletions)
        return texts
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
    /// The cause and, where only the user can end it, the remedy; as short as possible.
    var reason: LocalizedStringResource {
        switch self {
        // Apple does not document which account status the per-app iCloud switch gives, and
        // reports say it can be "no account" while signed in: this text covers both.
        case .signedOut:
            #if os(macOS)
            LocalizedStringResource(
                "SyncStatus.SignedOut.macOS",
                defaultValue: "Sign in to iCloud, or turn on iCloud for SlidePilot in System Settings."
            )
            #else
            LocalizedStringResource(
                "SyncStatus.SignedOut.iOS",
                defaultValue: "Sign in to iCloud, or turn on iCloud for SlidePilot in Settings."
            )
            #endif
        case .accountNeedsConfirmation:
            #if os(macOS)
            LocalizedStringResource(
                "SyncStatus.AccountNeedsConfirmation.macOS",
                defaultValue: "Confirm your Apple Account under iCloud in System Settings."
            )
            #else
            LocalizedStringResource(
                "SyncStatus.AccountNeedsConfirmation.iOS",
                defaultValue: "Confirm your Apple Account under iCloud in Settings."
            )
            #endif
        case .restricted:
            LocalizedStringResource(
                "SyncStatus.Restricted",
                defaultValue: "iCloud is restricted on this device, for example by Screen Time or device management."
            )
        case .noNetwork:
            LocalizedStringResource("SyncStatus.NoNetwork", defaultValue: "No network connection.")
        case .storageFull:
            LocalizedStringResource(
                "SyncStatus.StorageFull.Remedy",
                defaultValue: "iCloud storage is full. Free up storage or get more."
            )
        case .removedFromICloud:
            // Turn On Again is the button right below.
            LocalizedStringResource(
                "SyncStatus.RemovedFromICloud",
                defaultValue: "SlidePilot’s data was removed from iCloud. Turn On Again uploads this device’s data."
            )
        case .needsNewerVersion:
            LocalizedStringResource(
                "SyncStatus.NeedsNewerVersion",
                defaultValue: "A newer version of SlidePilot synced with this account. Update SlidePilot."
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
            LocalizedStringResource("\(count) documents belong to another iCloud account and are not synced.")
        case .documents(let count):
            LocalizedStringResource("\(count) documents are not synced. See Stored Document Data.")
        }
    }
}

private extension SyncSettingsStatus.HeldDeletions {
    /// The lines for every held deletion: that they have not reached the other devices and,
    /// only where the user can end it, how, each remedy a line of its own (no sentences joined
    /// across languages). A damaged or unencodable record ends without them.
    static func texts(for holds: [Self]) -> [String] {
        let count = holds.reduce(0) { $0 + $1.count }
        guard count > 0 else { return [] }
        let first = String(localized: "\(count) deletions haven’t reached your other devices yet.")
        return [first] + holds.compactMap(\.remedy).map { String(localized: $0) }
    }

    private var remedy: LocalizedStringResource? {
        switch hold {
        case .recordOfLaterVersion: "Update SlidePilot."
        case .notesNotJoined: "Delete the data on those devices too."
        case .damagedRecord, .notEncodable: nil
        }
    }
}

#Preview("Paused") {
    Form {
        SyncSettingsContent(sync: nil, isOn: true, status: SyncSettingsStatus(message: .paused(.noNetwork), notSynced: .otherAccount(2)))
    }
    .formStyle(.grouped)
}
