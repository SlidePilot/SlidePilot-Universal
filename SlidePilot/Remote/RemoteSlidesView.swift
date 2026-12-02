import SlidePilotCore
import SlidePilotRemoteProtocol
import SwiftUI

/// The controlled presentation (REM-07): the slots of the presenter's layout (LAY-01 to
/// LAY-04) filled with the host's slides and notes, the host's time above them (TIME-09), and
/// the toolbar with the time, the curtain and the layout (`RemoteToolbar`).
///
/// Custom UI (ADR 0010): the slide images are the slide surface and the dot that follows a
/// remote pointer is the pointer overlay; everything else is standard or the presenter's.
struct RemoteSlidesView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.displayScale) private var displayScale
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    let control: RemoteControl
    @FocusState private var hasKeyboardFocus: Bool
    /// The host's curtain and the color the Curtain button shows next (CUR-01).
    @State private var curtainState = CurtainState()
    /// This window's copy of the remote layout in the settings, which every remote window
    /// shares (REM-07). Changes go to the settings; the model adds the menus' stacked state.
    @State private var layout = PresenterLayoutModel(store: InMemoryPresenterLayoutStore())
    /// The size of each slot's content, to request the slide images at the size of the
    /// largest slide slot.
    @State private var slotSizes: [PresenterSlot: CGSize] = [:]
    /// The Set Timer sheet of the host's time (TIME-09).
    @State private var isSettingTimer = false

    var body: some View {
        SlotArrangementView(layout: layout, padding: settings.layoutPadding.points) { kind in
            RemoteSlot(control: control, kind: kind)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { slotSizes[kind] = $0 }
                .presenterSlotTitle(title(of: kind))
        }
        // The host's time above the slots, like the presenter's (TIME-09).
        .timeDisplay(control)
        .onChange(of: imageAreaSize, initial: true) { _, size in
            guard size.width > 0, size.height > 0 else { return }
            control.setSlideAreaSize(size, scale: displayScale)
        }
        .overlay {
            if control.connection != .connected {
                ContentUnavailableView {
                    Label {
                        Text("Reconnecting…")
                    } icon: {
                        ProgressView()
                    }
                } description: {
                    Text("Keep SlidePilot open on “\(control.deviceName)”.")
                }
                .background(.background)
            }
        }
        .navigationTitle(control.state.selectedPresentation?.title ?? "")
        .navigationSubtitle(control.deviceName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            RemoteToolbar(control: control, layout: layout, curtain: curtainBinding, focus: toolbarFocus, isSettingTimer: $isSettingTimer)
        }
        // Set Timer and the Moderator menu's S, R and T, like in the presenter (TIME-02, TIME-03);
        // off while reconnecting, like the slide commands.
        .timeControls(control, isSettingTimer: $isSettingTimer, isBlocked: control.connection != .connected)
        .disabled(control.connection != .connected)
        .onChange(of: control.connection) { _, connection in
            // A lost connection would leave the open sheet disabled.
            if connection != .connected { isSettingTimer = false }
        }
        .onChange(of: curtain, initial: true) { _, newCurtain in
            curtainState.shown = Curtain(newCurtain)
        }
        .onChange(of: settings.remoteLayout, initial: true) { _, stored in
            if layout.layout != stored {
                layout.applyStoredLayout(stored)
            }
        }
        .onAppear {
            layout.onChange = { [settings] in settings.remoteLayout = $0 }
        }
        // View ▸ Arrangement and the slot toggles act on this window's layout (LAY-01, LAY-02),
        // Presentation ▸ Previous Slide and Next Slide on the host (NAV-02).
        .presenterLayoutControls(layout)
        .focusedSceneValue(\.remoteSlideNavigation, control.connection == .connected ? control : nil)
        // Clickers and keyboards: the presenter's keys (NAV-01) and B, W and "." for the
        // curtain (CUR-01).
        .focusable()
        .focusEffectDisabled()
        .focused($hasKeyboardFocus)
        .onAppear { hasKeyboardFocus = true }
        // Escape goes back to the presentations, like the back button.
        .onKeyPress(.escape) {
            control.navigate(to: [.presentations])
            return .handled
        }
        .onKeyPress(keys: SlideChangeKeys.previous) { _ in
            control.perform(.previousSlide)
            return .handled
        }
        .onKeyPress(keys: SlideChangeKeys.next) { _ in
            control.perform(.nextSlide)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "bw."), phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            toggleCurtain(press.characters == "w" ? .white : .black)
            return .handled
        }
    }

    private var curtain: RemoteCurtain { control.state.status?.curtain ?? .none }

    /// The presenter's Curtain button drives the host's curtain (CUR-01, REM-07; product-owner
    /// decision 2026-11-25, #189). What is shown is what the host reported last, so a color
    /// chosen on the host counts too; a color picked here while the curtain is hidden is
    /// remembered here until it is shown.
    private var curtainBinding: Binding<CurtainState> {
        Binding {
            curtainState
        } set: { newState in
            if newState.shown != curtainState.shown {
                control.perform(.setCurtain(RemoteCurtain(newState.shown)))
            }
            if !curtainState.shown.isShown {
                curtainState.setColor(newState.color)
            }
        }
    }

    private func toggleCurtain(_ color: RemoteCurtain) {
        control.perform(.setCurtain(curtain == color ? .none : color))
    }

    /// Like the presenter's: compact sizes move Layout to the overflow menu.
    private var toolbarFocus: PresenterToolbarFocus {
        #if os(iOS)
        horizontalSizeClass == .compact || verticalSizeClass == .compact ? .compact : .none
        #else
        .none
        #endif
    }

    /// The slot titles of the presenter, with the host's counter (LAY-10).
    private func title(of kind: PresenterSlot) -> PresenterSlotTitle {
        switch kind {
        case .current:
            .current(control.state.status?.displayedCounter ?? SlideCounter(number: 1, count: 1))
        case .next:
            control.state.status.map { $0.slideIndex >= $0.slideCount - 1 } == true ? .endOfPresentation : .next
        case .notes:
            .notes
        }
    }

    /// The largest visible slide slot; the notes slot only when it is the only one.
    private var imageAreaSize: CGSize {
        let visible = layout.layout.visibleSlots
        let slideSlots = visible.filter { $0 != .notes }
        let sizes = (slideSlots.isEmpty ? visible : slideSlots).compactMap { slotSizes[$0] }
        return sizes.max { $0.width * $0.height < $1.width * $1.height } ?? .zero
    }
}

