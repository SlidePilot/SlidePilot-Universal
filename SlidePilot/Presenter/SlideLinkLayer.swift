import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// Invisible hit areas over the links of a slide (NAV-05).
///
/// Part of the slide surface (ADR 0010): links are drawn by the PDF itself, so there is no
/// system control to use. Each area shows the system's link pointer and follows the link on
/// a click or tap. Later areas are on top, matching the PDF's drawing order.
struct SlideLinkLayer: View {
    let links: [SlideLink]
    let region: PageRegion
    var zoom = SlideZoom()
    let follow: (SlideLink) -> Void
    #if os(iOS)
    @Environment(\.linkTaps) private var linkTaps
    #endif

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                if let rect = visibleRect(of: link) {
                    // A tap gesture, not a button: buttons would take the keyboard focus
                    // from the slide navigation keys.
                    Color.clear
                        .contentShape(.rect)
                        .frame(width: rect.width * size.width, height: rect.height * size.height)
                        .linkPointer()
                        .onTapGesture { tapped(link) }
                        .position(x: rect.midX * size.width, y: rect.midY * size.height)
                }
            }
        }
    }

    /// Where the link is shown, clipped to the visible part of a zoomed slide (PRE-03).
    private func visibleRect(of link: SlideLink) -> CGRect? {
        guard let rect = link.unitRect(in: region) else { return nil }
        guard zoom.isZoomed else { return rect }
        let visible = zoom.viewRect(of: rect).intersection(PageRegion.full.unitRect)
        return visible.isEmpty ? nil : visible
    }

    private func tapped(_ link: SlideLink) {
        #if os(iOS)
        // On the current slide the second touch of a double tap does not follow (PTR-01).
        if let linkTaps {
            linkTaps.follow { follow(link) }
            return
        }
        #endif
        follow(link)
    }
}

extension SlideLink {
    /// The VoiceOver action that follows this link.
    var accessibilityActionName: Text {
        switch target {
        case .page(let index): Text("Go to slide \(index + 1)")
        case .url(let url): Text("Open link \(Self.spokenName(of: url))")
        case .file(let reference): Text("Open file \(URL(filePath: reference).lastPathComponent)")
        }
    }

    /// Long tracking URLs make long VoiceOver actions: web links are named by their host,
    /// mail links by their address.
    private static func spokenName(of url: URL) -> String {
        if url.scheme == "mailto", !url.absoluteString.dropFirst("mailto:".count).isEmpty {
            return String(url.absoluteString.dropFirst("mailto:".count))
        }
        return url.host() ?? url.absoluteString
    }
}

private extension View {
    /// The pointing hand on Mac; on iPad the pointer snaps to the link area.
    @ViewBuilder
    func linkPointer() -> some View {
        #if os(macOS)
        pointerStyle(.link)
        #else
        hoverEffect(.highlight)
        #endif
    }
}
