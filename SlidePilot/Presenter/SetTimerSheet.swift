import SlidePilotCore
import SwiftUI

/// Asks for the timer's hours, minutes and seconds (TIME-03) or, with `endTime`, for the time
/// of day it ends at (TIME-10); Cancel keeps what was set before. Also asks for the length of
/// a break (CUR-04).
struct SetTimerSheet: View {
    /// The End Time choice of the timer; the break has none.
    struct EndTime {
        /// The end time the timer counts down to now, which the sheet then opens with.
        let current: Date?
        let apply: (Date) -> Void
    }

    private enum Kind: Hashable {
        case duration, endTime
    }

    private let title: LocalizedStringKey
    private let confirmTitle: LocalizedStringKey
    private let allowsZero: Bool
    private let endTime: EndTime?
    private let apply: (Int) -> Void
    @State private var kind: Kind
    @State private var components: TimerDurationComponents
    /// Only its hour and minute count (`TimerEndTime.nextOccurrence`).
    @State private var timeOfDay: Date
    @Environment(\.dismiss) private var dismiss

    init(
        duration: Int,
        endTime: EndTime? = nil,
        title: LocalizedStringKey = "Set Timer",
        confirmTitle: LocalizedStringKey = "Set",
        allowsZero: Bool = true,
        apply: @escaping (Int) -> Void
    ) {
        self.title = title
        self.confirmTitle = confirmTitle
        self.allowsZero = allowsZero
        self.endTime = endTime
        self.apply = apply
        _kind = State(initialValue: endTime?.current == nil ? .duration : .endTime)
        _components = State(initialValue: TimerDurationComponents(totalSeconds: duration))
        _timeOfDay = State(
            initialValue: endTime?.current.map(TimerEndTime.timeOfDay)
                ?? TimerEndTime.suggestion(timerDuration: duration, at: .now)
        )
    }

    var body: some View {
        NavigationStack {
            form
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                // The document's navigation would otherwise add a back button to the sheet.
                .navigationBarBackButtonHidden()
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(confirmTitle) {
                            confirm()
                            dismiss()
                        }
                        .disabled(kind == .duration && !allowsZero && components.totalSeconds == 0)
                    }
                }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }

    private var form: some View {
        Form {
            if endTime != nil {
                Section {
                    Picker("Set Timer By", selection: $kind) {
                        Text("Duration").tag(Kind.duration)
                        Text("End Time").tag(Kind.endTime)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    #if os(iOS)
                    // The segmented control stands on the form's background, as in Settings.
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    #endif
                }
            }
            switch kind {
            case .duration:
                Section {
                    DurationFields(components: $components)
                }
            case .endTime:
                Section {
                    endTimePicker
                } footer: {
                    // The time left changes with the minute of the clock.
                    TimelineView(.everyMinute) { context in
                        Text(timeLeft(at: context.date))
                    }
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        .frame(minWidth: 300)
        .fixedSize(horizontal: false, vertical: true)
        #else
        // Closer together, so the time left below the wheel fits the iPhone's half-height sheet.
        .listSectionSpacing(.compact)
        .contentMargins(.top, 0, for: .scrollContent)
        #endif
    }

    /// Hour and minute in the system's 12- or 24-hour format.
    private var endTimePicker: some View {
        DatePicker("End Time", selection: $timeOfDay, displayedComponents: .hourAndMinute)
            #if os(iOS)
            // A wheel like the duration's, so the sheet keeps its shape between the two.
            .datePickerStyle(.wheel)
            .labelsHidden()
            .frame(maxWidth: .infinity)
            #endif
    }

    /// "43 minutes left": the duration the chosen time of day gives, so a wrong entry or a
    /// time that already means tomorrow is noticed.
    private func timeLeft(at now: Date) -> String {
        let end = TimerEndTime.nextOccurrence(ofTimeOfDay: timeOfDay, after: now)
        let duration = Duration.seconds(TimerEndTime.minutesLeft(until: end, at: now) * 60)
            .formatted(.units(allowed: [.hours, .minutes], width: .wide))
        return String(localized: "\(duration) left", comment: "Set Timer sheet: the time until the chosen end time, e.g. “43 minutes left”")
    }

    private func confirm() {
        switch kind {
        case .duration: apply(components.totalSeconds)
        case .endTime: endTime?.apply(TimerEndTime.nextOccurrence(ofTimeOfDay: timeOfDay, after: .now))
        }
    }
}

#if os(macOS)
/// Text fields with steppers for hours, minutes and seconds.
private struct DurationFields: View {
    @Binding var components: TimerDurationComponents

    var body: some View {
        field("Hours", value: $components.hours, range: TimerDurationComponents.hourRange)
        field("Minutes", value: $components.minutes, range: TimerDurationComponents.minuteRange)
        field("Seconds", value: $components.seconds, range: TimerDurationComponents.secondRange)
    }

    private func field(_ title: LocalizedStringKey, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        let clamped = Binding(
            get: { value.wrappedValue },
            set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) }
        )
        // A text binding updates on every keystroke, so Return or Set right after typing
        // applies the typed number (a value-format field only commits when editing ends).
        let text = Binding(
            get: { String(clamped.wrappedValue) },
            set: { clamped.wrappedValue = Int($0.filter(\.isNumber)) ?? 0 }
        )
        return LabeledContent(title) {
            HStack {
                TextField(title, text: text)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 60)
                Stepper(title, value: clamped, in: range)
                    .labelsHidden()
            }
        }
    }
}
#else
/// Wheels for hours, minutes and seconds, like the Clock app's timer.
private struct DurationFields: View {
    @Binding var components: TimerDurationComponents

    var body: some View {
        HStack(spacing: 0) {
            wheel("Hours", value: $components.hours, range: TimerDurationComponents.hourRange)
            wheel("Minutes", value: $components.minutes, range: TimerDurationComponents.minuteRange)
            wheel("Seconds", value: $components.seconds, range: TimerDurationComponents.secondRange)
        }
    }

    private func wheel(_ title: LocalizedStringKey, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        VStack {
            Text(title)
                .font(.headline)
                .accessibilityHidden(true)
            Picker(title, selection: value) {
                ForEach(range, id: \.self) { number in
                    Text(number, format: .number).tag(number)
                }
            }
            .pickerStyle(.wheel)
            .labelsHidden()
        }
    }
}
#endif
