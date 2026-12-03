import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// What the audience keeps seeing while the screen is frozen (CUR-05, product-owner
/// decision 2026-12-03): the slide as it was when the freeze began, with its zoom and its
/// committed drawing. New strokes, zoom changes, the pointer and the slide's videos do not
/// show until the freeze ends; a video shows the still image of the PDF.
struct FrozenSlide: Equatable {
    let page: Int
    let region: PageRegion
    let zoom: SlideZoom
    let drawing: PageDrawing
}

extension PresentationSession {
    /// The slide the audience sees now, as it is when the freeze begins.
    var liveAudienceSlide: FrozenSlide {
        FrozenSlide(
            page: currentPage,
            region: audienceRegion,
            zoom: zoom.current,
            drawing: drawing.drawings.drawing(onPage: currentPage)
        )
    }

    /// Freezes the audience screen or ends the freeze (the F key and the menus, CUR-05).
    func toggleFreeze() {
        curtainState.toggleFreeze()
    }
}

extension View {
    /// What VoiceOver says when the freeze begins and ends (CUR-05). The presenter cannot
    /// see the audience screen, so the change is announced, like the break's.
    func freezeAnnouncements(_ session: PresentationSession) -> some View {
        onChange(of: session.curtainState.isFrozen) { _, isFrozen in
            var announcement = AttributedString(
                isFrozen ? String(localized: "Screen frozen") : String(localized: "Screen unfrozen")
            )
            announcement.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(announcement).post()
        }
    }
}
