import Observation
import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// The frames and page labels of the open PDF (NAV-10): what detection found and whether the
/// user wants build steps grouped.
@Observable
final class FrameModel {
    /// Presentation ▸ Group Build Steps, stored per document. Off: every page is its own frame.
    var groupsBuildSteps = true
    /// `nil` until detection finished. The last result stays until a recompiled PDF is
    /// analyzed, so frames do not fall apart for a moment on every reload (DOC-08).
    private(set) var analysis: DeckAnalysis?
    /// Follows `analysis`; built once, as every thumbnail reads it.
    private var numbers: SlideNumbers?

    func show(_ analysis: DeckAnalysis?) {
        self.analysis = analysis
        numbers = analysis.flatMap { analysis in
            analysis.labels.map { SlideNumbers(frames: analysis.frames, labels: $0) }
        }
    }

    /// The frames of a deck with `pageCount` pages. A result for another deck length is not used.
    func frames(pageCount: Int) -> DeckFrames {
        guard groupsBuildSteps, let analysis, analysis.frames.pageCount == pageCount else {
            return DeckFrames(pageCount: pageCount)
        }
        return analysis.frames
    }

    /// The page labels, if they tell more than the page numbers. Without grouping, pages count.
    func labels(pageCount: Int) -> PageLabels? {
        guard groupsBuildSteps, let analysis, analysis.frames.pageCount == pageCount else { return nil }
        return analysis.labels
    }

    /// The slide numbers; `nil` if page numbers are shown.
    func numbers(pageCount: Int) -> SlideNumbers? {
        labels(pageCount: pageCount) == nil ? nil : numbers
    }
}

extension View {
    /// Finds the frames of the PDF in the background, again after a reload (DOC-08) and when
    /// the split position changes, and stores Group Build Steps per document.
    func frameDetection(_ session: PresentationSession) -> some View {
        modifier(FrameDetectionModifier(session: session))
    }

    /// The menu shortcuts ⇧← and ⇧→. Off while a text field has the keyboard, where they
    /// select text (like `plainKeyShortcut(_:)`).
    fileprivate func frameShortcut(_ key: KeyEquivalent?) -> some View {
        modifier(FrameShortcut(key: key))
    }
}

private struct FrameDetectionModifier: ViewModifier {
    let session: PresentationSession

    private struct Request: Equatable {
        let cache: ObjectIdentifier
        let notesPosition: NotesPosition
    }

    func body(content: Content) -> some View {
        content
            // Low priority: opening the deck and rendering the first slides come first.
            .task(
                id: Request(cache: ObjectIdentifier(session.cache), notesPosition: session.notesDisplay.position),
                priority: .utility
            ) {
                let analysis = await FrameAnalyzer.analyze(
                    session.data, notesPosition: session.notesDisplay.position
                )
                guard !Task.isCancelled else { return }
                session.frameModel.show(analysis)
            }
            .onChange(of: session.frameModel.groupsBuildSteps) { _, groupsBuildSteps in
                session.companion.updateSettings { $0.groupsBuildSteps = groupsBuildSteps }
            }
    }
}

private struct FrameShortcut: ViewModifier {
    let key: KeyEquivalent?
    @FocusedValue(\.isEditingText) private var isEditingText

    func body(content: Content) -> some View {
        content
            .keyboardShortcut(key.map { KeyboardShortcut($0, modifiers: .shift) })
            .disabled(key != nil && isEditingText == true)
    }
}

/// Previous Frame, Next Frame and Group Build Steps (NAV-10): in the Presentation menu, and
/// on iPhone and iPad also in the toolbar's Layout menu.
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
        // Off while draw mode blocks slide changes (NAV-04).
        .disabled(session?.allowsPageSwitching != true)
        #if os(iOS)
        // Several frames in a row without opening the toolbar menu again.
        .menuActionDismissBehavior(assignsShortcuts ? .automatic : .disabled)
        #endif
        Toggle(isOn: groupsBuildSteps) { label("Group Build Steps", "square.stack") }
            .disabled(session == nil)
    }

    /// No symbols in the menu bar, where the slide items have none either.
    @ViewBuilder private func label(_ title: LocalizedStringKey, _ systemImage: String) -> some View {
        if assignsShortcuts { Text(title) } else { Label(title, systemImage: systemImage) }
    }

    private var groupsBuildSteps: Binding<Bool> {
        Binding {
            session?.frameModel.groupsBuildSteps ?? true
        } set: {
            session?.frameModel.groupsBuildSteps = $0
        }
    }
}
