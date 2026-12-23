import Foundation
import Observation

/// Where the app-wide settings are kept between launches (SET-01).
///
/// `UserDefaults` conforms as is; tests and previews use `InMemorySettingsStore`.
public protocol SettingsStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: SettingsStore {}

/// Keeps the settings in memory only; for tests and previews.
public final class InMemorySettingsStore: SettingsStore {
    public private(set) var values: [String: Any]

    public init(values: [String: Any] = [:]) {
        self.values = values
    }

    public func object(forKey key: String) -> Any? {
        values[key]
    }

    public func set(_ value: Any?, forKey key: String) {
        values[key] = value
    }
}

/// The app-wide settings shown in the Settings window (Mac) and the settings sheet (iPad).
///
/// One instance per app. Every change is written to the store right away.
@MainActor
@Observable
public final class AppSettings {
    /// `UserDefaults` keys. Most are the keys of SlidePilot 1, so its settings carry over.
    public enum Key {
        public static let keepsDisplayAwake = "isSleepDisabled"
        public static let crossfadesSlides = "crossfadeSlides"
        public static let allowsRemoteControl = "allowsRemoteControl"
        public static let savesDrawings = "saveDrawings"
        public static let layoutPadding = "layoutPadding"
        public static let timeDisplaySize = TimeDisplaySize.defaultsKey
        public static let remoteLayout = "remoteLayout"
        /// Replaced by `remoteLayout`; read once to migrate it.
        public static let legacyRemoteControlLayout = "remoteControlLayout"
        /// The remote's progress bar, which was removed; deleted on launch.
        public static let legacyRemoteShowsProgress = "remoteShowsProgress"
        public static let remoteLastDeviceID = "remoteLastDeviceID"
        public static let individualPointer = "individualPointerKey"
        public static let appearance = "appearance"
        public static let timerFirstWarningMinutes = "timerFirstWarningMinutes"
        public static let timerSecondWarningMinutes = "timerSecondWarningMinutes"
        public static let syncsWithICloud = "syncsWithICloud"
    }

    /// Keep the display awake while the app runs (SET-04, SET-05). Default off.
    public var keepsDisplayAwake: Bool {
        didSet { store.set(keepsDisplayAwake, forKey: Key.keepsDisplayAwake) }
    }

    /// The look of the app's windows (SET-05). Default: follows the system.
    public var appearance: AppAppearance {
        didSet { store.set(appearance.rawValue, forKey: Key.appearance) }
    }

    /// Crossfade between slides on the presentation window (LAY-07, SET-05). Default off.
    public var crossfadesSlides: Bool {
        didSet { store.set(crossfadesSlides, forKey: Key.crossfadesSlides) }
    }

    /// Keep drawings after draw mode ends and store them with the document (DRAW-06,
    /// DRAW-07). Default on since 2.1 (#297); a choice that is already stored stays.
    /// Turning it off deletes all drawings; the app does that.
    public var savesDrawings: Bool {
        didSet { store.set(savesDrawings, forKey: Key.savesDrawings) }
    }

    /// iCloud sync of notes, drawings and document settings (SYNC-02, ADR 0025). Default on.
    /// The app changes it through its sync service, which tells the engine.
    public var syncsWithICloud: Bool {
        didSet { store.set(syncsWithICloud, forKey: Key.syncsWithICloud) }
    }

    /// Other devices may find this one and control it once paired (REM-02). Default on, so
    /// a remote works without a trip to Settings.
    public var allowsRemoteControl: Bool {
        didSet { store.set(allowsRemoteControl, forKey: Key.allowsRemoteControl) }
    }

    /// Space around the presenter's slots (LAY-04). Default 30 pt.
    public var layoutPadding: LayoutPadding {
        didSet { store.set(layoutPadding.rawValue, forKey: Key.layoutPadding) }
    }

    /// Size of the clock and stopwatch/timer in the presenter (TIME-06). Default normal.
    public var timeDisplaySize: TimeDisplaySize {
        didSet { store.set(timeDisplaySize.rawValue, forKey: Key.timeDisplaySize) }
    }

    /// The layout of remote mode: arrangement, slot contents and separator positions, like
    /// the presenter's (REM-07). One for all remote windows and devices it controls, stored as
    /// JSON. Default: current and next slide.
    public var remoteLayout: PresenterLayout {
        didSet {
            guard remoteLayout != oldValue else { return }
            store.set(try? JSONEncoder().encode(remoteLayout), forKey: Key.remoteLayout)
        }
    }

