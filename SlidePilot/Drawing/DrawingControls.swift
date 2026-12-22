import SlidePilotCore
import SlidePilotRendering
import SwiftUI

extension PresentationSession {
    /// Turns draw mode on (DRAW-01). The notes editor finishes and the navigator closes, since
    /// layout and notes are locked (DRAW-05). Slides still change by keys, clicker, swipe,
    /// links and the remote (NAV-04).
    func startDrawing() {
        guard !drawing.isActive else { return }
        notes.finishEditing()
        isNavigatorDisplayed = false
        drawing.start()
    }

    /// Leaves draw mode (DRAW-01): Esc, Done or **D**.
    func stopDrawing() {
        drawing.stop()
    }

    func toggleDrawing() {
        if drawing.isActive {
            stopDrawing()
        } else {
            startDrawing()
        }
    }
}

/// Draw, Clear Drawing and White Canvas in the Tools menu, the same controls as the toolbar
/// (DRAW-01, DRAW-04, #297).
struct DrawingMenuItems: View {
    @FocusedValue(\.windowCommands) private var commands

    var body: some View {
        Toggle("Draw", isOn: isDrawing)
            .plainKeyShortcut("d")
            .disabled(commands?.drawing(for: .draw) == nil)
        Button("Clear Drawing") {
            guard let drawing = active else { return }
            drawing.tools.drawings.clear(page: drawing.page())
        }
        .keyboardShortcut("c", modifiers: .control)
        .disabled(active == nil)
        Toggle("White Canvas", isOn: isWhiteCanvas)
            .keyboardShortcut("k", modifiers: [.control, .shift])
            .disabled(active == nil)
    }

    /// Draw mode of the focused window: the presenter's or the remote's (REM-08).
    private var drawing: DrawingCommands? { commands?.drawing }
    /// The same while draw mode is on and no sheet is open.
    private var active: DrawingCommands? { commands?.drawing(for: .drawingTools) }
    private var isActive: Bool { drawing?.tools.isActive == true }

    private var isDrawing: Binding<Bool> {
        Binding {
            isActive
        } set: { isOn in
            guard let drawing = commands?.drawing(for: .draw), isOn != drawing.tools.isActive else { return }
            drawing.toggle()
        }
    }

    private var isWhiteCanvas: Binding<Bool> {
        Binding {
            guard let drawing, isActive else { return false }
            return drawing.tools.drawings.drawing(onPage: drawing.page()).background == .white
        } set: { isOn in
            guard let drawing = active else { return }
            drawing.tools.drawings.setBackground(isOn ? .white : .transparent, onPage: drawing.page())
        }
    }
}

/// Draw, and in draw mode color, Undo and Redo (iOS, DRAW-08), Clear and the white canvas
/// (DRAW-03, DRAW-04), in the toolbar of the presenter (`PresenterToolbar`) and the remote
/// (`RemoteToolbar`, REM-08). Draw is a toggle that stays in place and ends
/// draw mode too, so the tools need no Done button, which the full iPad toolbar would push
/// into its overflow menu.
struct DrawingToolbar: ToolbarContent {
    let commands: DrawingCommands
    let rules: ToolbarRules

    private var isCompact: Bool { rules.isCompact }
    private var model: DrawingTools { commands.tools }
    private var drawings: any DrawingControlling { model.drawings }

