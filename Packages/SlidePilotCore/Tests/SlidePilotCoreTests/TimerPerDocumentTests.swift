import Foundation
import SlidePilotCore
import Testing

// TIME-03, TIME-04, SET-02 (#427): the timer mode and the set time are stored per document.
@Suite
struct TimerPerDocumentTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    private func settings(mode: TimeMode?, duration: Int?) -> DocumentSettings {
        var settings = DocumentSettings()
        settings.timerMode = mode
        settings.timerDuration = duration
        return settings
    }

    // MARK: - Storing

    @Test func storesModeAndSetTime() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 1_200)
        var settings = DocumentSettings()
        settings.storeTimer(of: timer)
        #expect(settings.timerMode == .timer)
        #expect(settings.timerDuration == 1_200)
        #expect(!settings.isEmpty)

        timer.turnOffTimer()
        settings.storeTimer(of: timer)
        #expect(settings.timerMode == .stopwatch)
        #expect(settings.timerDuration == 1_200)
    }

    @Test func roundTripsInTheCompanionFile() throws {
        let entry = CompanionEntry(
            pdf: PDFReference(bookmark: Data([1]), fileName: "talk.pdf", pageCount: 3),
            lastOpened: Date(timeIntervalSince1970: 1_800_000_000),
            settings: settings(mode: .timer, duration: 900)
        )
        let decoded = try CompanionFileFormat.decode(CompanionFileFormat.encode(entry)).entry
        #expect(decoded.settings.timerMode == .timer)
        #expect(decoded.settings.timerDuration == 900)
    }

    // Earlier files have no timer; damaged or unknown values read as "not saved".
    @Test func decodesLeniently() throws {
        let decoder = JSONDecoder()
        let empty = try decoder.decode(DocumentSettings.self, from: Data("{}".utf8))
        #expect(empty.timerMode == nil)
        #expect(empty.timerDuration == nil)
        let unknown = try decoder.decode(
            DocumentSettings.self,
            from: Data(#"{"timerMode": "hourglass", "timerDuration": "long", "isPointerDisplayed": true}"#.utf8)
        )
        #expect(unknown.timerMode == nil)
        #expect(unknown.timerDuration == nil)
        #expect(unknown.isPointerDisplayed == true)
    }

    // Settings-only entries still expire (SET-03): the timer is a setting, not user content.
    @Test func timerIsASettingForTheExpiry() {
        let entry = CompanionEntry(
            pdf: PDFReference(bookmark: Data([1]), fileName: "talk.pdf", pageCount: 3),
            lastOpened: Date(timeIntervalSince1970: 0),
            settings: settings(mode: .timer, duration: 900)
        )
        #expect(!entry.holdsUserContent)
        #expect(entry.isExpired(at: Date(timeIntervalSince1970: 400 * 24 * 3600)))
    }

    // MARK: - Restoring

    // Timer was on: timer mode, the full set time, stopped, with the open's auto-start (TIME-05).
    @Test func restoresATimerThatWasOn() {
        var timer = PresentationTimer()
        timer.applyStoredTimer(from: settings(mode: .timer, duration: 1_200))
        #expect(timer.mode == .timer)
        #expect(timer.timerDuration == 1_200)
        #expect(!timer.isRunning)
        #expect(timer.displayedSeconds(at: at(50)) == 1_200)
        #expect(timer.autoStart == .onAnyNextSlide)
        timer.nextSlideCommandWasUsed(fromPage: 4, at: at(0))
        #expect(timer.isRunning)
        #expect(timer.displayedSeconds(at: at(60)) == 1_140)
    }

    // Timer was set, then turned off: the stopwatch at zero, Set Timer offers the time again.
    @Test func restoresATimerThatWasTurnedOff() {
        var timer = PresentationTimer()
        timer.applyStoredTimer(from: settings(mode: .stopwatch, duration: 600))
        #expect(timer.mode == .stopwatch)
        #expect(timer.timerDuration == 600)
        #expect(timer.displayedSeconds(at: at(50)) == 0)
        #expect(timer.autoStart == .onAnyNextSlide)
    }

    // Never set: as before.
    @Test func nothingStoredChangesNothing() {
        var timer = PresentationTimer()
        timer.applyStoredTimer(from: DocumentSettings())
        #expect(timer == PresentationTimer())
    }

    // A timer mode without a usable set time cannot count down, so it stays the stopwatch.
    @Test(arguments: [nil, 0, -5])
    func timerModeWithoutATimeIsIgnored(duration: Int?) {
        var timer = PresentationTimer()
        timer.applyStoredTimer(from: settings(mode: .timer, duration: duration))
        #expect(timer.mode == .stopwatch)
        #expect(timer.timerDuration == 0)
    }

    // NOTES-11, NOTES-12: applying the same values again (an import or taking over orphaned
    // data) leaves a running time alone.
    @Test(arguments: [TimeMode.timer, .stopwatch])
    func unchangedValuesKeepARunningTime(mode: TimeMode) {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 900)
        if mode == .stopwatch { timer.turnOffTimer() }
        timer.toggle(at: at(0))
        let before = timer
        timer.applyStoredTimer(from: settings(mode: mode, duration: 900))
        #expect(timer == before)
        #expect(timer.isRunning)
        // Settings without a timer change nothing either.
        timer.applyStoredTimer(from: DocumentSettings())
        #expect(timer == before)
    }

    // A different set time while the stopwatch runs only changes what Set Timer offers.
    @Test func otherSetTimeKeepsARunningStopwatch() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        timer.applyStoredTimer(from: settings(mode: .stopwatch, duration: 300))
        #expect(timer.isRunning)
        #expect(timer.timerDuration == 300)
        #expect(timer.displayedSeconds(at: at(10)) == 10)
    }

    // A changed mode or set time shows the new timer from the start, stopped, like Set Timer;
    // the auto-start stays as it is.
    @Test func changedValuesResetLikeSetTimer() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 900)
        timer.toggle(at: at(0))
        timer.applyStoredTimer(from: settings(mode: .timer, duration: 1_800))
        #expect(!timer.isRunning)
        #expect(timer.mode == .timer)
        #expect(timer.displayedSeconds(at: at(10)) == 1_800)
        #expect(timer.autoStart == .off)

        timer.toggle(at: at(20))
        timer.applyStoredTimer(from: settings(mode: .stopwatch, duration: 1_800))
        #expect(!timer.isRunning)
        #expect(timer.mode == .stopwatch)
        #expect(timer.displayedSeconds(at: at(30)) == 0)
    }

    // MARK: - iCloud sync (SYNC-02)

    // A time that has not started shows the synced timer at once, like at open.
    @Test func syncedTimerAppliesBeforeTheStart() {
        var timer = PresentationTimer()
        timer.applySyncedTimer(from: settings(mode: .timer, duration: 1_200), at: at(0))
        #expect(timer.displayedSeconds(at: at(5)) == 1_200)
        #expect(timer.waitingSetting == nil)
        #expect(timer.autoStart == .onAnyNextSlide)
    }

    // Once the time has started, running or stopped, a synced timer waits for Reset Time.
    @Test(arguments: [TimeMode.timer, .stopwatch], [true, false])
    func syncedTimerNeverChangesAStartedTime(mode: TimeMode, isRunning: Bool) {
        var timer = PresentationTimer()
        if mode == .timer { timer.setTimer(seconds: 900) }
        timer.toggle(at: at(0))
        if !isRunning { timer.toggle(at: at(60)) }
        let shown = timer.displayedSeconds(at: at(60))

        timer.applySyncedTimer(from: settings(mode: .timer, duration: 1_200), at: at(60))
        #expect(timer.isRunning == isRunning)
        #expect(timer.mode == mode)
        #expect(timer.displayedSeconds(at: at(60)) == shown)

        timer.resetTime(at: at(70))
        #expect(timer.mode == .timer)
        #expect(!timer.hasStarted)
        #expect(timer.displayedSeconds(at: at(80)) == 1_200)
        #expect(timer.waitingSetting == nil)
    }

    // Turned off on the other device: the running timer goes on, Reset Time shows the stopwatch.
    @Test func syncedStopwatchWaitsToo() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 900)
        timer.toggle(at: at(0))
        timer.applySyncedTimer(from: settings(mode: .stopwatch, duration: 900), at: at(10))
        #expect(timer.displayedSeconds(at: at(10)) == 890)
        timer.resetTime(at: at(20))
        #expect(timer.mode == .stopwatch)
        #expect(timer.displayedSeconds(at: at(30)) == 0)
    }

    // A synced change of other settings, or one back to the time shown, leaves nothing waiting.
    @Test func syncedChangeToTheShownTimerWaitsForNothing() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 900)
        timer.toggle(at: at(0))
        let running = timer
        timer.applySyncedTimer(from: settings(mode: .timer, duration: 900), at: at(5))
        #expect(timer == running)
        timer.applySyncedTimer(from: settings(mode: .timer, duration: 1_200), at: at(10))
        #expect(timer.waitingSetting != nil)
        timer.applySyncedTimer(from: settings(mode: .timer, duration: 900), at: at(20))
        #expect(timer == running)
    }

    // The end time is this device's (TIME-10): it goes on, also in overtime, and Reset Time after
    // it shows the synced timer.
    @Test func syncedTimerKeepsAnEndTime() {
        var timer = PresentationTimer()
        timer.setEndTime(at(600), at: at(0))
        let before = timer
        var unchanged = DocumentSettings()
        unchanged.storeTimer(of: timer)
        unchanged.groupsBuildSteps = true
        timer.applySyncedTimer(from: unchanged, at: at(700))
        #expect(timer == before)

        timer.applySyncedTimer(from: settings(mode: .timer, duration: 1_200), at: at(700))
        #expect(timer.displayedSeconds(at: at(700)) == -100)
        timer.resetTime(at: at(710))
        #expect(timer.endTime == nil)
        #expect(timer.displayedSeconds(at: at(720)) == 1_200)
    }

    // Another set time while the stopwatch shows disturbs nothing: Set Timer offers it.
    @Test func syncedSetTimeOfTheStopwatchApplies() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        timer.applySyncedTimer(from: settings(mode: .stopwatch, duration: 300), at: at(5))
        #expect(timer.timerDuration == 300)
        #expect(timer.displayedSeconds(at: at(10)) == 10)
        #expect(timer.waitingSetting == nil)
    }

    // The timer that waits stays stored, so it is neither lost nor synced back as the old one.
    @Test func waitingTimerStaysStored() {
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        let synced = settings(mode: .timer, duration: 1_200)
        timer.applySyncedTimer(from: synced, at: at(5))
        var stored = DocumentSettings()
        stored.storeTimer(of: timer)
        #expect(stored == synced)
        // Applying what is stored again, as an import of notes does, keeps the running time.
        let running = timer
        timer.applyStoredTimer(from: stored, at: at(10))
        #expect(timer == running)
    }

    // The presenter's own choice replaces the one that waits, also to the time already shown.
    @Test func ownChoiceReplacesTheWaitingTimer() {
        var timer = PresentationTimer()
        timer.setTimer(seconds: 900)
        timer.toggle(at: at(0))
        timer.applySyncedTimer(from: settings(mode: .timer, duration: 1_200), at: at(5))
        var changed = timer
        changed.setTimer(seconds: 900)
        #expect(changed.waitingSetting == nil)
        #expect(changed.displayedSeconds(at: at(10)) == 900)
        changed = timer
        changed.turnOffTimer()
        #expect(changed.waitingSetting == nil)
        #expect(changed.mode == .stopwatch)
        changed = timer
        changed.setEndTime(at(600), at: at(10))
        #expect(changed.waitingSetting == nil)
        changed.resetTime(at: at(700))
        #expect(changed.displayedSeconds(at: at(700)) == 900)
    }

    /// A takeover (NOTES-12) can bring an entry with an end time (TIME-10) after the first next slide.
    @Test func anEndTimeStoredWithAWaitingTimerStays() {
        var stored = settings(mode: .timer, duration: 1_200)
        stored.timerEndTime = at(3_600)
        var timer = PresentationTimer()
        timer.toggle(at: at(0))
        timer.applySyncedTimer(from: stored, at: at(5))
        #expect(timer.waitingSetting != nil)
        let before = stored
        stored.storeTimer(of: timer)
        #expect(stored == before)
    }

    @Test func aTimeHasStartedUntilItIsReset() {
        var timer = PresentationTimer()
        #expect(!timer.hasStarted)
        timer.nextSlideCommandWasUsed(fromPage: 0, at: at(0))
        #expect(timer.hasStarted)
        timer.toggle(at: at(10))
        #expect(!timer.isRunning && timer.hasStarted)
        timer.resetTime(at: at(20))
        #expect(!timer.hasStarted)
    }

    // MARK: - SlidePilot files (NOTES-11)

    @Test func travelsWithASlidePilotFile() throws {
        let entry = CompanionEntry(
            pdf: PDFReference(bookmark: Data([1]), fileName: "talk.pdf", pageCount: 3),
            lastOpened: Date(timeIntervalSince1970: 0),
            settings: settings(mode: .timer, duration: 2_700)
        )
        let file = try SlidePilotFileFormat.decode(SlidePilotFileFormat.encode(SlidePilotFile(entry: entry, exportedAt: .now)))
        #expect(file.settings.timerMode == .timer)
        #expect(file.settings.timerDuration == 2_700)
        #expect(file.kinds.contains(.settings))
    }

    @Test func importOverridesTheStoredTimer() {
        let stored = settings(mode: .timer, duration: 600)
        let result = stored.overridden(by: settings(mode: .stopwatch, duration: 900))
        #expect(result.timerMode == .stopwatch)
        #expect(result.timerDuration == 900)
        // A file without a timer keeps the stored one.
        #expect(stored.overridden(by: DocumentSettings()) == stored)
    }

    @Test func importAsksBeforeReplacingADifferentTimer() {
        let stored = settings(mode: .timer, duration: 600)
        #expect(stored.isChanged(byOverriding: settings(mode: .stopwatch, duration: 600)))
        #expect(stored.isChanged(byOverriding: settings(mode: .timer, duration: 900)))
        #expect(!stored.isChanged(byOverriding: settings(mode: .timer, duration: 600)))
        #expect(!stored.isChanged(byOverriding: DocumentSettings()))
        // Nothing stored yet: nothing of the user's is lost.
        #expect(!DocumentSettings().isChanged(byOverriding: stored))
    }
}
