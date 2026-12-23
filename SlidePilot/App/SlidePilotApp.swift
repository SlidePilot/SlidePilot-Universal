import SlidePilotCore
import SwiftUI

@main
struct SlidePilotApp: App {
    /// All scenes together: iCloud sync sends what it held back when the app leaves the
    /// foreground (SYNC-02).
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private var registry: SessionRegistry { appDelegate.registry }
    private var settings: AppSettings { appDelegate.settings }
    private var remote: RemoteService { appDelegate.remote }
    private var pro: ProStore { appDelegate.pro }
    private var sync: SyncService { appDelegate.sync }
    #else
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @State private var registry: SessionRegistry
    @State private var presentationWindows = MacPresentationWindows()
    /// The app-wide settings (SET-01), shared by all windows.
    @State private var settings: AppSettings
    /// The open presentation windows, which keep the display awake (SET-04).
    @State private var audienceScreens: AudienceScreens
    /// Keeps the display awake while a presentation window is open and, if the setting is
    /// on, the rest of the time (SET-04).
    @State private var displayAwakeKeeper: DisplayAwakeKeeper
    /// Applies the Appearance setting to all windows while the app runs (SET-05).
    @State private var appearanceKeeper: AppearanceKeeper
    /// Advertises this instance and keeps pairing state (REM-02); one per app.
    @State private var remote: RemoteService
    /// The Pro status and purchase (PRO-02); one per app.
    @State private var pro: ProStore
    /// iCloud sync (SYNC-02); one per app.
    @State private var sync: SyncService

    init() {
        let settings = AppSettings(store: UserDefaults.standard)
        let registry = SessionRegistry()
        _registry = State(initialValue: registry)
        _settings = State(initialValue: settings)
        let audienceScreens = AudienceScreens()
        _audienceScreens = State(initialValue: audienceScreens)
        _displayAwakeKeeper = State(initialValue: DisplayAwakeKeeper(
            settings: settings,
            blocker: DisplaySleepBlocker(),
            audience: audienceScreens
        ))
        _appearanceKeeper = State(initialValue: AppearanceKeeper(settings: settings, applier: AppearanceApplier()))
        // Listens for transactions from launch on, so none is missed (PRO-02).
        let pro = ProStore()
        pro.start()
        _pro = State(initialValue: pro)
        _remote = State(initialValue: RemoteService.live(settings: settings, registry: registry, pro: pro))
        let sync = SyncService(settings: settings)
        _sync = State(initialValue: sync)
        // Quitting sends what the engine still holds back (SYNC-02).
        appDelegate.sync = sync
        // The presenter and presentation windows never merge into tabs (DOC-06).
        NSWindow.allowsAutomaticWindowTabbing = false
        CompanionStore.cleanUpAtLaunch(after: sync)
        // Copies of embedded videos that a crash or force quit left behind (#142).
        EmbeddedFileStore.removeLeftovers()
    }
    #endif

