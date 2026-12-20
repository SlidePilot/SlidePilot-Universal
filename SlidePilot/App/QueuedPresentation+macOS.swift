#if os(macOS)
import SwiftUI

extension View {
    /// Shows a sheet, an alert, a popover or a file dialog of SwiftUI. Nothing to queue on
    /// the Mac: AppKit shows a window's sheets one after the other instead of losing one
    /// (see the iPad and iPhone version).
    func queuedPresentation<Presented: View>(
        _ isPresented: Binding<Bool>,
        @ViewBuilder _ present: @escaping (Self, Binding<Bool>) -> Presented
    ) -> some View {
        present(self, isPresented)
    }
}
#endif