    var body: some ToolbarContent {
        #if os(macOS)
        // One item, not an item group: the Mac gives the active Draw toggle and the color
        // swatch capsules of their own, and Draw, Color, Clear and White Canvas belong in
        // one group (DRAW-03).
        ToolbarItem(placement: rules.placement(.draw)) {
            HStack {
                tools
            }
            .toggleStyle(.button)
            .labelStyle(.iconOnly)
            // Without its own container the toolbar item gives every control the first
            // control's name, so VoiceOver read "Draw" for Color, Clear and White Canvas.
            .accessibilityElement(children: .contain)
        }
        #else
        // An item group: iOS drops a custom item from a full bar instead of moving it into
        // the overflow menu, so the tools stay separate items there.
        // Draw is an item of its own: a compact bar moves a whole group into its overflow
        // menu, and Draw must stay in the bar to end draw mode.
        ToolbarItem(placement: rules.placement(.draw)) {
            drawToggle
        }
        if rules.place(.drawingTools) == .bottomBar {
            // An iPhone in portrait has room for every tool there (DRAW-12).
            ToolbarItemGroup(placement: rules.placement(.drawingTools)) {
                drawingTools
            }
        } else {
            ToolbarItemGroup(placement: rules.placement(.drawingTools)) {
                // The compact bar of a narrow iPad window moves the tools into its overflow
                // menu; a section ends them there with a separator. A section moves as a
                // whole, so the regular bar has none.
                if isCompact {
                    Section {
                        drawingTools
                    }
                } else {
                    drawingTools
                }
            }
        }
        #endif
    }

    @ViewBuilder private var tools: some View {
        drawToggle
        drawingTools
    }

    private var drawToggle: some View {
        Toggle("Draw", systemImage: "pencil.tip.crop.circle", isOn: isDrawing)
            .help(model.isActive ? Text("Stop drawing") : Text("Draw on the current slide"))
            #if os(iOS)
            // In a compact bar Color is a plain menu, which cannot be opened from code: the
            // Apple Pencil's palette (DRAW-11) needs Draw as its anchor there. In the overflow
            // menu the popover points at the overflow button.
            .modifier(ColorPalettePopover(model: model, isEnabled: model.isActive && isCompact))
            #endif
    }

    /// Color, Undo and Redo (iOS), Clear Drawing and White Canvas, only in draw mode.
    @ViewBuilder private var drawingTools: some View {
        if model.isActive {
            #if os(iOS)
            // A menu in every size: iOS drops the swatch button from a full bar instead of
            // moving it into the overflow menu, and the regular iPad bar fills up in draw mode
            // too (curtain, break, frozen screen; #207, #322).
            ColorMenu(model: model, opensList: !isCompact)
            #else
            ColorButton(model: model)
            #endif
            #if os(iOS)
            // A keyboard is not always attached to an iPad or iPhone (product-owner
            // decision 2026-11-25, #189); the Mac has Edit ▸ Undo and ⌘Z.
            Button("Undo", systemImage: "arrow.uturn.backward") {
                drawings.undo(onPage: commands.page())
            }
            .disabled(!drawings.canUndo(onPage: commands.page()))
            .help(Text("Undo"))
            Button("Redo", systemImage: "arrow.uturn.forward") {
                drawings.redo(onPage: commands.page())
            }
            .disabled(!drawings.canRedo(onPage: commands.page()))
            .help(Text("Redo"))
            #endif
            Button("Clear Drawing", systemImage: "eraser") {
                drawings.clear(page: commands.page())
            }
            .help(Text("Remove the visible strokes"))
            // One toggle instead of a segmented picker: on iPad a segmented control
            // looks like a second toolbar inside the toolbar.
            Toggle("White Canvas", systemImage: "square.dashed", isOn: isWhiteCanvas)
                .help(Text("White Canvas"))
        }
    }

    private var isDrawing: Binding<Bool> {
        Binding {
            model.isActive
        } set: { isOn in
            guard isOn != model.isActive else { return }
            commands.toggle()
        }
    }

    private var isWhiteCanvas: Binding<Bool> {
        Binding {
            drawings.drawing(onPage: commands.page()).background == .white
        } set: {
            drawings.setBackground($0 ? .white : .transparent, onPage: commands.page())
        }
    }
}

#if os(macOS)
/// Shows the current color; a click opens the six preset colors (DRAW-03). The Apple Pencil
/// opens the same popover (DRAW-11).
private struct ColorButton: View {
    @Bindable var model: DrawingTools
    /// About the size of a toolbar symbol, growing with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var swatchSize = 20.0

