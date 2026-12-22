import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// The presenter's slots in the session's arrangement (LAY-01 to LAY-03); the arrangement
/// itself is `SlotArrangementView`, shared with the remote.
struct PresenterLayoutView: View {
    let session: PresentationSession

    /// Optional, so snapshots and previews without settings use the default.
    @Environment(AppSettings.self) private var settings: AppSettings?

    @Environment(\.presenterToolbarRules) private var rules

    /// The space around each slot, from the Layout settings (LAY-04).
    private var padding: CGFloat { (settings?.layoutPadding ?? .default).points }

    private var layout: PresenterLayoutModel { session.layout }

    var body: some View {
        if session.drawing.isActive {
            DrawModeSlot(
                title: .current(session.slideCounter), isPhone: rules.isPhone
            ) {
                drawingSurface
            }
        } else {
            SlotArrangementView(layout: layout, padding: padding, cell: FinishesNotesEditingOnTap(notes: session.notes)) { kind in
                PresenterSlotView(session: session, kind: kind)
                    .presenterSlotTitle(kind, position: session.position, numbers: session.slideNumbers)
            }
        }
    }

    /// The current slide with the editable drawing on top (DRAW-01). Links are off, the
    /// canvas covers them anyway.
    private var drawingSurface: some View {
        SlideSurface(
            cache: session.cache, page: session.currentPage, region: session.audienceRegion, role: .current,
            zoom: session.zoom.current, numbers: session.slideNumbers
        )
            .overlay {
                EditableDrawingLayer(
                    model: session.drawing.tools, page: session.currentPage, section: session.audienceRegion.drawingSection,
                    zoom: session.zoom.current,
                    // The key rules: Esc ends a break first, then draw mode (CUR-04, DRAW-01).
                    onEscape: { _ = session.handleKey(.escape, in: .presenter) }
                )
                    // The white canvas would hide the slide's hairline.
                    .slideOutline(session.drawing.drawings.drawing(onPage: session.currentPage).background == .white)
            }
            // The audience still sees where the presenter is about to draw (PTR-01).
            .presenterPointer(session)
            // Slides change in draw mode (NAV-04), and VoiceOver has no two-finger swipe.
            // Before the zoom's button, which must not become adjustable.
            .currentSlideNavigationForVoiceOver(session)
            .audienceZoomInput(session, on: .currentSlide)
            // Two fingers change slides here, where one finger draws (NAV-01).
            .twoFingerSwipes(session)
    }
}

/// The place of the slide in draw mode, in the presenter and on the remote: it replaces the
/// arrangement with the current slide only (LAY-08, REM-08).
struct DrawModeSlot<Slide: View>: View {
    let title: PresenterSlotTitle
    let isPhone: Bool
    @ViewBuilder let slide: Slide

    @Environment(AppSettings.self) private var settings: AppSettings?

    private var padding: LayoutPadding { settings?.layoutPadding ?? .default }

    var body: some View {
        if isPhone {
            // More room for the slide (DRAW-12): no title, and a smaller margin that counts
            // from the screen edge. The slide stays inside the safe area.
            GeometryReader { proxy in
                slide
                    .padding(margins(inside: proxy.safeAreaInsets))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            slide
                .presenterSlotTitle(title)
                .padding(padding.points)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func margins(inside safeArea: EdgeInsets) -> EdgeInsets {
        let padding = padding.whileDrawing(onPhone: isPhone)
        return EdgeInsets(
            top: padding.points(insideSafeAreaInset: safeArea.top),
            leading: padding.points(insideSafeAreaInset: safeArea.leading),
            bottom: padding.points(insideSafeAreaInset: safeArea.bottom),
            trailing: padding.points(insideSafeAreaInset: safeArea.trailing)
        )
    }
}

/// The Mac columns host their own views, outside the window's tap area, so each slot
/// finishes the notes editing itself.
private struct FinishesNotesEditingOnTap: ViewModifier {
    let notes: NotesModel

    func body(content: Content) -> some View {
        content.finishesNotesEditingOnTap(notes)
    }
}

/// One slot. It reads the session itself, so every visible slot follows slide changes,
/// also when the current slide is hidden.
private struct PresenterSlotView: View {
    let session: PresentationSession
    let kind: PresenterSlot

    var body: some View {
        switch kind {
        case .current:
            SlideSurface(
                cache: session.cache, page: session.currentPage, region: session.audienceRegion, role: .current,
                pageLinkAction: session.showPage, zoom: session.zoom.current, numbers: session.slideNumbers
            )
                .drawingOverlay(
                    session.drawing.drawings, page: session.currentPage, section: session.audienceRegion.drawingSection,
                    zoom: session.zoom.current
                )
                .presenterPointer(session)
                // Before the zoom's button, which must not become adjustable.
                .currentSlideNavigationForVoiceOver(session)
                .audienceZoomInput(session, on: .currentSlide)
                // Two fingers go frame by frame (NAV-10).
                .twoFingerSwipes(session)
                .finishesNotesEditing(session)
                .curtainDoubleTap(session)
        case .next:
            NextSlidePreview(
                cache: session.cache, currentPage: session.currentPage, region: session.audienceRegion,
                pageLinkAction: session.showPage, drawings: session.drawing.drawings, numbers: session.slideNumbers
            )
                .slideNavigationForVoiceOver(session)
                .finishesNotesEditing(session)
        case .notes:
            if let region = session.splitNotesRegion {
                // The notes half of the current page (NOTES-01, NOTES-02); the drawing
                // belongs to the audience's half, so none is shown here.
                SlideSurface(
                    cache: session.cache, page: session.currentPage, region: region, role: .notes,
                    pageLinkAction: session.showPage, numbers: session.slideNumbers
                )
                    .slideNavigationForVoiceOver(session)
            } else if session.notesDisplay.showsEmbeddedNotes {
                EmbeddedNotesView(session: session)
            } else {
                NotesEditor(session: session)
            }
        }
    }
}

private extension View {
    /// A click or tap on a slide finishes editing the notes (NOTES-04); links still work.
    /// Only while editing: otherwise the gesture would keep a Mac click from giving the
    /// keyboard to the slides.
    func finishesNotesEditing(_ session: PresentationSession) -> some View {
        simultaneousGesture(
            TapGesture().onEnded { session.notes.finishEditing() },
            isEnabled: session.notes.isEditing
        )
    }

    /// VoiceOver users without a keyboard swipe up or down on a slide to change slides.
    /// "Next" counts like the key and may start the time (TIME-05).
    func slideNavigationForVoiceOver(_ session: PresentationSession) -> some View {
        accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: session.nextSlideCommand()
            case .decrement: session.showPreviousPage()
            @unknown default: break
            }
        }
    }

    /// The current slide also names the actions, like the remote's current slide (REM-07),
    /// where the adjustable action is easy to miss among the zoom and curtain actions.
    func currentSlideNavigationForVoiceOver(_ session: PresentationSession) -> some View {
        slideNavigationForVoiceOver(session)
            .accessibilityAction(named: Text("Next Slide")) { session.nextSlideCommand() }
            .accessibilityAction(named: Text("Previous Slide")) { session.showPreviousPage() }
    }
}
