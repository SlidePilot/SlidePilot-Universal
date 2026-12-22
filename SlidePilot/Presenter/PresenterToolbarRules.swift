import SlidePilotCore
import SwiftUI

extension EnvironmentValues {
    /// Which presenter toolbar items show and where (`ToolbarRules`), for the toolbar, the
    /// navigator and Done.
    @Entry var presenterToolbarRules = ToolbarRules(platform: .current, size: .regular)
    /// Whether the presenter draws on iPhone or iPad: the clock and the external display tip
    /// make room for the slide (#152). The Mac keeps them.
    @Entry var presenterMakesRoomForDrawing = false
}

extension View {
    /// Sets the toolbar rules from the session and the size classes. Apply it outside the
    /// navigator's split view: its columns report their own, narrower size classes.
    func presenterToolbarRules(_ session: PresentationSession) -> some View {
        modifier(PresenterToolbarRulesModifier(session: session))
    }
}

private struct PresenterToolbarRulesModifier: ViewModifier {
    let session: PresentationSession
    @Environment(\.presenterSize) private var size
    #if os(iOS)
    @Environment(ExternalDisplayStatus.self) private var externalDisplay
    #endif

    func body(content: Content) -> some View {
        content
            .environment(\.presenterToolbarRules, rules)
            .makesRoomForDrawing(session.drawing.isActive)
    }

    private var rules: ToolbarRules {
        ToolbarRules(
            platform: .current,
            size: size,
            isPhone: ToolbarRules.isOnPhone,
            isDrawing: session.drawing.isActive,
            isEditingNotes: session.notes.isEditing,
            hasExternalDisplay: hasExternalDisplay
        )
    }

    private var hasExternalDisplay: Bool {
        #if os(iOS)
        externalDisplay.isConnected
        #else
        false
        #endif
    }
}

extension View {
    /// Hides the clock and the like while the window draws, on iPhone and iPad (#152); for the
    /// presenter and the remote (REM-08).
    func makesRoomForDrawing(_ isDrawing: Bool) -> some View {
        #if os(iOS)
        environment(\.presenterMakesRoomForDrawing, isDrawing)
        #else
        self
        #endif
    }
}

extension ToolbarRules {
    /// Whether this device is an iPhone (DRAW-12).
    static var isOnPhone: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }
}

extension ToolbarRules.Platform {
    nonisolated static var current: Self {
        #if os(macOS)
        .mac
        #else
        .touch
        #endif
    }
}

extension EnvironmentValues {
    /// The size classes as `PresenterSize`; always regular on the Mac. Read it outside a
    /// split view: its columns report their own, narrower size classes.
    nonisolated var presenterSize: PresenterSize {
        #if os(iOS)
        PresenterSize(isWidthCompact: horizontalSizeClass == .compact, isHeightCompact: verticalSizeClass == .compact)
        #else
        .regular
        #endif
    }
}

extension ToolbarRules {
    /// The placement of an item that goes in the bar's trailing groups, its overflow menu or
    /// the bottom bar. Hidden items are not built, so their placement does not matter.
    func placement(_ item: Item, inBar: ToolbarItemPlacement = .automatic) -> ToolbarItemPlacement {
        switch place(item) {
        case .overflow:
            return .secondaryAction
        #if os(iOS)
        case .bottomBar:
            return .bottomBar
        #endif
        default:
            return inBar
        }
    }
}

/// A fixed spacer, the separator between two toolbar groups, where the rules put one.
struct ToolbarSeparator: ToolbarContent {
    let rules: ToolbarRules
    let group: ToolbarRules.Group

    var body: some ToolbarContent {
        if rules.hasSeparator(before: group) {
            ToolbarSpacer(.fixed)
        }
    }
}