    var body: some View {
        Button {
            model.isColorPaletteShown.toggle()
        } label: {
            // A shape, not a symbol: toolbars tint symbol images, which would hide the
            // color, and show the title of a label whose icon is not a symbol.
            ColorSwatch(color: model.drawings.color)
                .frame(width: swatchSize, height: swatchSize)
        }
        .help(Text("Color"))
        .accessibilityLabel(Text("Color"))
        .accessibilityValue(model.drawings.color.name)
        .modifier(ColorPalettePopover(model: model))
    }
}
#endif

/// The six preset colors in a popover (DRAW-03, DRAW-11).
private struct ColorPalettePopover: ViewModifier {
    @Bindable var model: DrawingTools
    var isEnabled = true

    func body(content: Content) -> some View {
        if isEnabled {
            content.queuedPresentation($model.isColorPaletteShown) { view, isPresented in
                view.popover(isPresented: isPresented) {
                    ColorPalette(model: model)
                        .presentationCompactAdaptation(.popover)
                }
            }
        } else {
            content
        }
    }
}

#if os(iOS)
/// Color on iPad and iPhone (DRAW-03): a menu with the six preset colors. iOS drops a button
/// with a custom view from a full bar instead of moving it into the overflow menu; a menu
/// moves there as a submenu (#207, #322).
private struct ColorMenu: View {
    let model: DrawingTools
    /// In a regular bar a tap opens the list popover, as on the Mac (product-owner decision
    /// 2026-12-03, #322); the menu stays for a long press and the overflow menu, where the
    /// tap action is gone. The Apple Pencil opens the same popover (DRAW-11).
    let opensList: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale
    /// About the size of a toolbar or menu symbol, growing with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var swatchSize = 20.0

    var body: some View {
        Group {
            if opensList {
                Menu {
                    picker
                } label: {
                    label
                } primaryAction: {
                    model.isColorPaletteShown = true
                }
                .modifier(ColorPalettePopover(model: model))
            } else {
                Menu {
                    picker
                } label: {
                    label
                }
            }
        }
        .help(Text("Color"))
        .accessibilityValue(model.drawings.color.name)
    }

    private var picker: some View {
        Picker("Color", selection: selection) {
            ForEach(StrokeColor.presets, id: \.self) { color in
                Label {
                    color.name
                } icon: {
                    swatchImage(color)
                }
                .tag(color)
            }
        }
        .pickerStyle(.inline)
    }

    private var label: some View {
        Label {
            Text("Color")
        } icon: {
            swatchImage(model.drawings.color)
        }
    }

    private var selection: Binding<StrokeColor> {
        Binding {
            model.drawings.color
        } set: {
            model.drawings.selectColor($0)
        }
    }

    /// The ring swatch as an image: menus and bars show images only, and draw them in their
    /// own colors only when the rendering mode is original.
    private func swatchImage(_ color: StrokeColor) -> Image {
        let renderer = ImageRenderer(content: ColorSwatch(color: color, contrastOverride: contrast)
            .frame(width: swatchSize, height: swatchSize)
            .environment(\.colorScheme, colorScheme)
            .environment(\.displayScale, displayScale))
        renderer.scale = displayScale
        guard let image = renderer.uiImage else { return Image(systemName: "circle.fill") }
        return Image(uiImage: image.withRenderingMode(.alwaysOriginal)).renderingMode(.original)
    }
}
#endif

/// The current color: a dot inside a ring of the same color, with a separator hairline.
/// White on a light bar and black on a dark one would blend into the bar, so there the
/// gap and a thin outer ring take a system fill instead of the hairline (#331).
struct ColorSwatch: View {
    let color: StrokeColor
    /// Set by an image renderer, which cannot pass Increase Contrast in the environment
    /// (`colorSchemeContrast` is read-only there).
    var contrastOverride: ColorSchemeContrast?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var environmentContrast

    @Environment(\.displayScale) private var displayScale

