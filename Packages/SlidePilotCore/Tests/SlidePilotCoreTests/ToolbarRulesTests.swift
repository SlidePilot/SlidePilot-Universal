import SlidePilotCore
import Testing

@Suite
struct ToolbarRulesTests {
    typealias Item = ToolbarRules.Item

    // MARK: - Every combination

    /// Every platform, surface, size, draw mode, notes editing and external display.
    static let allRules: [ToolbarRules] = {
        var rules: [ToolbarRules] = []
        for platform in ToolbarRules.Platform.allCases {
            for surface in ToolbarRules.Surface.allCases {
                for widthCompact in [false, true] {
                    for heightCompact in [false, true] {
                        for drawing in [false, true] {
                            for notes in [false, true] {
                                for display in [false, true] {
                                    for time in [false, true] {
                                        rules.append(ToolbarRules(
                                            platform: platform, surface: surface,
                                            size: PresenterSize(isWidthCompact: widthCompact, isHeightCompact: heightCompact),
                                            isDrawing: drawing, isEditingNotes: notes,
                                            hasExternalDisplay: display, hasTime: time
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
    func overflowOnlyInACompactBar(rules: ToolbarRules) {
        for item in Item.allCases where rules.place(item) == .overflow {
            #expect(rules.isCompact, "\(item) in the overflow menu of a regular bar")
        }
    }

    @Test(arguments: allRules)
    func documentMenuOnlyInCompactHeightWithARegularBar(rules: ToolbarRules) {
        let expected = rules.platform == .touch && rules.surface == .presenter
            && !rules.isCompact && rules.size.isHeightCompact
        #expect(rules.hasDocumentMenu == expected)
        for item in Item.allCases where rules.place(item) == .documentMenu {
            #expect(rules.group(of: item) == .document, "\(item)")
        }
    }

    @Test(arguments: allRules)
    func macAndRemoteKeepEveryItemInTheBar(rules: ToolbarRules) {
        guard rules.platform == .mac || rules.surface == .remote else { return }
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
        #expect(rules.isInBar(.drawingTools))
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
        let groupsInBar = ToolbarRules.Group.allCases.filter { group in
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

    @Test func compactWidthMakesTheBarCompact() {
        #expect(PresenterSize(isWidthCompact: true, isHeightCompact: false).hasCompactBar)
        #expect(PresenterSize(isWidthCompact: true, isHeightCompact: true).hasCompactBar)
        // A large iPhone in landscape gets the regular bar.
        #expect(!PresenterSize(isWidthCompact: false, isHeightCompact: true).hasCompactBar)
        #expect(!PresenterSize.regular.hasCompactBar)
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
            == "goBack | time | pointer curtain | draw drawingTools | fileTransfer settings")
        #expect(bar(ToolbarRules(platform: .touch, size: .regular, isEditingNotes: true))
            == "navigator goBack done | time | pointer curtain draw | externalDisplay | layout notes fileTransfer settings")
    }

    @Test func largeIPhoneInLandscapeHasTheIPadBarWithADocumentMenu() {
        #expect(bar(ToolbarRules(platform: .touch, size: Self.iPhoneLandscapeLarge))
            == "navigator goBack | time | pointer curtain draw | externalDisplay | menu(layout notes fileTransfer settings)")
        #expect(bar(ToolbarRules(platform: .touch, size: Self.iPhoneLandscapeLarge, isDrawing: true))
            == "goBack | time | pointer curtain | draw drawingTools | externalDisplay | menu(fileTransfer settings)")
        #expect(bar(ToolbarRules(platform: .touch, size: Self.iPhoneLandscapeLarge, isEditingNotes: true))
            == "navigator goBack done | time | pointer curtain draw | externalDisplay | menu(layout notes fileTransfer settings)")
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

    @Test func remoteBar() {
        for size in [PresenterSize.regular, Self.iPhonePortrait, Self.iPhoneLandscapeLarge] {
            let rules = ToolbarRules(platform: .touch, surface: .remote, size: size, isDrawing: true, isEditingNotes: true)
            #expect(bar(rules) == "| time | curtain | layout")
            #expect(overflow(rules).isEmpty)
        }
        #expect(bar(ToolbarRules(platform: .mac, surface: .remote, size: .regular, hasTime: false)) == "| curtain | layout")
        #expect(ToolbarRules(platform: .touch, surface: .remote, size: Self.iPhonePortrait).timeStyle == .menu)
    }

    // MARK: - Helpers

    /// The leading items, then "|" and the trailing items with a "|" for each separator; the
    /// document menu as "menu(…)".
    private func bar(_ rules: ToolbarRules) -> String {
        var words = Item.allCases.filter { rules.group(of: $0) == nil && rules.isInBar($0) }.map { "\($0)" }
        words.append("|")
        var lastGroup: ToolbarRules.Group?
        for item in Item.allCases where rules.isInBar(item) {
            guard let group = rules.group(of: item) else { continue }
            if group != lastGroup, rules.hasSeparator(before: group) { words.append("|") }
            lastGroup = group
            words.append("\(item)")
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
