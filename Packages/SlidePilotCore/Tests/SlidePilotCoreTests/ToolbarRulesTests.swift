import SlidePilotCore
import Testing

@Suite
struct ToolbarRulesTests {
    typealias Item = ToolbarRules.Item

    // MARK: - Every combination

    static let allSizes = [false, true].flatMap { widthCompact in
        [false, true].map { PresenterSize(isWidthCompact: widthCompact, isHeightCompact: $0) }
    }

    /// Every platform, surface, size, device, draw mode, notes editing and external display, and
    /// for a remote whether the host sends its time and drawing.
    static let allRules: [ToolbarRules] = {
        var rules: [ToolbarRules] = []
        for platform in ToolbarRules.Platform.allCases {
            for surface in ToolbarRules.Surface.allCases {
                for size in allSizes {
                    for phone in [false, true] {
                        for drawing in [false, true] {
                            for notes in [false, true] {
                                for display in [false, true] {
                                    // What the remote's host sends: its time and its drawing.
                                    for sent in [false, true] {
                                        rules.append(ToolbarRules(
                                            platform: platform, surface: surface, size: size, isPhone: phone,
                                            isDrawing: drawing, isEditingNotes: notes,
                                            hasExternalDisplay: display, hasTime: sent, hasDrawing: sent
                                        ))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return rules
    }()

    /// The review found items meant for the overflow menu in the middle of a bar that has
    /// none (large iPhone in landscape).
    @Test(arguments: allRules)
    func overflowOnlyWhereTheSystemHasAnOverflowMenu(rules: ToolbarRules) {
        for item in Item.allCases where rules.place(item) == .overflow {
            #expect(rules.size.hasOverflowMenu, "\(item) in the overflow menu of a regular width")
            #expect(rules.isCompact || rules.group(of: item) == .document, "\(item)")
        }
    }

    /// Only one ellipsis: the document menu never shares the bar with the system's overflow
    /// menu.
    @Test(arguments: allRules)
    func documentMenuOnlyInCompactHeightWithARegularWidth(rules: ToolbarRules) {
        let expected = rules.platform == .touch && rules.surface == .presenter
            && !rules.size.isWidthCompact && rules.size.isHeightCompact
        #expect(rules.hasDocumentMenu == expected)
        for item in Item.allCases where rules.place(item) == .documentMenu {
            #expect(rules.group(of: item) == .document, "\(item)")
        }
    }

    @Test(arguments: allRules)
    func macAndRemoteKeepEveryItemInTheBar(rules: ToolbarRules) {
        // While drawing the remote needs the room for the tools, like the presenter.
        guard rules.platform == .mac || (rules.surface == .remote && !rules.isDrawing) else { return }
        for item in Item.allCases {
            #expect(rules.place(item) != .overflow, "\(item)")
            if rules.platform == .mac { #expect(rules.place(item) != .documentMenu, "\(item)") }
        }
    }

    @Test(arguments: allRules)
    func drawModeHidesTheLayoutItems(rules: ToolbarRules) {
        guard rules.surface == .presenter else { return }
        // DRAW-05.
        #expect(rules.isShown(.navigator) == !rules.isDrawing)
        #expect(rules.isShown(.layout) == !rules.isDrawing)
        #expect(rules.isShown(.drawingTools) == rules.isDrawing)
        if rules.platform == .touch {
            #expect(rules.isShown(.notes) == !rules.isDrawing)
            #expect(rules.isShown(.fileTransfer))
            #expect(rules.isShown(.settings))
        }
    }

    @Test(arguments: allRules)
    func drawStaysInTheBarWhileDrawing(rules: ToolbarRules) {
        guard rules.isDrawing else { return }
        #expect(rules.isInBar(.draw))
        #expect(rules.isInBar(.drawingTools) || rules.place(.drawingTools) == .bottomBar)
    }

    /// DRAW-12: only the drawing tools, and only on an iPhone in portrait while drawing.
    @Test(arguments: allRules)
    func bottomBarHasTheDrawingToolsOfAnIPhoneInPortrait(rules: ToolbarRules) {
        let expected = rules.platform == .touch && rules.isPhone && rules.isDrawing
            && rules.size.isWidthCompact && !rules.size.isHeightCompact
        #expect((rules.place(.drawingTools) == .bottomBar) == expected)
        for item in Item.allCases where item != .drawingTools {
            #expect(rules.place(item) != .bottomBar, "\(item)")
        }
    }

    /// An iPhone differs from an iPad window of the same size in the bottom bar only.
    @Test(arguments: allRules)
    func aPhoneMovesNothingButTheDrawingTools(rules: ToolbarRules) {
        let tablet = ToolbarRules(
            platform: rules.platform, surface: rules.surface, size: rules.size, isPhone: false,
            isDrawing: rules.isDrawing, isEditingNotes: rules.isEditingNotes,
            hasExternalDisplay: rules.hasExternalDisplay, hasTime: rules.hasTime, hasDrawing: rules.hasDrawing
        )
        for item in Item.allCases where rules.place(item) != .bottomBar {
            #expect(rules.place(item) == tablet.place(item), "\(item)")
        }
        for group in ToolbarRules.Group.allCases {
            #expect(rules.hasSeparator(before: group) == tablet.hasSeparator(before: group), "\(group)")
        }
    }

    /// A full bar drops trailing items first, so the drawing tools lead while drawing on
    /// iPhone and iPad (DRAW-03).
    @Test(arguments: allRules)
    func drawingLeadsWhileDrawingOnTouch(rules: ToolbarRules) {
        #expect(Set(rules.groups) == Set(ToolbarRules.Group.allCases))
        #expect(rules.groups.count == ToolbarRules.Group.allCases.count)
        let leads = rules.platform == .touch && rules.isDrawing
        #expect(rules.drawingLeads == leads)
        #expect(rules.groups == (leads ? [.drawing, .time, .liveTools, .externalDisplay, .document, .presentation]
            : ToolbarRules.Group.allCases))
    }

    @Test(arguments: allRules)
    func doneStaysInTheBarWhileTheNotesAreEdited(rules: ToolbarRules) {
        guard rules.surface == .presenter, rules.platform == .touch else {
            #expect(!rules.isShown(.done))
            return
        }
        #expect(rules.isInBar(.done) == rules.isEditingNotes)
        // In a compact bar everything else makes room for Done.
        if rules.isCompact && rules.isEditingNotes && !rules.isDrawing {
            let others = Item.allCases.filter { $0 != .done && $0 != .navigator }
            #expect(others.allSatisfy { !rules.isInBar($0) })
        }
    }

    @Test(arguments: allRules)
    func navigationStaysReachable(rules: ToolbarRules) {
        guard rules.surface == .presenter else { return }
        #expect(rules.isShown(.goBack))
        #expect(rules.isShown(.time))
        #expect(rules.isShown(.curtain))
        #expect(rules.isShown(.pointer))
    }

    /// The document items move as one group, so they share one place.
    @Test(arguments: allRules)
    func documentItemsShareOnePlace(rules: ToolbarRules) {
        let places = Set([Item.layout, .notes, .fileTransfer, .settings].map(rules.place).filter { $0 != .hidden })
        #expect(places.count <= 1)
    }

    @Test(arguments: allRules)
    func separatorsOnlyBetweenGroupsInTheBar(rules: ToolbarRules) {
        let groupsInBar = rules.groups.filter { group in
            Item.allCases.contains { rules.group(of: $0) == group && [.bar, .documentMenu].contains(rules.place($0)) }
        }
        for group in ToolbarRules.Group.allCases {
            let expected = groupsInBar.contains(group) && groupsInBar.first != group
            #expect(rules.hasSeparator(before: group) == expected, "\(group)")
        }
    }

    @Test(arguments: allRules)
    func timeStyleFollowsTheBar(rules: ToolbarRules) {
        switch rules.platform {
        case .mac: #expect(rules.timeStyle == .split)
        case .touch: #expect(rules.timeStyle == (rules.isCompact ? .menu : .pair))
        }
    }

    @Test(arguments: allRules)
    func macHasNoTouchItems(rules: ToolbarRules) {
        guard rules.platform == .mac else { return }
        for item in [Item.externalDisplay, .notes, .fileTransfer, .settings, .done] {
            #expect(!rules.isShown(item))
        }
    }

    // MARK: - Sizes

    @Test func onlyATallNarrowWindowHasACompactBar() {
        #expect(PresenterSize(isWidthCompact: true, isHeightCompact: false).hasCompactBar)
        // Every iPhone in landscape gets the regular bar.
        #expect(!PresenterSize(isWidthCompact: true, isHeightCompact: true).hasCompactBar)
        #expect(!PresenterSize(isWidthCompact: false, isHeightCompact: true).hasCompactBar)
        #expect(!PresenterSize.regular.hasCompactBar)
    }

    @Test func onlyCompactWidthHasAnOverflowMenu() {
        #expect(PresenterSize(isWidthCompact: true, isHeightCompact: false).hasOverflowMenu)
        #expect(PresenterSize(isWidthCompact: true, isHeightCompact: true).hasOverflowMenu)
        #expect(!PresenterSize(isWidthCompact: false, isHeightCompact: true).hasOverflowMenu)
        #expect(!PresenterSize.regular.hasOverflowMenu)
    }

    @Test func navigatorIsASheetOnCompactWidthOrHeight() {
        #expect(PresenterSize(isWidthCompact: true, isHeightCompact: false).showsNavigatorAsSheet)
        #expect(PresenterSize(isWidthCompact: false, isHeightCompact: true).showsNavigatorAsSheet)
        #expect(!PresenterSize.regular.showsNavigatorAsSheet)
    }

    @Test func macIgnoresSizeClasses() {
        let rules = ToolbarRules(platform: .mac, size: PresenterSize(isWidthCompact: true, isHeightCompact: true))
        #expect(!rules.isCompact)
        #expect(!rules.showsNavigatorAsSheet)
    }

    // MARK: - The bars as they look

    static let iPhonePortrait = PresenterSize(isWidthCompact: true, isHeightCompact: false)
    static let iPhoneLandscapeLarge = PresenterSize(isWidthCompact: false, isHeightCompact: true)
    static let iPhoneLandscape = PresenterSize(isWidthCompact: true, isHeightCompact: true)

    @Test func macBar() {
        #expect(bar(ToolbarRules(platform: .mac, size: .regular))
            == "navigator goBack | time | pointer curtain draw | layout | startPresentation")
        #expect(bar(ToolbarRules(platform: .mac, size: .regular, isDrawing: true))
            == "goBack | time | pointer curtain draw drawingTools | startPresentation")
    }

    @Test func iPadBar() {
        #expect(bar(ToolbarRules(platform: .touch, size: .regular))
            == "navigator goBack | time | pointer curtain draw | externalDisplay | layout notes fileTransfer settings")
        #expect(bar(ToolbarRules(platform: .touch, size: .regular, isDrawing: true, hasExternalDisplay: true))
            == "goBack | draw drawingTools | time | pointer curtain | fileTransfer settings")
        #expect(bar(ToolbarRules(platform: .touch, size: .regular, isEditingNotes: true))
            == "navigator goBack done | time | pointer curtain draw | externalDisplay | layout notes fileTransfer settings")
    }

    @Test func largeIPhoneInLandscapeHasTheIPadBarWithADocumentMenu() {
        #expect(bar(ToolbarRules(platform: .touch, size: Self.iPhoneLandscapeLarge))
            == "navigator goBack | time | pointer curtain draw | externalDisplay | menu(layout notes fileTransfer settings)")
        #expect(bar(ToolbarRules(platform: .touch, size: Self.iPhoneLandscapeLarge, isDrawing: true))
            == "goBack | draw drawingTools | time | pointer curtain | externalDisplay | menu(fileTransfer settings)")
        #expect(bar(ToolbarRules(platform: .touch, size: Self.iPhoneLandscapeLarge, isEditingNotes: true))
            == "navigator goBack done | time | pointer curtain draw | externalDisplay | menu(layout notes fileTransfer settings)")
    }

    @Test func iPhoneInLandscapeHasTheIPadBarWithTheDocumentItemsInTheOverflowMenu() {
        let normal = ToolbarRules(platform: .touch, size: Self.iPhoneLandscape)
        #expect(bar(normal) == "navigator goBack | time | pointer curtain draw | externalDisplay")
        #expect(overflow(normal) == "layout notes fileTransfer settings")
        #expect(normal.timeStyle == .pair)

        let drawing = ToolbarRules(platform: .touch, size: Self.iPhoneLandscape, isDrawing: true)
        #expect(bar(drawing) == "goBack | draw drawingTools | time | pointer curtain | externalDisplay")
        #expect(overflow(drawing) == "fileTransfer settings")

        let notes = ToolbarRules(platform: .touch, size: Self.iPhoneLandscape, isEditingNotes: true)
        #expect(bar(notes) == "navigator goBack done | time | pointer curtain draw | externalDisplay")
    }

    @Test func compactBar() {
        let normal = ToolbarRules(platform: .touch, size: Self.iPhonePortrait)
        #expect(bar(normal) == "navigator | time | draw")
        #expect(overflow(normal) == "goBack pointer curtain externalDisplay layout notes fileTransfer settings")

        let drawing = ToolbarRules(platform: .touch, size: Self.iPhonePortrait, isDrawing: true)
        #expect(bar(drawing) == "| draw drawingTools")
        #expect(overflow(drawing) == "goBack time pointer curtain externalDisplay fileTransfer settings")

        let notes = ToolbarRules(platform: .touch, size: Self.iPhonePortrait, isEditingNotes: true)
        #expect(bar(notes) == "navigator done |")
        #expect(overflow(notes) == "goBack time pointer curtain draw externalDisplay layout notes fileTransfer settings")
    }

    @Test func iPhoneInPortraitDrawsWithTheBottomBar() {
        let drawing = ToolbarRules(platform: .touch, size: Self.iPhonePortrait, isPhone: true, isDrawing: true)
        #expect(bar(drawing) == "| draw")
        #expect(drawing.place(.drawingTools) == .bottomBar)
        #expect(overflow(drawing) == "goBack time pointer curtain externalDisplay fileTransfer settings")
    }

    @Test func remoteBar() {
        for size in [PresenterSize.regular, Self.iPhonePortrait, Self.iPhoneLandscapeLarge] {
            let rules = ToolbarRules(platform: .touch, surface: .remote, size: size, isEditingNotes: true)
            #expect(bar(rules) == "| time | curtain draw | layout")
            #expect(overflow(rules).isEmpty)
            // A host older than 2.3 sends no drawing: no Draw and no draw mode (REM-08).
            let older = ToolbarRules(platform: .touch, surface: .remote, size: size, isDrawing: true, hasDrawing: false)
            #expect(bar(older) == "| time | curtain | layout")
            #expect(overflow(older).isEmpty)
        }
        #expect(bar(ToolbarRules(platform: .mac, surface: .remote, size: .regular, hasTime: false)) == "| curtain draw | layout")
        #expect(ToolbarRules(platform: .touch, surface: .remote, size: Self.iPhonePortrait).timeStyle == .menu)
    }

    /// REM-08: the drawing items go where the presenter has them, and the others make room.
    @Test func remoteBarWhileDrawing() {
        func rules(_ size: PresenterSize, isPhone: Bool = false) -> ToolbarRules {
            ToolbarRules(platform: .touch, surface: .remote, size: size, isPhone: isPhone, isDrawing: true)
        }
        #expect(bar(rules(.regular)) == "| draw drawingTools | time | curtain")
        #expect(bar(rules(Self.iPhoneLandscapeLarge, isPhone: true)) == "| draw drawingTools | time | curtain")
        let narrowWindow = rules(Self.iPhonePortrait)
        #expect(bar(narrowWindow) == "| draw drawingTools")
        #expect(overflow(narrowWindow) == "time curtain")
        let phone = rules(Self.iPhonePortrait, isPhone: true)
        #expect(bar(phone) == "| draw")
        #expect(phone.place(.drawingTools) == .bottomBar)
        #expect(overflow(phone) == "time curtain")
        #expect(bar(ToolbarRules(platform: .mac, surface: .remote, size: .regular, isDrawing: true)) == "| time | curtain draw drawingTools")
    }

    /// The remote puts the drawing items in the same place as the presenter.
    @Test(arguments: allRules.filter { $0.surface == .remote && $0.hasDrawing })
    func remoteDrawsLikeThePresenter(rules: ToolbarRules) {
        let presenter = ToolbarRules(platform: rules.platform, size: rules.size, isPhone: rules.isPhone, isDrawing: rules.isDrawing)
        for item in [Item.draw, .drawingTools] {
            #expect(rules.place(item) == presenter.place(item), "\(item)")
        }
        #expect(rules.isShown(.layout) == presenter.isShown(.layout))
    }

    // MARK: - Helpers

    /// The leading items, then "|" and the trailing items with a "|" for each separator; the
    /// document menu as "menu(…)".
    private func bar(_ rules: ToolbarRules) -> String {
        var words = Item.allCases.filter { rules.group(of: $0) == nil && rules.isInBar($0) }.map { "\($0)" }
        words.append("|")
        for group in rules.groups where group != .document || !rules.hasDocumentMenu {
            let items = Item.allCases.filter { rules.group(of: $0) == group && rules.isInBar($0) }
            if !items.isEmpty, rules.hasSeparator(before: group) { words.append("|") }
            words += items.map { "\($0)" }
        }
        let menu = Item.allCases.filter { rules.place($0) == .documentMenu }.map { "\($0)" }
        if !menu.isEmpty {
            if rules.hasSeparator(before: .document) { words.append("|") }
            words.append("menu(" + menu.joined(separator: " ") + ")")
        }
        return words.joined(separator: " ")
    }

    private func overflow(_ rules: ToolbarRules) -> String {
        Item.allCases.filter { rules.place($0) == .overflow }.map { "\($0)" }.joined(separator: " ")
    }
}
