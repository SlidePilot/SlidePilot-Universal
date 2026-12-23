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
/// Shows the current pen color or the highlighter; a click opens the list of the six pen
/// colors and the highlighter (DRAW-03, #300). The Apple Pencil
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
            InkSwatch(ink: model.drawings.ink)
                .frame(width: swatchSize, height: swatchSize)
        }
        .help(Text("Color"))
        .accessibilityLabel(Text("Color"))
        .accessibilityValue(model.drawings.ink.name)
        .modifier(ColorPalettePopover(model: model))
    }
}
#endif

/// The six pen colors and the highlighter in a popover (DRAW-03, DRAW-11).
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
/// Color on iPad and iPhone (DRAW-03): a menu with the six pen colors and the highlighter.
/// iOS drops a button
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
        .accessibilityValue(model.drawings.ink.name)
    }

    /// The six pen colors and, below a separator, the highlighter (#300). Two inline pickers
    /// on one choice: a menu separates them with a line, and the checkmark is in whichever
    /// holds the current entry.
    @ViewBuilder private var picker: some View {
        Picker("Color", selection: selection(of: .pen)) {
            ForEach(StrokeColor.presets.map(DrawingInk.pen), id: \.self) { ink in
                row(ink)
            }
        }
        .pickerStyle(.inline)
        Picker("Highlighter", selection: selection(of: .highlighter)) {
            row(.highlighter)
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    private func row(_ ink: DrawingInk) -> some View {
        Label {
            ink.name
        } icon: {
            swatchImage(ink)
        }
        .tag(Optional(ink))
    }

    private var label: some View {
        Label {
            Text("Color")
        } icon: {
            swatchImage(model.drawings.ink)
        }
    }

    /// The current entry if it is one of `tool`, else no selection in that picker.
    private func selection(of tool: StrokeTool) -> Binding<DrawingInk?> {
        Binding {
            model.drawings.ink.tool == tool ? model.drawings.ink : nil
        } set: {
            guard let ink = $0 else { return }
            model.drawings.selectInk(ink)
        }
    }

    /// The swatch as an image: menus and bars show images only, and draw them in their
    /// own colors only when the rendering mode is original.
    private func swatchImage(_ ink: DrawingInk) -> Image {
        let renderer = ImageRenderer(content: InkSwatch(ink: ink, contrastOverride: contrast)
            .frame(width: swatchSize, height: swatchSize)
            .environment(\.colorScheme, colorScheme)
            .environment(\.displayScale, displayScale))
        renderer.scale = displayScale
        guard let image = renderer.uiImage else { return Image(systemName: "circle.fill") }
        return Image(uiImage: image.withRenderingMode(.alwaysOriginal)).renderingMode(.original)
    }
}
#endif

/// The picture of an entry of the color list, which also shows the active tool in the color
/// control (DRAW-03, #300): the ring swatch for a pen, a wide translucent bar for the
/// highlighter. No extra toolbar item tells pen from highlighter.
struct InkSwatch: View {
    let ink: DrawingInk
    /// See `ColorSwatch.contrastOverride`.
    var contrastOverride: ColorSchemeContrast?

    var body: some View {
        switch ink.tool {
        case .pen:
            ColorSwatch(color: ink.color, contrastOverride: contrastOverride)
        case .highlighter:
            // As wide as the swatch and half as high, with round ends like the stroke. Still
            // translucent, but less than the stroke: at 40 % a bar this small is too faint
            // to tell from the bar behind it. The outline keeps its shape on any background
            // and gets stronger with Increase Contrast, like the pen swatch's ring.
            Capsule()
                .fill(ink.color.swatch.opacity(0.8))
                .overlay {
                    if increasedContrast {
                        Capsule().strokeBorder(Color.primary.secondary, lineWidth: 1)
                    } else {
                        Capsule().strokeBorder(.separator, lineWidth: 0.5)
                    }
                }
                .aspectRatio(2, contentMode: .fit)
        }
    }

    @Environment(\.colorSchemeContrast) private var environmentContrast

    private var increasedContrast: Bool {
        (contrastOverride ?? environmentContrast) == .increased
    }
}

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

/// The pen colors and the highlighter as a list; the current entry has the selection. Choosing one
/// closes the popover.
private struct ColorPalette: View {
    let model: DrawingTools
    /// A list in a popover has no size of its own: the height of one row, growing with
    /// Dynamic Type, times the seven entries.
    #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var rowHeight = 32.0
    #else
    @ScaledMetric(relativeTo: .body) private var rowHeight = 50.0
    #endif
    @ScaledMetric(relativeTo: .body) private var width = 200.0
    @ScaledMetric(relativeTo: .body) private var swatchSize = 18.0

    var body: some View {
        List(selection: selection) {
            ForEach(StrokeColor.presets.map(DrawingInk.pen), id: \.self) { ink in
                row(ink)
                    #if os(iOS)
                    // Only the line between the last pen color and the highlighter shows.
                    .listRowSeparator(.hidden, edges: .top)
                    .listRowSeparator(ink == .pen(StrokeColor.presets.last ?? .black) ? .visible : .hidden, edges: .bottom)
                    #endif
            }
            // The highlighter is set apart from the pen colors by a separator (#300).
            #if os(macOS)
            Divider()
                .selectionDisabled()
                .accessibilityHidden(true)
            row(.highlighter)
            #else
            row(.highlighter)
                .listRowSeparator(.visible, edges: .top)
                .listRowSeparator(.hidden, edges: .bottom)
            #endif
        }
        #if os(macOS)
        .listStyle(.sidebar)
        #else
        .listStyle(.plain)
        #endif
        .scrollContentBackground(.hidden)
        // Scrolls only when the largest text sizes need more than the estimated height.
        .scrollBounceBehavior(.basedOnSize)
        .frame(idealWidth: width, minHeight: rowHeight * 3, idealHeight: rowHeight * Double(DrawingInk.choices.count) + 24 + separatorHeight)
    }

    /// The Mac's separator is a row of its own, and the list gives it a full row's height;
    /// with less, the highlighter row is cut off at the popover's lower edge.
    private var separatorHeight: Double {
        #if os(macOS)
        rowHeight
        #else
        0
        #endif
    }

    private func row(_ ink: DrawingInk) -> some View {
        Label {
            ink.name
        } icon: {
            // The same swatch as the toolbar's color control.
            InkSwatch(ink: ink)
                .frame(width: swatchSize, height: swatchSize)
        }
        .tag(ink)
        #if os(iOS)
        // Rows on the popover's own background, not a list inside the popover; the
        // current entry in a bubble, like the selection of a Mac list.
        .listRowBackground(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ink == model.drawings.ink ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear))
                .padding(.horizontal, 8)
        )
        .accessibilityAddTraits(ink == model.drawings.ink ? .isSelected : [])
        #endif
    }

    private var selection: Binding<DrawingInk?> {
        Binding {
            model.drawings.ink
        } set: {
            guard let ink = $0 else { return }
            model.drawings.selectInk(ink)
            model.isColorPaletteShown = false
        }
    }
}

extension DrawingInk {
    /// The entry's name in the color list, also the color control's VoiceOver value.
    var name: Text {
        switch tool {
        case .pen: color.name
        case .highlighter: Text("Highlighter")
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
