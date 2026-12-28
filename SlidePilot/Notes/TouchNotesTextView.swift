#if os(iOS)
import SlidePilotCore
import SlidePilotRendering
import SwiftUI
import UIKit

/// The notes text view on iPad (NOTES-04).
///
/// A `UITextView`, because SwiftUI's `TextEditor` cannot do what the notes need: its
/// `AttributedString` formatting has no lists and no paragraph spacing, and its SwiftUI
/// font attributes cannot be written as RTF, the notes' storage format (NOTES-10). The
/// text view brings the system's text formatting panel (alignment, lists, styles) through
/// its edit menu. This and the Mac's `NotesTextView` are the only AppKit/UIKit text views.
struct NotesTextView: UIViewRepresentable {
    let model: NotesModel
    let page: Int
    let actions: NotesTextActions

    private static let containerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
    /// Where the first line of text starts, for the empty notes' placeholder: the container
    /// inset plus the default line fragment padding (5 pt).
    static let textInsets = EdgeInsets(top: containerInset.top, leading: containerInset.left + 5, bottom: 0, trailing: containerInset.right + 5)

    func makeCoordinator() -> TouchNotesTextCoordinator {
        TouchNotesTextCoordinator(model: model)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = NotesUITextView()
        textView.allowsEditingTextAttributes = true
        textView.backgroundColor = .secondarySystemBackground
        textView.textColor = .label
        textView.textContainerInset = Self.containerInset
        textView.keyboardDismissMode = .interactive
        textView.accessibilityLabel = String(localized: "Notes")
        textView.delegate = context.coordinator
        textView.textStorage.delegate = context.coordinator
        actions.textView = textView
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        let coordinator = context.coordinator
        textView.isEditable = model.isAvailable
        // UITextView has no placeholder for VoiceOver; the hint reads it after "Notes".
        textView.accessibilityHint = model.placeholder(forPage: page)?.joined(separator: " ")
        if !coordinator.shows(page: page) {
            coordinator.load(into: textView, page: page)
        }
        if textView.text.isEmpty,
           let attributes = coordinator.typingAttributes(forEmptyPage: page, current: textView.typingAttributes) {
            textView.typingAttributes = attributes
        }
        if !model.isEditing, textView.isFirstResponder {
            textView.resignFirstResponder()
        }
    }

    /// Hiding the notes while editing ends editing and clears undo (NOTES-04).
    static func dismantleUIView(_ textView: UITextView, coordinator: TouchNotesTextCoordinator) {
        textView.undoManager?.removeAllActions()
        coordinator.dismantle()
    }
}

/// A text view with its own undo history and the automatic lists (NOTES-13). The
/// responder chain's undo manager belongs to the PDF document: text edits registered
/// there would mark the PDF edited.
private final class NotesUITextView: UITextView {
    private let notesUndoManager = UndoManager()

    override var undoManager: UndoManager? { notesUndoManager }

    /// Escape on a hardware keyboard finishes editing, like ⌘↩ and tapping outside
    /// (NOTES-04, changed). The text view handles the key, so no other Escape action runs.
    override var keyCommands: [UIKeyCommand]? {
        let finish = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(finishEditing))
        finish.wantsPriorityOverSystemBehavior = true
        return [finish] + (super.keyCommands ?? [])
    }

    /// Escape while composing (e.g. Japanese input) stays with the input method.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(finishEditing) {
            return isFirstResponder && markedTextRange == nil
        }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc private func finishEditing() {
        resignFirstResponder()
    }

    /// `* ` or `- ` at the start of a line starts a list; Return on an empty list item
    /// ends it. The space is typed first, so Undo right after the conversion brings back
    /// the typed characters.
    override func insertText(_ text: String) {
        if text == "\n", let edit = NotesList.editForReturn(in: textStorage, selection: selectedRange, typingAttributes: typingAttributes) {
            apply(edit)
            return
        }
        super.insertText(text)
        if text == " ", markedTextRange == nil, let edit = NotesList.editAfterTypingSpace(in: textStorage, caret: selectedRange.location) {
            apply(edit)
        }
    }

    /// Backspace at the start of a list item removes its marker.
    override func deleteBackward() {
        if let edit = NotesList.editForBackspace(in: textStorage, selection: selectedRange, typingAttributes: typingAttributes) {
            apply(edit)
        } else {
            super.deleteBackward()
        }
    }

    /// Applies a list edit as its own undo step. UITextView has no public way to make a
    /// paragraph style change undoable, so the inverse edit is registered here.
    private func apply(_ edit: NotesList.Edit) {
        let inverse = edit.inverse(in: textStorage, selection: selectedRange, typingAttributes: typingAttributes)
        notesUndoManager.registerUndo(withTarget: self) { textView in
            textView.apply(inverse)
        }
        textStorage.replaceCharacters(in: edit.range, with: edit.replacement)
        selectedRange = edit.selection
        typingAttributes = edit.typingAttributes
        delegate?.textViewDidChange?(self)
    }
}

final class TouchNotesTextCoordinator: NotesTextCoordinator, UITextViewDelegate {
    func load(into textView: UITextView, page: Int) {
        load(page: page, selection: textView.selectedRange) { text, selection in
            textView.attributedText = text
            textView.selectedRange = selection
            textView.undoManager?.removeAllActions()
        }
    }

    func dismantle() {
        model.setComposing(false)
        model.finishEditing()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        if !model.isEditing {
            model.isEditing = true
        }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        model.setComposing(false)
        if model.isEditing {
            model.isEditing = false
        }
    }

    /// Marked text also ends without a change of the text, e.g. when the input method drops it.
    func textViewDidChangeSelection(_ textView: UITextView) {
        model.setComposing(textView.markedTextRange != nil)
    }

    func textViewDidChange(_ textView: UITextView) {
        model.setComposing(textView.markedTextRange != nil)
        textChanged(textView.attributedText)
    }
}
#endif
