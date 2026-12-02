import SlidePilotCore
import SwiftUI

/// The one-line title above a presenter slot (LAY-10): "Current · 7 / 18", "Next" or
/// "End of Presentation", "Notes".
struct PresenterSlotTitleView: View {
    let title: PresenterSlotTitle

    var body: some View {
        Group {
            switch title {
            case .current(let counter):
                currentTitle(counter)
                    .accessibilityLabel(currentLabel(counter))
            case .next:
                Text("Next", comment: "Title above the next-slide preview in the presenter.")
            case .endOfPresentation:
                Text("End of Presentation", comment: "Title above the next-slide preview after the last slide.")
            case .notes:
                Text("Notes")
            }
        }
            .font(Self.font)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .allowsTightening(true)
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
    }

    private func currentTitle(_ counter: SlideCounter) -> Text {
        guard let step = counter.step else { return Text("Current · \(counter.number) / \(counter.count)") }
        return Text("Current · \(counter.number) / \(counter.count) (\(step.index)/\(step.count))")
    }

    private func currentLabel(_ counter: SlideCounter) -> Text {
        guard let step = counter.step else { return Text("Current, Slide \(counter.number) of \(counter.count)") }
        return Text("Current, Slide \(counter.number) of \(counter.count), step \(step.index) of \(step.count)")
    }

    /// The Mac's footnote (10 pt) is hard to read next to the slides; callout is a step up.
    /// The iPad's footnote is already larger and follows Dynamic Type.
    private static var font: Font {
        #if os(macOS)
        .callout
        #else
        .footnote
        #endif
    }
}

extension SlideCounter {
    /// "Slide 7 of 18", with the build step if the slide has several (NAV-10).
    var slideText: Text {
        guard let step else { return Text("Slide \(number) of \(count)") }
        return Text("Slide \(number) of \(count), step \(step.index) of \(step.count)")
    }

    /// `slideText` for a VoiceOver announcement.
    var slideString: String {
        guard let step else { return String(localized: "Slide \(number) of \(count)") }
        return String(localized: "Slide \(number) of \(count), step \(step.index) of \(step.count)")
    }
}

extension View {
    /// Puts the slot's title centered above it, like the old app's label (LAY-10).
    func presenterSlotTitle(_ slot: PresenterSlot, position: DeckPosition, numbers: SlideNumbers?) -> some View {
        presenterSlotTitle(PresenterSlotTitle(slot: slot, position: position, numbers: numbers))
    }

    /// Puts `title` centered above the slot; the remote's titles come from the host (REM-07).
    func presenterSlotTitle(_ title: PresenterSlotTitle) -> some View {
        VStack(spacing: 4) {
            PresenterSlotTitleView(title: title)
            self
        }
    }

    /// The Mac presenter window's subtitle, "Slide 7 of 18" (LAY-10). The iPad has no window
    /// subtitle; the current slot's title shows the counter there.
    func presenterWindowSubtitle(_ counter: SlideCounter) -> some View {
        #if os(macOS)
        navigationSubtitle(counter.slideText)
        #else
        self
        #endif
    }
}
