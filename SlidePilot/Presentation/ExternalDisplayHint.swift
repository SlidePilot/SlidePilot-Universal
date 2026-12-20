#if os(iOS)
import SlidePilotCore
import SwiftUI
import TipKit
import UIKit

/// Tells first-time users how to present on a second screen (#82): apps cannot start
/// Screen Mirroring, users start it in Control Center. Invalidated when it is dismissed,
/// when the status button is tapped or once an external display connects.
struct ExternalDisplayTip: Tip {
    var title: Text { Text("Present on a second screen") }
    var message: Text? { Text("Connect a display, or start Screen Mirroring in Control Center.") }
    var image: Image? { Image(systemName: ExternalDisplayStatusButton.mirroringSymbol) }
}

extension View {
    /// Adds the tips above the slides: this one, then the pointer gesture's (PTR-01), and the
    /// curtain double tap's (CUR-06) once the curtain was first turned on, before the others.
    /// The external-display status button is in `PresenterToolbar`. Inline, because a popover
    /// tip on a toolbar item of a document window is never shown (iPadOS 27 simulator) and a
    /// popover on the slide would swallow the first swipe; a tip takes no space once it is
    /// invalidated.
    func externalDisplayHint(_ session: PresentationSession) -> some View {
        modifier(ExternalDisplayHintModifier(session: session))
    }
}

private struct ExternalDisplayHintModifier: ViewModifier {
    let session: PresentationSession
    @Environment(\.presenterMakesRoomForDrawing) private var makesRoomForDrawing
    /// Whether the display tip is gone, so the pointer tip may show (one tip at a time).
    @State private var displayTipIsDone = false
    /// Whether the curtain tip may show; it comes first, right after the curtain was turned on.
    @State private var showsCurtainTip = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top) {
                // Drawing keeps the room for the slide (#152).
                if !makesRoomForDrawing {
                    Group {
                        if showsCurtainTip {
                            TipView(CurtainDoubleTapTip())
                        } else if displayTipIsDone {
                            TipView(TouchPointerTip(mentionsShowPointer: UIDevice.current.userInterfaceIdiom == .pad))
                        } else {
                            TipView(ExternalDisplayTip())
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .task {
                for await status in ExternalDisplayTip().statusUpdates {
                    if case .invalidated = status { displayTipIsDone = true }
                }
            }
            .task {
                for await shouldDisplay in CurtainDoubleTapTip().shouldDisplayUpdates {
                    showsCurtainTip = shouldDisplay
                }
            }
            // Here, not at the Curtain button: in the iPhone's overflow menu the button
            // is not in the view tree.
            .onChange(of: session.curtainState.isOn) { _, isOn in
                if isOn { CurtainDoubleTapTip.curtainTurnedOn.sendDonation() }
            }
    }
}

/// Explains how to connect an external display, so the hint can be found again after the
/// tip is gone. `PresenterToolbar` hides it while a display is connected.
///
/// The explanation is a popover while the button is in the bar, also in compact height (a
/// large iPhone in landscape), where the system would otherwise show a full-screen page.
/// From the overflow menu it is a sheet as tall as its text: the menu is gone once the
/// button is tapped, and a popover without its anchor crashes.
struct ExternalDisplayStatusButton: View {
    /// The symbol Control Center uses for Screen Mirroring, so users recognize it.
    /// Nonisolated, because the tip's requirements are.
    nonisolated static let mirroringSymbol = "rectangle.on.rectangle"

    /// Whether the button is in the bar rather than the overflow menu (`ToolbarRules`).
    let isInBar: Bool
    @State private var showsExplanation = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private let tip = ExternalDisplayTip()

    var body: some View {
        Button("External Display", systemImage: Self.mirroringSymbol) {
            tip.invalidate(reason: .actionPerformed)
            showsExplanation = true
        }
        .queuedPresentation($showsExplanation) { view, isPresented in
            view.popover(isPresented: isPresented) {
                // A sheet in compact height fills the screen and ignores its height, so it
                // needs a close button (iPhone in landscape, from the overflow menu).
                ExternalDisplayExplanation(showsCloseButton: !isInBar && verticalSizeClass == .compact)
                    .presentationCompactAdaptation(isInBar ? .popover : .sheet)
            }
        }
    }
}

private struct ExternalDisplayExplanation: View {
    let showsCloseButton: Bool
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var idealWidth = 320
    /// The text's height, so the compact sheet fits it.
    @State private var height: CGFloat = 0
    /// Between the title and the message.
    @ScaledMetric(relativeTo: .body) private var titleSpacing = 8
    /// Around the text, so it keeps clear of the sheet's rounded corners. The top also
    /// leaves room for the drag indicator.
    @ScaledMetric(relativeTo: .body) private var horizontalPadding = 24
    @ScaledMetric(relativeTo: .body) private var topPadding = 28
    @ScaledMetric(relativeTo: .body) private var bottomPadding = 24

    var body: some View {
        if showsCloseButton {
            NavigationStack {
                explanation
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(role: .close) { dismiss() }
                        }
                    }
            }
        } else {
            explanation
        }
    }

    private var explanation: some View {
        // Scrolls when the text is taller than the sheet can get (large text, landscape).
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(idealWidth: idealWidth, idealHeight: height)
        // Popovers ignore detents.
        .presentationDetents(height > 0 ? [.height(height)] : [.medium])
        .presentationDragIndicator(.visible)
    }

    private var content: some View {
        // The same text as the tip.
        Label {
            VStack(alignment: .leading, spacing: titleSpacing) {
                ExternalDisplayTip().title
                    .font(.headline)
                ExternalDisplayTip().message
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: ExternalDisplayStatusButton.mirroringSymbol)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, horizontalPadding)
        .padding(.top, topPadding)
        .padding(.bottom, bottomPadding)
    }
}
#endif
