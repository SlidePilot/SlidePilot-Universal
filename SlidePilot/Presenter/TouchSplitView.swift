#if os(iOS)
import SlidePilotCore
import SwiftUI

/// Two columns with a draggable separator for iPad and iPhone (LAY-03).
///
/// Custom UI (ADR 0010): iPadOS has no resizable split view for arbitrary content
/// (`NavigationSplitView` only offers fixed sidebar widths). The separator is a system
/// separator line with a grip like the system's drag handles; it works with touch, the
/// pointer and VoiceOver. In portrait windows and when the columns do not fit side by side,
/// they stack vertically and the same separator moves the border between the two rows. The
/// rows have their own stored position, so the side-by-side one stays unchanged (#256).
struct TouchSplitView<Leading: View, Trailing: View>: View {
    /// The leading column's share of the width side by side.
    let fraction: Double
    /// The top row's share of the height while stacked.
    let stackedFraction: Double
    /// Called with the new fraction and whether it belongs to the stacked rows.
    let onDrag: (_ fraction: Double, _ stacked: Bool) -> Void
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    private let lineWidth: CGFloat = 1

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            if !PresenterSplit.stacksVertically(width: width, height: height, separatorWidth: lineWidth) {
                HStack(spacing: 0) {
                    leading
                        .frame(width: PresenterSplit.leadingWidth(fraction: fraction, width: width, separatorWidth: lineWidth))
                    SplitHandle(axis: .vertical, lineWidth: lineWidth, fraction: fraction) { leadingWidth in
                        onDrag(PresenterSplit.fraction(leadingWidth: leadingWidth, width: width, separatorWidth: lineWidth), false)
                    } adjust: { step in
                        let current = PresenterSplit.leadingWidth(fraction: fraction, width: width, separatorWidth: lineWidth)
                        onDrag(PresenterSplit.fraction(leadingWidth: current + step * width, width: width, separatorWidth: lineWidth), false)
                    }
                    // Above the trailing column, so its touch area wins over the slot.
                    .zIndex(1)
                    trailing
                        .frame(maxWidth: .infinity)
                }
            } else {
                let topHeight = PresenterSplit.topHeight(fraction: stackedFraction, height: height, separatorWidth: lineWidth)
                VStack(spacing: 0) {
                    leading
                        .frame(height: topHeight)
                    // The value is the row's real share, also where the minimum height limits it.
                    SplitHandle(
                        axis: .horizontal, lineWidth: lineWidth,
                        fraction: PresenterSplit.fraction(topHeight: topHeight, height: height, separatorWidth: lineWidth)
                    ) { topHeight in
                        onDrag(PresenterSplit.fraction(topHeight: topHeight, height: height, separatorWidth: lineWidth), true)
                    } adjust: { step in
                        onDrag(PresenterSplit.fraction(topHeight: topHeight + step * height, height: height, separatorWidth: lineWidth), true)
                    }
                    // Above the bottom row, so its touch area wins over the slot.
                    .zIndex(1)
                    trailing
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .coordinateSpace(.named(SplitHandle.space))
    }
}

/// The separator line with a grip and a wider touch area.
private struct SplitHandle: View {
    static let space = "TouchSplitView"

    /// The line's direction: vertical between columns, horizontal between stacked rows.
    let axis: Axis
    let lineWidth: CGFloat
    let fraction: Double
    /// Called with the new leading width (top height for a horizontal line) while dragging.
    let drag: (Double) -> Void
    /// Called with ±0.05 (a share of the width or height) by VoiceOver.
    let adjust: (Double) -> Void

    /// Resets also when the system cancels the drag, which skips `onEnded`.
    @GestureState private var isDragging = false

    private var isVertical: Bool { axis == .vertical }

    var body: some View {
        Rectangle()
            .fill(.separator)
            .frame(width: isVertical ? lineWidth : nil, height: isVertical ? nil : lineWidth)
            .overlay {
                Capsule()
                    .fill(isDragging ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .frame(width: isVertical ? 6 : 44, height: isVertical ? 44 : 6)
            }
            // A 45 pt touch target around the 1 pt line (iPad minimum 44 pt).
            .frame(maxWidth: isVertical ? nil : .infinity, maxHeight: isVertical ? .infinity : nil)
            .contentShape(.interaction, Rectangle().inset(by: -22))
            // The same area for VoiceOver, so the element is not a hairline to find by touch.
            .contentShape(.accessibility, Rectangle().inset(by: -22))
            .contentShape(.hoverEffect, Capsule().inset(by: -6))
            .hoverEffect(.highlight)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                    .updating($isDragging) { _, isDragging, _ in isDragging = true }
                    .onChanged { value in
                        drag(isVertical ? value.location.x : value.location.y)
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(Text("Separator"))
            .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
            .accessibilityHint(Text("Swipe up or down to resize the slides"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjust(0.05)
                case .decrement: adjust(-0.05)
                @unknown default: break
                }
            }
    }
}
#endif