    /// Width of the outer ring of a blending color, and of the gap between ring and dot,
    /// so both read as one fill; the swatch keeps its size. Rounded to whole pixels: a
    /// fraction gets rounded on one side only, which moves the rings off center.
    private var band: Double {
        max(1, (1.5 * displayScale).rounded()) / displayScale
    }

    var body: some View {
        ZStack {
            if blendsIn {
                // Fills the outer ring and, between ring and dot, the gap.
                Circle().fill(backdrop)
                Circle()
                    .strokeBorder(color.swatch, lineWidth: 2)
                    .padding(band)
                Circle()
                    .fill(color.swatch)
                    .padding(band + 2 + band)
            } else {
                Circle()
                    .strokeBorder(color.swatch, lineWidth: 2)
                Circle()
                    .fill(color.swatch)
                    .scaleEffect(0.6)
            }
        }
        .overlay {
            if !blendsIn {
                Circle().strokeBorder(.separator, lineWidth: 0.5)
            }
        }
    }

    private var blendsIn: Bool {
        (color == .white && colorScheme == .light) || (color == .black && colorScheme == .dark)
    }

    /// Darker in light mode, lighter in dark mode; quaternary was too faint on the glass
    /// bar. Pinned to the primary color, so a toolbar's or menu's foreground style does
    /// not tint it.
    private var backdrop: AnyShapeStyle {
        if (contrastOverride ?? environmentContrast) == .increased {
            AnyShapeStyle(Color.primary.secondary)
        } else {
            AnyShapeStyle(Color.primary.tertiary)
        }
    }
}

/// The preset colors as a list; the current color has the list's selection. Choosing one
/// closes the popover.
private struct ColorPalette: View {
    let model: DrawingTools
    /// A list in a popover has no size of its own: the height of one row, growing with
    /// Dynamic Type, times the six presets.
    #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var rowHeight = 32.0
    #else
    @ScaledMetric(relativeTo: .body) private var rowHeight = 50.0
    #endif
    @ScaledMetric(relativeTo: .body) private var width = 200.0
    @ScaledMetric(relativeTo: .body) private var swatchSize = 18.0

    var body: some View {
        List(selection: selection) {
            ForEach(StrokeColor.presets, id: \.self) { color in
                Label {
                    color.name
                } icon: {
                    // The same ring swatch as the toolbar's color button.
                    ColorSwatch(color: color)
                        .frame(width: swatchSize, height: swatchSize)
                }
                .tag(color)
                #if os(iOS)
                // Rows on the popover's own background, not a list inside the popover; the
                // current color in a bubble, like the selection of a Mac list.
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(color == model.drawings.color ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear))
                        .padding(.horizontal, 8)
                )
                .listRowSeparator(.hidden)
                .accessibilityAddTraits(color == model.drawings.color ? .isSelected : [])
                #endif
            }
        }
        #if os(macOS)
        .listStyle(.sidebar)
        #else
        .listStyle(.plain)
        #endif
        .scrollContentBackground(.hidden)
        // Scrolls only when the largest text sizes need more than the estimated height.
        .scrollBounceBehavior(.basedOnSize)
        .frame(idealWidth: width, minHeight: rowHeight * 3, idealHeight: rowHeight * Double(StrokeColor.presets.count) + 24)
    }

    private var selection: Binding<StrokeColor?> {
        Binding {
            model.drawings.color
        } set: {
            guard let color = $0 else { return }
            model.drawings.selectColor(color)
            model.isColorPaletteShown = false
        }
    }
}

extension StrokeColor {
    /// The stroke color as a SwiftUI color, for the color swatches.
    var swatch: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    /// The old toolbar's color names.
    var name: Text {
        switch self {
        case .black: Text("Black")
        case .white: Text("White")
        case .blue: Text("Blue")
        case .green: Text("Green")
        case .magenta: Text("Magenta")
        case .orange: Text("Orange")
        default: Text("Custom Color")
        }
    }
}
