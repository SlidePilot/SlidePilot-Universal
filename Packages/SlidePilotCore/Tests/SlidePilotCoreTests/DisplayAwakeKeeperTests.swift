import SlidePilotCore
import Testing

@MainActor
private final class FakeBlocker: DisplaySleepBlocking {
    var isBlocking = false
}

@MainActor
@Suite
struct DisplayAwakeKeeperTests {
    /// Lets the keeper's observation task run until `condition` holds (or gives up).
    private func settle(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            await Task.yield()
        }
    }

    // SET-04: off by default, so the display may sleep.
    @Test func doesNotBlockByDefault() {
        let blocker = FakeBlocker()
        let keeper = DisplayAwakeKeeper(settings: AppSettings(store: InMemorySettingsStore()), blocker: blocker)
        #expect(!blocker.isBlocking)
        withExtendedLifetime(keeper) {}
    }

    // SET-04: a stored setting keeps the display awake from launch on.
    @Test func blocksAtLaunchWhenStoredOn() {
        let blocker = FakeBlocker()
        let settings = AppSettings(store: InMemorySettingsStore(values: ["isSleepDisabled": true]))
        let keeper = DisplayAwakeKeeper(settings: settings, blocker: blocker)
        #expect(blocker.isBlocking)
        withExtendedLifetime(keeper) {}
    }

    // SET-04: turning the toggle on and off takes effect without a relaunch.
    @Test func followsTheSetting() async {
        let blocker = FakeBlocker()
        let settings = AppSettings(store: InMemorySettingsStore())
        let keeper = DisplayAwakeKeeper(settings: settings, blocker: blocker)

        settings.keepsDisplayAwake = true
        await settle { blocker.isBlocking }
        #expect(blocker.isBlocking)

        settings.keepsDisplayAwake = false
        await settle { !blocker.isBlocking }
        #expect(!blocker.isBlocking)
        withExtendedLifetime(keeper) {}
    }

    // The assertion is never leaked: releasing the keeper lets the display sleep again.
    @Test func releasesWhenTheKeeperGoes() {
        let blocker = FakeBlocker()
        let settings = AppSettings(store: InMemorySettingsStore(values: ["isSleepDisabled": true]))
        var keeper: DisplayAwakeKeeper? = DisplayAwakeKeeper(settings: settings, blocker: blocker)
        #expect(blocker.isBlocking)
        withExtendedLifetime(keeper) {}
        keeper = nil
        #expect(!blocker.isBlocking)
    }

    // LAY-07: only with the setting on and Reduce Motion off; 0.4 s.
    @Test(arguments: [(true, false, true), (true, true, false), (false, false, false), (false, true, false)])
    func crossfadeRespectsReduceMotion(setting: Bool, reduceMotion: Bool, expected: Bool) {
        #expect(SlideCrossfade.isActive(setting: setting, reduceMotion: reduceMotion) == expected)
        #expect(SlideCrossfade.duration == 0.4)
    }
}

@MainActor
@Suite
struct DisplayAwakeDuringPresentationTests {
    private func settle(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            await Task.yield()
        }
    }

    /// Gives the keeper's observation task time to apply a change that should not show.
    private func letTheKeeperRun() async {
        for _ in 0..<50 {
            await Task.yield()
        }
    }

    // SET-04: an audience screen keeps the display awake with the setting off.
    @Test func blocksWhileAnAudienceScreenShows() async {
        let blocker = FakeAudienceBlocker()
        let screens = AudienceScreens()
        let keeper = DisplayAwakeKeeper(
            settings: AppSettings(store: InMemorySettingsStore()),
            blocker: blocker,
            audience: screens
        )
        #expect(!blocker.isBlocking)

        screens.show("a")
        await settle { blocker.isBlocking }
        #expect(blocker.isBlocking)

        // Swapping one screen for another never lets the display sleep.
        let before = blocker.values.count
        screens.show("b")
        screens.hide("a")
        await letTheKeeperRun()
        #expect(!blocker.values.dropFirst(before).contains(false))

        screens.hide("b")
        await settle { !blocker.isBlocking }
        #expect(!blocker.isBlocking)
        withExtendedLifetime(keeper) {}
    }

    // SYNC-02: a talk goes on while its presentation moves to another display.
    @Test func aScreenThatComesBackInTimeNeverStopsShowing() async {
        let (ends, end) = AsyncStream.makeStream(of: Void.self)
        let screens = AudienceScreens(grace: .seconds(10)) { duration in
            #expect(duration == .seconds(10))
            for await _ in ends { return }
        }
        #expect(!screens.isShowing)
        screens.show("a")
        screens.hide("a")
        #expect(screens.isShowing)
        screens.show("b")
        await letTheKeeperRun()
        #expect(screens.isShowing)

        screens.hide("a")
        #expect(screens.isShowing, "Another screen still shows it")
        end.finish()
        await letTheKeeperRun()
        #expect(screens.isShowing)
        screens.hide("b")
        await settle { !screens.isShowing }
        #expect(!screens.isShowing)
    }

    // The setting still decides the rest of the time, also while a screen shows.
    @Test func settingAndAudienceTogether() async {
        let blocker = FakeAudienceBlocker()
        let screens = AudienceScreens()
        let settings = AppSettings(store: InMemorySettingsStore(values: ["isSleepDisabled": true]))
        let keeper = DisplayAwakeKeeper(settings: settings, blocker: blocker, audience: screens)
        #expect(blocker.isBlocking)

        // Turning the setting off while a screen shows keeps the display awake.
        let before = blocker.values.count
        screens.show("a")
        settings.keepsDisplayAwake = false
        await letTheKeeperRun()
        #expect(!blocker.values.dropFirst(before).contains(false))

        screens.hide("a")
        await settle { !blocker.isBlocking }
        #expect(!blocker.isBlocking)

        settings.keepsDisplayAwake = true
        await settle { blocker.isBlocking }
        #expect(blocker.isBlocking)
        withExtendedLifetime(keeper) {}
    }

    @Test func blocksAtLaunchWhileShown() {
        let blocker = FakeAudienceBlocker()
        let screens = AudienceScreens()
        screens.show("a")
        let keeper = DisplayAwakeKeeper(
            settings: AppSettings(store: InMemorySettingsStore()),
            blocker: blocker,
            audience: screens
        )
        #expect(blocker.isBlocking)
        withExtendedLifetime(keeper) {}
    }
}

@MainActor
private final class FakeAudienceBlocker: DisplaySleepBlocking {
    /// Every value the keeper set, so a test can see a short drop to `false`.
    private(set) var values: [Bool] = []
    var isBlocking = false {
        didSet { values.append(isBlocking) }
    }
}
