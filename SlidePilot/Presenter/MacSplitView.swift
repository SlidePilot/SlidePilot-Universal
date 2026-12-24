#if os(macOS)
import AppKit
import SlidePilotCore
import SwiftUI

/// Two columns with a draggable separator, backed by `NSSplitView` (LAY-03).
///
/// SwiftUI's `HSplitView` looks the same but cannot set or report the separator position,
/// which the layout stores (LAY-05). This wrapper keeps the system separator and only adds
/// that: the stored fraction is applied on changes and window resizing, and the user's drags
/// are reported back. Both columns are at least `PresenterSplit.minimumColumnWidth` wide.
struct MacSplitView<Leading: View, Trailing: View>: NSViewRepresentable {
    /// The leading column's share of the width.
    let fraction: Double
    let onDrag: (Double) -> Void
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    func makeNSView(context: Context) -> FractionSplitView {
        let splitView = FractionSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = context.coordinator
        // Frame-based: with arranged subviews, Auto Layout would move the
        // separator by holding priority and undo the stored position.
        splitView.addSubview(column(leading, context.environment))
        splitView.addSubview(column(trailing, context.environment))
        return splitView
    }

    func updateNSView(_ splitView: FractionSplitView, context: Context) {
        context.coordinator.onDrag = onDrag
        (splitView.subviews[0] as? NSHostingView<Column<Leading>>)?.rootView = Column(content: leading, environment: context.environment)
        (splitView.subviews[1] as? NSHostingView<Column<Trailing>>)?.rootView = Column(content: trailing, environment: context.environment)
        splitView.fraction = fraction
    }

    /// The split view sizes the columns; their content does not push back.
    private func column<Content: View>(_ content: Content, _ environment: EnvironmentValues) -> NSHostingView<Column<Content>> {
        let view = NSHostingView(rootView: Column(content: content, environment: environment))
        view.sizingOptions = []
        return view
    }

    /// A column with the split view's environment. A hosting view made here starts a view
    /// tree of its own and is not guaranteed to inherit it; the slots read the app's objects
    /// (settings, linked files) as optional values, so a gap would go unnoticed.
    struct Column<Content: View>: View {
        let content: Content
        let environment: EnvironmentValues

        var body: some View {
            content.environment(\.self, environment)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onDrag: onDrag)
    }

    final class Coordinator: NSObject, NSSplitViewDelegate {
        var onDrag: (Double) -> Void

        init(onDrag: @escaping (Double) -> Void) {
            self.onDrag = onDrag
        }

        func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            max(proposedMinimumPosition, PresenterSplit.minimumColumnWidth)
        }

        func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            min(proposedMaximumPosition, splitView.bounds.width - splitView.dividerThickness - PresenterSplit.minimumColumnWidth)
        }

        /// Window resizing keeps the separator at the stored share of the width.
        func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
            (splitView as? FractionSplitView)?.applyFraction()
        }

        func splitViewDidResizeSubviews(_ notification: Notification) {
            // AppKit names the divider only when the user drags it, not on window resizing
            // or `setPosition`.
            guard notification.userInfo?["NSSplitViewDividerIndex"] != nil,
                  let splitView = notification.object as? FractionSplitView,
                  let leading = splitView.subviews.first
            else { return }
            let fraction = PresenterSplit.fraction(
                leadingWidth: leading.frame.width,
                width: splitView.bounds.width,
                separatorWidth: splitView.dividerThickness
            )
            splitView.fraction = fraction
            onDrag(fraction)
        }
    }
}

/// An `NSSplitView` that keeps its separator at `fraction` of the width.
final class FractionSplitView: NSSplitView {
    var fraction: Double = 0.5 {
        didSet {
            if fraction != oldValue { applyFraction() }
        }
    }

    /// Lays out both columns for `fraction`, keeping each at least the minimum width.
    func applyFraction() {
        guard subviews.count == 2 else { return }
        let width = bounds.width
        let leading = PresenterSplit.leadingWidth(fraction: fraction, width: width, separatorWidth: dividerThickness).rounded()
        let trailingX = leading + dividerThickness
        subviews[0].frame = CGRect(x: 0, y: 0, width: leading, height: bounds.height)
        subviews[1].frame = CGRect(x: trailingX, y: 0, width: max(width - trailingX, 0), height: bounds.height)
        needsDisplay = true
    }
}
#endif
