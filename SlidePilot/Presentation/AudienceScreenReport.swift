import SlidePilotCore
import SwiftUI

extension View {
    /// Reports this view to `screens` while the audience sees it: the Mac's presentation windows
    /// for the display's sleep (SET-04), each document's presentation for iCloud sync (SYNC-02).
    /// Apply it outside `audienceTrial`: the trial puts its content back into a closed window, and
    /// that would report a screen nobody sees.
    func reportsAudienceScreen(to screens: AudienceScreens?) -> some View {
        modifier(AudienceScreenReport(screens: screens))
    }
}

private struct AudienceScreenReport: ViewModifier {
    /// `nil` while the screen shows no document.
    let screens: AudienceScreens?
    @State private var id = UUID().uuidString
    /// Where this view is reported: the iPad's external display changes to another document
    /// without a new view.
    @State private var reported: AudienceScreens?

    func body(content: Content) -> some View {
        content
            .onAppear { report(to: screens) }
            .onChange(of: screens.map(ObjectIdentifier.init)) { report(to: screens) }
            .onDisappear { report(to: nil) }
    }

    private func report(to screens: AudienceScreens?) {
        reported?.hide(id)
        screens?.show(id)
        reported = screens
    }
}
