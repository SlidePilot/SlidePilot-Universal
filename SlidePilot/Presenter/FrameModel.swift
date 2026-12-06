import Observation
import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// What the frames are found in: a version of the PDF and the half the audience sees.
/// Nonisolated, so the navigator's field state in Core can compare it (`NavigatorDeck`).
nonisolated struct FrameSource: Equatable, Sendable {
    private let session: UUID
    private let pdfVersion: Int
    let notesPosition: NotesPosition

    @MainActor init(_ session: PresentationSession) {
        self.session = session.id
        pdfVersion = session.pdfVersion
        notesPosition = session.notesDisplay.position
    }
}

/// The frames and page labels of the open PDF (NAV-10): what detection found and whether the
/// user wants build steps grouped.
@Observable
final class FrameModel {
    /// Presentation ▸ Group Build Steps, stored per document. Off: every page is its own frame.
    var groupsBuildSteps = true
    /// `nil` until detection finished. The last result stays until a recompiled PDF is
    /// analyzed, so frames do not fall apart for a moment on every reload (DOC-08).
    private(set) var analysis: DeckAnalysis?

    /// What detection last finished for, also when it found nothing.
    private(set) var source: FrameSource?

    func show(_ analysis: DeckAnalysis?, for source: FrameSource) {
        self.analysis = analysis
        self.source = source
    }

    /// The frames of a deck with `pageCount` pages. A result for another deck length is not used.
    func frames(pageCount: Int) -> DeckFrames {
        guard groupsBuildSteps, let analysis, analysis.frames.pageCount == pageCount else {
            return DeckFrames(pageCount: pageCount)
        }
        return analysis.frames
    }

    /// Whether detection finished for a deck of this length, or grouping is off.
    func knowsFrames(pageCount: Int) -> Bool {
        !groupsBuildSteps || analysis?.frames.pageCount == pageCount
    }

    /// The page labels, if they tell more than the page numbers. Without grouping, pages count.
    func labels(pageCount: Int) -> PageLabels? {
        guard groupsBuildSteps, let analysis, analysis.frames.pageCount == pageCount else { return nil }
        return analysis.labels
    }

    /// The slide numbers; `nil` if page numbers are shown.
    func numbers(pageCount: Int) -> SlideNumbers? {
        labels(pageCount: pageCount) == nil ? nil : analysis?.numbers
    }
}

extension View {
    /// Finds the frames of the PDF in the background, again after a reload (DOC-08) and when
    /// the split position changes, and stores Group Build Steps per document.
    func frameDetection(_ session: PresentationSession) -> some View {
        modifier(FrameDetectionModifier(session: session))
    }

    /// The menu shortcuts ⇧← and ⇧→. Off while a text field has the keyboard, where they
    /// select text, and while a sheet or a file panel is attached (like `plainKeyShortcut(_:)`).
    fileprivate func frameShortcut(_ key: KeyEquivalent?) -> some View {
        modifier(FrameShortcut(key: key))
    }
}

private struct FrameDetectionModifier: ViewModifier {
    let session: PresentationSession

    func body(content: Content) -> some View {
        let source = FrameSource(session)
        content
            // Low priority: opening the deck and rendering the first slides come first.
            .task(id: source, priority: .utility) {
                let analysis = await FrameAnalyzer.analyze(session.data, notesPosition: source.notesPosition)
                // After a reload this task is canceled only with the next view update.
                guard !Task.isCancelled, source == FrameSource(session) else { return }
                session.frameModel.show(analysis, for: source)
                session.notes.framesDidArrive()
            }
            .onChange(of: session.frameModel.groupsBuildSteps) { _, groupsBuildSteps in
                session.companion.updateSettings { $0.groupsBuildSteps = groupsBuildSteps }
            }
    }
}

private struct FrameShortcut: ViewModifier {
    let key: KeyEquivalent?
    @FocusedValue(\.isEditingText) private var isEditingText
    @FocusedValue(\.hasAttachedModal) private var hasAttachedModal

    func body(content: Content) -> some View {
        content
            .keyboardShortcut(key.map { KeyboardShortcut($0, modifiers: .shift) })
            .disabled(key != nil && (isEditingText == true || hasAttachedModal == true))
    }
}

/// Previous Frame and Next Frame (NAV-10): in the Presentation menu, and on iPhone and iPad
/// in the menu of the toolbar's Go Back button (`GoBackButton`).
struct FrameMenuItems: View {
    let session: PresentationSession?
    /// Only the menu bar declares the shortcuts, so they exist once.
    var assignsShortcuts = false

    var body: some View {
        Group {
            Button { session?.showPreviousFrame() } label: { label("Previous Frame", "backward.end") }
                .frameShortcut(assignsShortcuts ? .leftArrow : nil)
            Button { session?.nextFrameCommand() } label: { label("Next Frame", "forward.end") }
                .frameShortcut(assignsShortcuts ? .rightArrow : nil)
        }
        // Off while slide changes are blocked.
        .disabled(session?.allowsPageSwitching != true)
        #if os(iOS)
        // Several frames in a row without opening the toolbar menu again.
        .menuActionDismissBehavior(assignsShortcuts ? .automatic : .disabled)
        #endif
    }

    /// No symbols in the menu bar, where the slide items have none either.
    @ViewBuilder private func label(_ title: LocalizedStringKey, _ systemImage: String) -> some View {
        if assignsShortcuts { Text(title) } else { Label(title, systemImage: systemImage) }
    }
}

/// Group Build Steps (NAV-10): in the View menu next to Share Notes Between Build Steps, and
/// on iPhone and iPad in the menu of the toolbar's Go Back button.
struct GroupBuildStepsToggle: View {
    let session: PresentationSession?
    /// The menu bar's items have no symbols.
    var showsSymbol = true

    var body: some View {
        Toggle(isOn: groupsBuildSteps) {
            if showsSymbol {
                Label("Group Build Steps", systemImage: "square.stack")
            } else {
                Text("Group Build Steps")
            }
        }
        .disabled(session == nil)
    }

    private var groupsBuildSteps: Binding<Bool> {
        Binding {
            session?.frameModel.groupsBuildSteps ?? true
        } set: {
            session?.frameModel.groupsBuildSteps = $0
        }
    }
}
