#if os(iOS)
import SlidePilotCore
import SwiftUI
import UIKit

extension View {
    /// Shares an exported file with the system share sheet (Save to Files, AirDrop, Mail) on
    /// iPad and iPhone (NOTES-06, DRAW-10, NOTES-11). Set `file` to present it; it is `nil`
    /// again, and the temporary file removed, once the sheet is done.
    ///
    /// The sheet is presented from this view and not from the toolbar menu that started the
    /// export: on iPhone and in narrow iPad windows that menu is inside the toolbar's
    /// overflow menu, which is gone after the tap, and a `ShareLink` there has no anchor left
    /// (#255). SwiftUI has no share sheet that state can present, so this wraps
    /// `UIActivityViewController`.
    func exportShareSheet(_ file: Binding<TemporaryShareFile?>) -> some View {
        // The iPad's popover points at the trailing end of the toolbar, where the Import and
        // Export menu is.
        background(alignment: .topTrailing) {
            ShareSheetAnchor(file: file)
                .frame(width: 1, height: 1)
                .accessibilityHidden(true)
        }
    }
}

extension TemporaryShareFile {
    /// Writes the file off the main actor: an exported PDF can be large.
    @concurrent
    static func writing(_ data: Data, named fileName: String) async throws -> TemporaryShareFile {
        try write(data, named: fileName)
    }
}

private struct ShareSheetAnchor: UIViewRepresentable {
    @Binding var file: TemporaryShareFile?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard let file else { return }
        let binding = $file
        context.coordinator.share(file, from: view) {
            binding.wrappedValue = nil
        }
    }

    final class Coordinator {
        /// The file of the sheet on screen, or of the one about to be presented.
        private var current: TemporaryShareFile?
        private weak var sheet: UIActivityViewController?
        /// Between taking a file and handing its sheet to UIKit.
        private var isStarting = false

        func share(_ file: TemporaryShareFile, from anchor: UIView, onFinish: @escaping () -> Void) {
            guard file != current else { return }
            if let stale = current, !isStarting, sheet?.presentingViewController == nil {
                // UIKit refused the last presentation and only logged it: start over.
                stale.remove()
                current = nil
            }
            guard current == nil else {
                // A second export while the sheet is open (keyboard shortcut): the open sheet wins.
                file.remove()
                return
            }
            current = file
            isStarting = true
            // After the view update: presenting changes the view hierarchy.
            Task {
                await present(file, from: anchor, onFinish: onFinish)
            }
        }

        private func present(_ file: TemporaryShareFile, from anchor: UIView, onFinish: @escaping () -> Void) async {
            let finish = { [weak self] in
                self?.current = nil
                self?.isStarting = false
                onFinish()
            }
            // The topmost view controller: the settings sheet, for example, when the anchor is in it.
            guard var presenter = anchor.window?.rootViewController else {
                file.remove()
                finish()
                return
            }
            // The menu that started the export may still be closing, and UIKit refuses to present
            // during that transition: wait for it, two seconds at most.
            var waits = 0
            while let presented = presenter.presentedViewController {
                if !presented.isBeingDismissed {
                    presenter = presented
                } else if waits < 40 {
                    waits += 1
                    try? await Task.sleep(for: .milliseconds(50))
                } else {
                    break
                }
            }
            // The window closed meanwhile, or another export's share sheet is open: that one wins.
            guard anchor.window != nil, !(presenter is UIActivityViewController) else {
                file.remove()
                finish()
                return
            }
            let sheet = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = anchor
            sheet.popoverPresentationController?.sourceRect = anchor.bounds
            sheet.completionWithItemsHandler = { activity, completed, _, _ in
                // A cancelled activity (Save to Files, then Cancel) returns to the sheet, which
                // still needs the file.
                guard completed || activity == nil else { return }
                // Copy leaves a reference to the file on the pasteboard; the system clears the
                // temporary folder later.
                if activity != .copyToPasteboard {
                    file.remove()
                }
                finish()
            }
            self.sheet = sheet
            presenter.present(sheet, animated: true)
            isStarting = false
        }
    }
}
#endif