    var body: some Scene {
        // One window per PDF (DOC-01/02). The system provides the open panel at launch,
        // File ▸ Open, Open Recent and Close on the Mac and the document browser on iPad.
        // The document window is the presenter (DOC-04).
        #if os(macOS)
        DocumentGroup(viewing: PDFFileDocument.self) { file in
            DocumentView(document: file.document, fileURL: file.fileURL)
                // Pairing codes of devices that start controlling this one (REM-02).
                .remoteAlerts()
                // Free Mac download only (SET-08).
                .donationHint(appDelegate.donationHint)
                .environment(registry)
                .environment(presentationWindows)
                .environment(appDelegate.companions)
                .environment(sync)
                // Padding and time display size of the presenter (LAY-04, TIME-06).
                .environment(settings)
                .environment(remote)
                .environment(pro)
        }
        .commands {
            PresentationCommands()
            LayoutCommands()
            ToolsCommands()
            NotesFormatCommands()
            FileTransferCommands()
            RemoteControlCommands()
            HelpCommands()
            DonationCommands()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { sync.appLeftForeground() }
        }
        // A new presenter window opens at 1400 × 900, or the visible screen if that is smaller;
        // restored windows keep their frame (DOC-04). DocumentGroup ignores defaultWindowPlacement,
        // so the size is set here and the system centers the window.
        .defaultSize(PresenterWindowSize.size(forVisibleScreen: NSScreen.main?.visibleFrame.size ?? .zero))

        // A .slidepilot file opened on its own, imported into a PDF (NOTES-11).
        DocumentGroup(viewing: SlidePilotFileDocument.self) { file in
            SlidePilotFileView(document: file.document, fileURL: file.fileURL)
                .environment(registry)
                .environment(appDelegate.companions)
                .environment(settings)
        }
        .windowResizability(.contentSize)

        // Remote mode: controls a presentation on another device (REM-07, ADR 0015).
        WindowGroup(Text("Remote Control"), id: RemoteControlScene.id) {
            RemoteControlView()
                .environment(remote)
                .environment(settings)
                .environment(pro)
                .frame(minWidth: 480, minHeight: 360)
        }
        .restorationBehavior(.disabled)
        // Opened with File ▸ Control Another Device…, not File ▸ New.
        .commandsRemoved()

        // The presentation window of each document (DOC-04 to DOC-06). It is opened by the
        // presenter, never restored at launch and has no File ▸ New command.
        WindowGroup(Text("Presentation"), id: PresentationScene.id, for: PresentationSession.ID.self) { $id in
            PresentationWindowContent(id: id)
                // The display stays awake while the window is open, also during a break (SET-04).
                .keepsDisplayAwake(audienceScreens)
                .environment(registry)
                .environment(presentationWindows)
                .environment(settings)
                .environment(pro)
        }
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)
        .commandsRemoved()
        .defaultWindowPlacement { _, _ in
            presentationWindows.placement()
        }

        Settings {
            SettingsView()
                // The next window that opens asks about another account's documents (SYNC-08).
                .accountQuestionAlert()
                .environment(settings)
                .environment(sync)
                .environment(remote)
                .environment(pro)
                .environment(appDelegate.companions)
        }
        #else
        // The external display: a UIKit scene (ExternalDisplayScene.swift), offered by the
        // system up to iPadOS 26 and registered as a scene accessory from iPadOS 27
        // (AppWindowTracker.swift).
        DocumentGroup(viewing: PDFFileDocument.self) { file in
            DocumentView(document: file.document, fileURL: file.fileURL)
                // Pairing codes of devices that start controlling this one (REM-02).
                .remoteAlerts()
                .environment(registry)
                .environment(appDelegate.externalDisplays)
                .environment(appDelegate.audienceTrial)
                .environment(appDelegate.companions)
                .environment(sync)
                .environment(settings)
                .environment(remote)
                .environment(pro)
        }
        .commands {
            PresentationCommands()
            ToolsCommands()
            SettingsCommands()
            HelpCommands()
        }
        .commands {
            LayoutCommands()
            NotesFormatCommands()
            FileTransferCommands()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { sync.appLeftForeground() }
        }

        // A .slidepilot file opened on its own, imported into a PDF (NOTES-11).
        DocumentGroup(viewing: SlidePilotFileDocument.self) { file in
            SlidePilotFileView(document: file.document, fileURL: file.fileURL)
                .environment(registry)
                .environment(appDelegate.companions)
                .environment(settings)
        }

        // The document browser offers remote mode below the app name (REM-07). It opens in
        // the same window, over the browser.
        DocumentGroupLaunchScene {
            // The actions are set through UIKit (LaunchScreenActions): SwiftUI drops a
            // text-only action and folds two of them into a More menu. No `remoteAlerts()`
            // here: the launch scene cannot present SwiftUI alerts, so the remote's fallback
            // shows a pairing code over the browser from UIKit (REM-02).
        } overlayAccessoryView: { _ in
            // The trial hint and the Unlock Pro action while Pro is missing (PRO-05).
            LibraryTrialHint()
                .environment(pro)
                .background {
                    // Control Another Device… (REM-07), Settings only with Pro (SET-01),
                    // and the browser sheet's grabber (#262).
                    LaunchScreenActions()
                        .environment(remote)
                        .environment(settings)
                        .environment(pro)
                        .environment(appDelegate.companions)
                        .environment(sync)
                    // The question about another account's documents (SYNC-08).
                    AccountQuestionLaunchHost()
                        .environment(sync)
                    LaunchBrowserGrabber()
                }
        }

        #endif
    }
}
