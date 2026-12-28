#if os(iOS)
import SlidePilotCore
import SwiftUI
import UIKit

/// The notice that notes or drawings cannot be saved (NOTES-16) over the document browser, for a
/// document that closed before they were on disk. An open document window shows it itself.
struct SaveProblemLaunchHost: View {
    @Environment(OpenCompanions.self) private var companions: OpenCompanions?
    @Environment(SessionRegistry.self) private var registry: SessionRegistry?

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                if companions == nil { MissingService.report(OpenCompanions.self, in: Self.self) }
            }
            .launchAlert(for: { companions?.saveProblem(during: registry) }) { problem, close in
                let alert = UIAlertController(
                    title: String(localized: SaveProblemText.title),
                    message: String(localized: SaveProblemText.message(for: problem)),
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in
                    close()
                    companions?.saveNotice.acknowledge()
                })
                return alert
            }
    }
}
#endif