extension FocusedValues {
    /// The focused remote window, for Presentation ▸ Previous Slide and Next Slide (REM-07).
    @Entry var remoteSlideNavigation: RemoteControl?
}

extension RemoteControl {
    func showNextSlide() { perform(.nextSlide) }
    func showPreviousSlide() { perform(.previousSlide) }
}

/// The content of one slot of the remote's layout.
private struct RemoteSlot: View {
    let control: RemoteControl
    let kind: PresenterSlot

    var body: some View {
        switch kind {
        case .current: RemoteCurrentSlide(control: control)
        case .next: RemoteNextSlide(control: control)
        case .notes: RemoteNotesPane(control: control)
        }
    }
}

/// The current slide: swipe to change slides, pinch to zoom and drag to pan a zoomed slide,
/// double tap and drag for the pointer (REM-07). VoiceOver changes slides with the
/// adjustable action.
private struct RemoteCurrentSlide: View {
    let control: RemoteControl
    @State private var zoom = 1.0
    @State private var zoomAnchor = UnitPoint.center
    @GestureState private var pinch = 1.0
    /// How far a zoomed slide is moved, without the running pan.
    @State private var pan = CGSize.zero
    @State private var panDrag = CGSize.zero
    @State private var isPanning = false
    @State private var imageSize = CGSize.zero
    /// Where the controller's pointer is, while it moves.
    @State private var pointer: CGPoint?

    var body: some View {
        RemoteSlideImage(image: control.slides?.current, isLoading: control.slides == nil, aspectRatio: aspectRatio)
            .overlay { curtainOverlay }
            .overlay(alignment: .topLeading) {
                if let pointer {
                    // Shows where the pointer is on the host.
                    Circle()
                        .fill(.red)
                        .frame(width: 14, height: 14)
                        .offset(x: pointer.x - 7, y: pointer.y - 7)
                        .accessibilityHidden(true)
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { imageSize = $0 }
            .contentShape(.rect)
            .gesture(drag)
            .simultaneousGesture(magnify)
            .scaleEffect(zoom * pinch, anchor: zoomAnchor)
            .offset(clampedPan(CGSize(width: pan.width + panDrag.width, height: pan.height + panDrag.height)))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            // Measured outside the zoomed slide, so the slide follows the finger.
            .simultaneousGesture(panGesture)
            .onChange(of: control.slides?.slideIndex) {
                zoom = 1
                pan = .zero
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Current Slide"))
            .accessibilityValue(slideValue)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: control.perform(.nextSlide)
                case .decrement: control.perform(.previousSlide)
                @unknown default: break
                }
            }
            .accessibilityAction(named: Text("Next Slide")) { control.perform(.nextSlide) }
            .accessibilityAction(named: Text("Previous Slide")) { control.perform(.previousSlide) }
    }

    private var aspectRatio: CGFloat? {
        control.slides?.current.map { CGFloat($0.width) / CGFloat(max($0.height, 1)) }
    }

    private var slideValue: Text {
        guard let status = control.state.status else { return Text(verbatim: "") }
        return status.displayedCounter.slideText
    }

    @ViewBuilder private var curtainOverlay: some View {
        switch control.state.status?.curtain ?? .none {
        case .none:
            EmptyView()
        case .black:
            // What the audience sees: the slide surface shows the curtain's color.
            Color.black.opacity(0.85)
                .overlay { Label("Black Screen", systemImage: "rectangle.fill").foregroundStyle(.white) }
        case .white:
            Color.white.opacity(0.85)
                .overlay { Label("White Screen", systemImage: "rectangle").foregroundStyle(.black) }
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard !isPanning else { return }
                control.touchMoved(start: value.startLocation, location: value.location, time: value.time, slideSize: imageSize)
                pointer = control.isMovingPointer ? clamped(value.location) : nil
            }
            .onEnded { value in
                control.touchEnded(start: value.startLocation, location: value.location, time: value.time)
                pointer = nil
            }
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in
                state = value.magnification
            }
            .onChanged { value in
                if pinch == 1 {
                    zoomAnchor = value.startAnchor
                    control.cancelTouch()
                    pointer = nil
                }
            }
            .onEnded { value in
                zoom = min(max(zoom * value.magnification, 1), 5)
                pan = clampedPan(pan)
            }
    }