    /// The device remote mode controlled last; a new remote mode window connects to it
    /// again when it is nearby and trusted (REM-07).
    public var remoteLastDeviceID: String? {
        didSet { store.set(remoteLastDeviceID, forKey: Key.remoteLastDeviceID) }
    }

    /// The custom pointer of the Individual appearance, edited in the pointer editor
    /// (PTR-04). Global, not per document (PTR-05, PTR-07); stored as JSON with sRGB colors.
    /// Default: Target.
    public var individualPointer: PointerConfiguration {
        didSet {
            guard individualPointer != oldValue else { return }
            store.set(try? JSONEncoder().encode(individualPointer), forKey: Key.individualPointer)
        }
    }

    /// When the timer turns to its warning colors (TIME-08). Default 5 and 1 minutes left.
    public var timerWarnings: TimerWarningThresholds {
        didSet {
            store.set(timerWarnings.firstMinutes, forKey: Key.timerFirstWarningMinutes)
            store.set(timerWarnings.secondMinutes, forKey: Key.timerSecondWarningMinutes)
        }
    }

    @ObservationIgnored private let store: any SettingsStore

    public init(store: any SettingsStore) {
        self.store = store
        keepsDisplayAwake = store.object(forKey: Key.keepsDisplayAwake) as? Bool ?? false
        crossfadesSlides = store.object(forKey: Key.crossfadesSlides) as? Bool ?? false
        appearance = (store.object(forKey: Key.appearance) as? String)
            .flatMap(AppAppearance.init(rawValue:)) ?? .default
        savesDrawings = store.object(forKey: Key.savesDrawings) as? Bool ?? true
        allowsRemoteControl = store.object(forKey: Key.allowsRemoteControl) as? Bool ?? true
        syncsWithICloud = store.object(forKey: Key.syncsWithICloud) as? Bool ?? true
        layoutPadding = (store.object(forKey: Key.layoutPadding) as? Int)
            .flatMap(LayoutPadding.init(rawValue:)) ?? .default
        timeDisplaySize = (store.object(forKey: Key.timeDisplaySize) as? Int)
            .flatMap(TimeDisplaySize.init(rawValue:)) ?? .default
        remoteLayout = Self.remoteLayout(in: store)
        remoteLastDeviceID = store.object(forKey: Key.remoteLastDeviceID) as? String
        individualPointer = (store.object(forKey: Key.individualPointer) as? Data)
            .flatMap { try? JSONDecoder().decode(PointerConfiguration.self, from: $0) }?
            .clampedForEditor() ?? .defaultIndividual
        timerWarnings = TimerWarningThresholds(
            firstMinutes: Self.warningMinutes(in: store, key: Key.timerFirstWarningMinutes)
                ?? TimerWarningThresholds.default.firstMinutes,
            secondMinutes: Self.warningMinutes(in: store, key: Key.timerSecondWarningMinutes)
                ?? TimerWarningThresholds.default.secondMinutes
        )
    }

    /// The stored remote layout, or the one migrated from the old fixed layouts (REM-07). The
    /// migrated layout is stored right away and the old keys are removed.
    private static func remoteLayout(in store: any SettingsStore) -> PresenterLayout {
        defer {
            store.set(nil, forKey: Key.legacyRemoteControlLayout)
            store.set(nil, forKey: Key.legacyRemoteShowsProgress)
        }
        if let data = store.object(forKey: Key.remoteLayout) as? Data,
           let layout = try? JSONDecoder().decode(PresenterLayout.self, from: data) {
            return layout
        }
        guard let legacy = (store.object(forKey: Key.legacyRemoteControlLayout) as? String)
            .flatMap(PresenterLayout.init(legacyRemoteControlLayout:))
        else { return .remoteDefault }
        store.set(try? JSONEncoder().encode(legacy), forKey: Key.remoteLayout)
        return legacy
    }

    /// Only values the settings offer; anything else falls back to the default.
    private static func warningMinutes(in store: any SettingsStore, key: String) -> Int? {
        guard let minutes = store.object(forKey: key) as? Int,
              TimerWarningThresholds.choices.contains(minutes) else { return nil }
        return minutes
    }
}
