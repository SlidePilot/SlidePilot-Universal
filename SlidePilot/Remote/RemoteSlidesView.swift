import SlidePilotCore
import SlidePilotRemoteProtocol
import SwiftUI

/// The controlled presentation (REM-07): the slots of the presenter's layout (LAY-01 to
/// LAY-04) filled with the host's slides and notes, the host's time above them (TIME-09), and
/// the toolbar with the time, the curtain, Draw and the layout (`RemoteToolbar`). In draw mode
/// only the current slide with the presenter's canvas (REM-08).
///
/// Custom UI (ADR 0010): the slide images are the slide surface, the dot that follows a
/// remote pointer is the pointer overlay and the drawing is the presenter's drawing layer;
/// everything else is standard or the presenter's.
struct RemoteSlidesView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.displayScale) private var displayScale
    @Environment(\.presenterSize) private var size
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
    /// A sheet is attached to this window: it has the keys, and the commands are off.
    @State private var hasSheet = false
    /// Draw and its tools, which act on the host's drawing through `control` (REM-08).
    @State private var drawingTools: DrawingTools
    /// The size of the slide in draw mode, for the size of the images.
    @State private var drawingSlotSize = CGSize.zero

    init(control: RemoteControl) {
        self.control = control
        _drawingTools = State(initialValue: DrawingTools(control))
    }

    var body: some View {
        slots
        // The host's time above the slots, like the presenter's (TIME-09).
        .timeDisplay(control)
        .makesRoomForDrawing(control.isDrawing)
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
            RemoteToolbar(
                control: control, drawing: drawingCommands, layout: layout, curtain: curtainBinding, rules: toolbarRules,
                isSettingTimer: $isSettingTimer
            )
        }
        // Set Timer and the Tools menu's S, R and T, like in the presenter (TIME-02, TIME-03);
        // off while reconnecting, like the slide commands.
        .timeControls(control, isSettingTimer: $isSettingTimer, isBlocked: control.connection != .connected)
        .disabled(control.connection != .connected)
        .onChange(of: control.connection) { _, connection in
            if connection == .connected {
                // The disabled view gave up the keyboard.
                hasKeyboardFocus = true
            } else {
                // A lost connection would leave the open sheet disabled.
                isSettingTimer = false
            }
        }
        .onChange(of: curtain, initial: true) { _, newCurtain in
            curtainState.apply(newCurtain)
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
        .focusedSceneValue(\.windowCommands, WindowCommands(
            rules: CommandRules(
                window: .remote, text: opensSheet ? .sheet : .none, isDrawing: control.isDrawing,
                isConnected: control.connection == .connected, hasDrawing: control.canDraw
            ),
            remote: control,
            drawing: drawingCommands
        ))
        // The zoom follows the host's and zooms it (PRE-03).
        .remoteZoomSync(control)
        // Clickers and keyboards: the slide keys (NAV-01), B, W and "." for the curtain
        // (CUR-01), F for the freeze (CUR-05) and Esc out of draw mode, then back to the
        // presentations, by the key rules of the remote window.
        .focusable()
        .focusEffectDisabled()
        .focused($hasKeyboardFocus)
        .onAppear { hasKeyboardFocus = true }
        #if os(macOS)
        // While the drawing canvas has the keyboard, the window gets the keys (#246).
        .background(WindowKeyboardAnchor { key, isRepeat in handleKey(key, isRepeat: isRepeat) })
        #endif
        // Leaving draw mode gives the keys back to the slides, like in the presenter.
        .onChange(of: control.isDrawing) { _, isDrawing in
            if !isDrawing { hasKeyboardFocus = true }
        }
        .windowKeys(rules: { keyRules }, perform: perform)
        .background {
            AttachedModalReader { hasSheet = $0 }
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var slots: some View {
        if control.isDrawing {
            // Only the current slide, like in the presenter (LAY-08).
            DrawModeSlot(title: title(of: .current), isPhone: ToolbarRules.isOnPhone) {
                RemoteDrawingSurface(control: control, tools: drawingTools) { _ = handleKey(.escape) }
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { drawingSlotSize = $0 }
            }
            #if os(iOS)
            // Beside the slide, whose canvas takes one finger, a swipe still changes slides
            // (NAV-04).
            .background {
                Color.clear
                    .contentShape(.rect)
                    .remoteSlideChangeSwipe(control)
            }
            #endif
        } else {
            SlotArrangementView(layout: layout, padding: settings.layoutPadding.points) { kind in
                RemoteSlot(control: control, kind: kind) {
                    // The double tap does what the Curtain button does (CUR-06).
                    curtainBinding.wrappedValue.toggle()
                }
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { slotSizes[kind] = $0 }
                    .presenterSlotTitle(title(of: kind))
            }
        }
    }

    private var drawingCommands: DrawingCommands {
        DrawingCommands(tools: drawingTools, page: { control.drawingPage }, toggle: {
            if control.isDrawing { drawingTools.stop() } else { drawingTools.start() }
        })
    }

    private var keyRules: KeyRules {
        KeyRules(
            platform: .current, window: .remote, text: opensSheet ? .sheet : .none, isDrawing: control.isDrawing,
            isConnected: control.connection == .connected
        )
    }

    /// A key that reached a view outside SwiftUI's key handling: the window itself or the
    /// drawing canvas.
    private func handleKey(_ key: InputKey, isRepeat: Bool = false) -> Bool {
        guard let action = keyRules.action(for: key), !isRepeat || action.repeats else { return false }
        return perform(action)
    }

    /// Set Timer counts from the moment it is chosen, before the system reports the sheet
    /// attached, like in the presenter.
    private var opensSheet: Bool {
        hasSheet || isSettingTimer
    }

    private func perform(_ action: KeyAction) -> Bool {
        switch action {
        case .slide(.previous): control.perform(.previousSlide)
        case .slide(.next): control.perform(.nextSlide)
        case .toggleCurtain(.black): toggleCurtain(.black)
        case .toggleCurtain(.white): toggleCurtain(.white)
        case .toggleCurtain(.freeze): toggleCurtain(.frozen)
        case .finishDrawing: drawingTools.stop()
        case .leaveRemote: control.navigate(to: [.presentations])
        default: return false
        }
        return true
    }

    private var curtain: RemoteCurtain { control.state.status?.curtain ?? .none }

    /// The presenter's Curtain button drives the host's curtain (CUR-01, REM-07; product-owner
    /// decision 2026-11-25, #189). What is shown is what the host reported last, so a curtain
    /// chosen on the host counts too; a kind picked here while the curtain is off is
    /// remembered here until it is shown.
    private var curtainBinding: Binding<CurtainState> {
        Binding {
            curtainState
        } set: { newState in
            // A curtain or the freeze (CUR-05); a host older than 2.1 skips the freeze.
            if RemoteCurtain(newState) != RemoteCurtain(curtainState) {
                control.perform(.setCurtain(RemoteCurtain(newState)))
            }
            if !curtainState.isOn {
                curtainState.choose(newState.choice)
            }
        }
    }

    private func toggleCurtain(_ color: RemoteCurtain) {
        control.perform(.setCurtain(curtain == color ? .none : color))
    }

    private var toolbarRules: ToolbarRules {
        ToolbarRules(
            platform: .current, surface: .remote, size: size, isPhone: ToolbarRules.isOnPhone, isDrawing: control.isDrawing,
            hasTime: control.timer != nil, hasDrawing: control.canDraw
        )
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

    /// The largest visible slide slot; the notes slot only when it is the only one. In draw mode
    /// the slide that is drawn on.
    private var imageAreaSize: CGSize {
        if control.isDrawing { return drawingSlotSize }
        let visible = layout.layout.visibleSlots
        let slideSlots = visible.filter { $0 != .notes }
        let sizes = (slideSlots.isEmpty ? visible : slideSlots).compactMap { slotSizes[$0] }
        return sizes.max { $0.width * $0.height < $1.width * $1.height } ?? .zero
    }
}

extension RemoteControl {
    func showNextSlide() { perform(.nextSlide) }
    func showPreviousSlide() { perform(.previousSlide) }
}

/// The content of one slot of the remote's layout.
private struct RemoteSlot: View {
    let control: RemoteControl
    let kind: PresenterSlot
    let toggleCurtain: () -> Void

    var body: some View {
        switch kind {
        case .current: RemoteCurrentSlide(control: control, toggleCurtain: toggleCurtain)
        case .next: RemoteNextSlide(control: control)
        case .notes: RemoteNotesPane(control: control)
        }
    }
}

/// The current slide: swipe to change slides, double tap and drag for the pointer (REM-07),
/// double tap for the curtain (CUR-06), and the presenter's zoom, which zooms the host's
/// audience view (PRE-03). VoiceOver changes slides with the adjustable action.
private struct RemoteCurrentSlide: View {
    let control: RemoteControl
    let toggleCurtain: () -> Void
    @State private var imageSize = CGSize.zero
    /// Where the drag started; reset when it ends and when the system cancels it, which
    /// skips `onEnded`.
    @GestureState private var dragStart: CGPoint?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let slide = RemoteCurrentSlideImage(control: control)
            // The host's drawing and the strokes in progress of every device (REM-08).
            .drawingOverlay(
                control, page: control.drawingPage, section: control.slideSection, zoom: control.audienceZoom.current
            )
            .overlay { curtainOverlay }
            .overlay(alignment: .topLeading) {
                if let pointer = control.touchPointer.map(clamped) {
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
            // Before the zoom's button, which must not become adjustable.
            .remoteCurrentSlideAccessibility(control)
            .accessibilityAction(named: Text("Curtain")) { toggleCurtain() }
        Group {
            // A host older than 2.1 cannot zoom.
            if control.canZoom {
                slide.audienceZoomInput(control, on: .remoteSlide)
            } else {
                slide
            }
        }
        // Around the zoom input and simultaneous with it: a gesture inside would win over
        // the input's drag, which moves a zoomed slide.
        .simultaneousGesture(drag)
        // The system cancels a drag without `onEnded` (another gesture, Control Center, the
        // background): a held second touch must not start the pointer later, and a moving
        // pointer must finish. Checked after `onEnded`, whichever SwiftUI calls first, and
        // only for that touch: after `onEnded` it is over and this does nothing.
        .onChange(of: dragStart) { start, newStart in
            guard let start, newStart == nil else { return }
            Task { control.touchInterrupted(startedAt: start) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { control.touchInterrupted() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var curtainOverlay: some View {
        switch control.state.status?.curtain ?? .none {
        case .none, .frozen:
            // While frozen the remote shows the presenter's slide, like the host's presenter.
            EmptyView()
        case .black:
            // What the audience sees: the slide surface shows the curtain's color.
            Color.black.opacity(0.85)
                .overlay { Label("Black Curtain", systemImage: "rectangle.fill").foregroundStyle(.white) }
        case .white:
            Color.white.opacity(0.85)
                .overlay { Label("White Curtain", systemImage: "rectangle").foregroundStyle(.black) }
        }
    }

    /// Swipes and the pointer; the zoom input moves a zoomed slide instead (PRE-03).
    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragStart) { value, dragStart, _ in
                dragStart = value.startLocation
            }
            .onChanged { value in
                control.touchMoved(start: value.startLocation, location: value.location, time: value.time, slideSize: imageSize)
            }
            .onEnded { value in
                if control.touchEnded(start: value.startLocation, location: value.location, time: value.time) {
                    toggleCurtain()
                }
            }
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), imageSize.width), y: min(max(point.y, 0), imageSize.height))
    }
}

/// The current slide in draw mode (REM-08): the presenter's canvas on the host's slide. As in
/// the presenter, one finger draws, two fingers change slides or zoom, and no curtain covers
/// the slide here, so something can be drawn before the audience sees it.
private struct RemoteDrawingSurface: View {
    let control: RemoteControl
    let tools: DrawingTools
    /// Esc while the canvas has the keyboard.
    let onEscape: () -> Void

    var body: some View {
        let page = control.drawingPage
        let slide = RemoteCurrentSlideImage(control: control)
            .contentShape(.rect)
            // The canvas is an element of its own on top, for direct touch.
            .remoteCurrentSlideAccessibility(control)
            .overlay {
                EditableDrawingLayer(
                    model: tools, page: page, section: control.slideSection, zoom: control.audienceZoom.current,
                    onEscape: onEscape
                )
                    // The canvas covers the slide, so VoiceOver finds it first by touch.
                    .remoteSlideChangeActions(control)
                    // The white canvas would hide the slide's hairline.
                    .slideOutline(control.drawing(onPage: page).background == .white)
            }
        Group {
            if control.canZoom {
                slide.audienceZoomInput(control, on: .remoteSlide)
            } else {
                slide
            }
        }
        #if os(iOS)
        .background {
            TwoFingerSwipeArea(
                isEnabled: true,
                canSwipe: { control.canTwoFingerSwipe },
                touchesHadTwoFingers: { control.touchesHadTwoFingers = $0 },
                swiped: { direction in
                    control.perform(direction == .forward ? .nextSlide : .previousSlide)
                    // The pinch that ran along may have nudged the zoom (PRE-03).
                    control.audienceZoom.reset()
                }
            )
        }
        #endif
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension RemoteControl {
    /// Whether a two-finger swipe changes slides now; on a zoomed slide two fingers move it.
    var canTwoFingerSwipe: Bool {
        slideGestures(on: .remoteSlide, isZoomed: audienceZoom.target.isZoomed).twoFingerSwipe != .nothing
    }
}

/// The host's image of the current slide with its zoom.
private struct RemoteCurrentSlideImage: View {
    let control: RemoteControl

    var body: some View {
        RemoteSlideImage(
            image: control.slides?.current, isLoading: control.slides == nil, aspectRatio: aspectRatio,
            zoom: control.audienceZoom.current
        )
    }

    private var aspectRatio: CGFloat? {
        control.slides?.current.map { CGFloat($0.width) / CGFloat(max($0.height, 1)) }
    }
}

private extension View {
    /// The current slide for VoiceOver: its number, and slide changes as the adjustable action
    /// and by name.
    func remoteCurrentSlideAccessibility(_ control: RemoteControl) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Current Slide"))
            .accessibilityValue(control.state.status?.displayedCounter.slideText ?? Text(verbatim: ""))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: control.perform(.nextSlide)
                case .decrement: control.perform(.previousSlide)
                @unknown default: break
                }
            }
            .remoteSlideChangeActions(control)
    }

    /// Next Slide and Previous Slide by name for VoiceOver.
    func remoteSlideChangeActions(_ control: RemoteControl) -> some View {
        accessibilityAction(named: Text("Next Slide")) { control.perform(.nextSlide) }
            .accessibilityAction(named: Text("Previous Slide")) { control.perform(.previousSlide) }
    }

    /// Shows the part of the slide that `zoom` shows, magnified to the slide's size.
    func remoteZoomed(_ zoom: SlideZoom) -> some View {
        visualEffect { content, proxy in
            content
                .scaleEffect(zoom.scale, anchor: .topLeading)
                .offset(
                    x: -zoom.origin.x * zoom.scale * proxy.size.width,
                    y: -zoom.origin.y * zoom.scale * proxy.size.height
                )
        }
        .clipped()
    }
}

/// The next slide; black after the last slide, like the presenter (REM-04).
private struct RemoteNextSlide: View {
    let control: RemoteControl

    var body: some View {
        let slides = control.slides
        let isEnd = slides != nil && slides?.next == nil
        RemoteSlideImage(image: slides?.next, isLoading: slides == nil, aspectRatio: slides?.current.map { CGFloat($0.width) / CGFloat(max($0.height, 1)) })
            .overlay {
                if let slides, slides.next != nil {
                    Color.clear.drawingOverlay(control, page: slides.slideIndex + 1, section: control.slideSection)
                }
            }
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
                    // One of two fingers in draw mode: the two-finger swipe decides (NAV-01).
                    guard !control.touchesHadTwoFingers else { return }
                    switch SlideGestures.swipeDirection(dx: value.translation.width, dy: value.translation.height) {
                    case .forward: control.perform(.nextSlide)
                    case .backward: control.perform(.previousSlide)
                    case nil: break
                    }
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
    /// The current slide's zoom; the outline frames the visible part, as in the presenter.
    var zoom = SlideZoom()

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .remoteZoomed(zoom)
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