    /// A zoomed slide moves with a drag that does not move the pointer; the drag is then no
    /// swipe.
    private var panGesture: some Gesture {
        DragGesture(minimumDistance: RemoteGestureInterpreter.tapMovement, coordinateSpace: .global)
            .onChanged { value in
                guard zoom > 1, !control.isMovingPointer else { return }
                if !isPanning {
                    isPanning = true
                    control.cancelTouch()
                    pointer = nil
                }
                panDrag = value.translation
            }
            .onEnded { _ in
                guard isPanning else { return }
                pan = clampedPan(CGSize(width: pan.width + panDrag.width, height: pan.height + panDrag.height))
                panDrag = .zero
                isPanning = false
            }
    }

    /// Keeps the zoomed slide covering its area.
    private func clampedPan(_ offset: CGSize) -> CGSize {
        let scale = zoom * pinch
        guard scale > 1 else { return .zero }
        func clamp(_ value: CGFloat, length: CGFloat, anchor: CGFloat) -> CGFloat {
            let lower = length * (1 - scale) * (1 - anchor)
            let upper = length * (scale - 1) * anchor
            return min(max(value, lower), upper)
        }
        return CGSize(
            width: clamp(offset.width, length: imageSize.width, anchor: zoomAnchor.x),
            height: clamp(offset.height, length: imageSize.height, anchor: zoomAnchor.y)
        )
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), imageSize.width), y: min(max(point.y, 0), imageSize.height))
    }
}

/// The next slide; black after the last slide, like the presenter (REM-04).
private struct RemoteNextSlide: View {
    let control: RemoteControl

    var body: some View {
        let slides = control.slides
        let isEnd = slides != nil && slides?.next == nil
        RemoteSlideImage(image: slides?.next, isLoading: slides == nil, aspectRatio: slides?.current.map { CGFloat($0.width) / CGFloat(max($0.height, 1)) })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Next Slide"))
            .accessibilityValue(isEnd ? Text("End of presentation") : Text(verbatim: ""))
            // Slide changes work on every slot, as in the presenter (NAV-01), also when no
            // slot shows the current slide.
            .remoteSlideChangeSwipe(control)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: control.perform(.nextSlide)
                case .decrement: control.perform(.previousSlide)
                @unknown default: break
                }
            }
    }
}

/// The notes of the current slide: the notes half in split notes mode, then the text.
private struct RemoteNotesPane: View {
    let control: RemoteControl

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let notesImage = control.slides?.notes {
                    Image(decorative: notesImage, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                }
                if let notes = control.notes {
                    Text(notes)
                        .textSelection(.enabled)
                } else if control.slides?.notes == nil {
                    Text("No Notes")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Notes"))
        .remoteSlideChangeSwipe(control)
    }
}

private extension View {
    /// A horizontal swipe changes slides: left for the next slide, right for the previous
    /// one, like on the current slide (REM-07). The current slide has its own, which also
    /// handles the pointer and the zoom.
    func remoteSlideChangeSwipe(_ control: RemoteControl) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: RemoteGestureInterpreter.tapMovement)
                .onEnded { value in
                    let dx = value.translation.width
                    guard abs(dx) >= RemoteGestureInterpreter.swipeDistance,
                          abs(dx) > abs(value.translation.height) else { return }
                    control.perform(dx < 0 ? .nextSlide : .previousSlide)
                }
        )
    }
}

/// One slide image fitted into its slot. Black without an image (after the last slide);
/// a spinner while the first images load.
private struct RemoteSlideImage: View {
    let image: CGImage?
    let isLoading: Bool
    let aspectRatio: CGFloat?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .slideOutline()
            } else if isLoading {
                Rectangle()
                    .fill(.quaternary)
                    .overlay { ProgressView() }
            } else {
                // The slide surface after the last slide (black, as in the presenter).
                Color.black
            }
        }
        .aspectRatio(aspectRatio ?? 4 / 3, contentMode: .fit)
    }
}
