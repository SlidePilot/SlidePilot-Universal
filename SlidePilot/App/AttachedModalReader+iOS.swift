#if os(iOS)
import SwiftUI
import UIKit

/// Reports whether a sheet, an alert or a file panel is presented over the view. UIKit dims
/// the tint of the views below every such presentation and tells each of them, so this covers
/// all of them, also those of the system, with one condition. A popover that does not dim
/// them (the share popover of Export) does not count; its Save to Files panel does.
struct AttachedModalReader: UIViewRepresentable {
    let onChange: (Bool) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    final class ReaderView: UIView {
        var onChange: ((Bool) -> Void)?
        private var isCovered = false

        override func tintColorDidChange() {
            super.tintColorDidChange()
            report()
        }

        /// A view made anew while a sheet is already presented, or one that left its window.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        private func report() {
            // The getter resolves `automatic` to the mode of the nearest superview that has one.
            let isCovered = tintAdjustmentMode == .dimmed
            guard isCovered != self.isCovered else { return }
            self.isCovered = isCovered
            // UIKit may call this inside a SwiftUI view update (a view inserted below a
            // presentation); the state changes after it.
            Task { [weak self] in self?.onChange?(isCovered) }
        }
    }
}
#endif
