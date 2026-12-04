#if os(macOS)
import AppKit
import SwiftUI

/// Reports whether a sheet is attached to the view's window. On the Mac, SwiftUI's sheets
/// and alerts and the Import and Export panels are all window sheets, so AppKit's sheet
/// notifications cover them with one condition.
struct AttachedModalReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView {
        ReaderView()
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: ReaderView, coordinator: ()) {
        view.stopObserving()
    }

    final class ReaderView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observations: [Task<Void, Never>] = []

        // Only listens; clicks go to the content.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            // Without a window there is no sheet; reported after the view update that moved
            // this view, which must not change state itself.
            guard let window else {
                observations = [Task { [weak self] in self?.report() }]
                return
            }
            // AppKit events of this window, not app state: the window says when a sheet
            // begins and ends. A stacked sheet attaches to the sheet, not to this window. Each
            // event reports what the window has then, so the order of the two tasks does not
            // matter; the first report covers a window that already has a sheet.
            let begins = NotificationCenter.default.notifications(named: NSWindow.willBeginSheetNotification, object: window)
            let ends = NotificationCenter.default.notifications(named: NSWindow.didEndSheetNotification, object: window)
            observations = [
                Task { [weak self] in self?.report() },
                Task { [weak self] in
                    for await _ in begins { self?.report() }
                },
                Task { [weak self] in
                    for await _ in ends { self?.report() }
                },
            ]
        }

        private func report() {
            onChange?(window?.attachedSheet != nil)
        }

        func stopObserving() {
            observations.forEach { $0.cancel() }
            observations = []
        }
    }
}
#endif
