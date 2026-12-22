import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// One thumbnail with its number, in the list on the leading side,
/// in the grid below (LAY-11).
struct ThumbnailRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let cache: RenderCache
    let drawings: DocumentDrawings
    /// The audience's half with split notes (NOTES-02).
    let region: PageRegion
    let style: NavigatorStyle
    let page: Int
    let pageCount: Int
    /// The slide numbers the audience sees, shown instead of the page number (NAV-10).
    let numbers: SlideNumbers?
    /// The slide on screen: a frame in the accent color around the thumbnail.
    let isCurrent: Bool
    /// The page typed in the page field or the highlighted match, which Return shows: a
    /// lighter, dashed frame, so it differs from the current slide in more than color.
    let isHighlighted: Bool

    var body: some View {
        Group {
            if isNumberBelow {
                VStack(spacing: 2) {
                    thumbnail
                    number
                }
            } else {
                // The frame's inset is the only gap needed between number and slide.
                HStack(alignment: .bottom, spacing: Self.frameInset) {
                    number
                    thumbnail
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        // With the total: the lazy stack only holds the rows near the visible ones, so
        // VoiceOver cannot count them.
        .accessibilityLabel(SlideCounter(page: page, pageCount: pageCount, numbers: numbers).slideText)
        .accessibilityValue(accessibilityValue)
        // Only the slide on screen; the highlighted one says so in its value.
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    /// Whether Return shows this slide, and its page label.
    private var accessibilityValue: Text {
        let label = pageLabel.map { Text("Page label \($0)") }
        switch (isHighlighted, label) {
        case (true, let label?): return Text("\(Text("Highlighted")), \(label)")
        case (true, nil): return Text("Highlighted")
        case (false, let label?): return label
        case (false, nil): return Text(verbatim: "")
        }
    }

    /// The label on this page when the spoken slide number does not say it, as it is not a number.
    private var pageLabel: String? {
        numbers.flatMap { $0.counter(ofPage: page) == nil ? $0.text(ofPage: page) : nil }
    }

    /// In the list at the accessibility text sizes as well: next to a thumbnail in a narrow
    /// sidebar the build step would be cut off.
    private var isNumberBelow: Bool { style == .grid || dynamicTypeSize.isAccessibilitySize }

    private var number: some View {
        ZStack(alignment: .trailing) {
            // As wide as the largest number, so all thumbnails line up.
            if !isNumberBelow {
                ForEach(numbers?.widest ?? [pageCount.formatted()], id: \.self, content: Text.init)
                    .hidden()
            }
            Text(numbers?.text(ofPage: page) ?? (page + 1).formatted())
        }
            .lineLimit(1)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }

    private var thumbnail: some View {
        SlideThumbnail(cache: cache, page: page, region: region)
            .drawingOverlay(drawings, page: page, section: region.drawingSection)
            // The frame sits just outside the thumbnail, so it grows with it.
            .padding(Self.frameInset)
            .overlay {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(.tint, lineWidth: Self.frameInset)
                } else if isHighlighted {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(
                        .tint.secondary,
                        style: StrokeStyle(lineWidth: Self.frameInset, dash: [Self.frameInset * 2, Self.frameInset])
                    )
                }
            }
            // The number next to it sits a little above the slide's bottom edge (not the
            // frame's): flush with it, it looks as if it hangs below.
            .alignmentGuide(.bottom) { $0[.bottom] - Self.frameInset - Self.numberLift }
    }

    /// The width of the frame around the current slide, kept free around every thumbnail.
    private nonisolated static let frameInset: CGFloat = 3

    /// How far the number in the list sits above the slide's bottom edge.
    private nonisolated static let numberLift: CGFloat = 1
}
