#if os(macOS)
import AppKit
import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// The notes text view on the Mac (NOTES-04).
///
/// An `NSTextView`, because SwiftUI's `TextEditor` cannot do what the notes need: its
/// `AttributedString` formatting has no lists, no paragraph spacing and no List…/Spacing…
/// panels, and its SwiftUI font attributes cannot be written as RTF, the notes' storage
/// format (NOTES-10). This and `TouchNotesTextView` are the only AppKit/UIKit text views.
struct NotesTextView: NSViewRepresentable {
    let model: NotesModel
    let page: Int
    let actions: NotesTextActions

    private static let containerInset = NSSize(width: 6, height: 8)
    /// Where the first line of text starts, for the empty notes' placeholder: the container
    /// inset plus the default line fragment padding (5 pt).
    static let textInsets = EdgeInsets(top: containerInset.height, leading: containerInset.width + 5, bottom: 0, trailing: containerInset.width + 5)

    func makeCoordinator() -> MacNotesTextCoordinator {
        MacNotesTextCoordinator(model: model)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = FocusReportingTextView()
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFontPanel = true
        textView.usesRuler = true
        textView.isRulerVisible = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .textColor
        textView.textContainerInset = Self.containerInset
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(String(localized: "Notes"))
        textView.delegate = context.coordinator
        textView.textStorage?.delegate = context.coordinator
        textView.onFocusChange = { [model] isFocused in
            if !isFocused { model.setComposing(false) }
            if model.isEditing != isFocused {
                model.isEditing = isFocused
            }
        }
        actions.textView = textView

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        let coordinator = context.coordinator
        textView.isEditable = model.isAvailable
        textView.setAccessibilityPlaceholderValue(model.placeholder(forPage: page)?.joined(separator: " "))
        if !coordinator.shows(page: page) {
            coordinator.load(into: textView, page: page)
        }
        if textView.string.isEmpty,
           let attributes = coordinator.typingAttributes(forEmptyPage: page, current: textView.typingAttributes) {
            textView.typingAttributes = attributes
        }
        // Finishing hands the keyboard to the window's SwiftUI content, where the slide
        // keys are (NAV-01); with no first responder at all they would not arrive.
        if !model.isEditing, let window = textView.window, window.firstResponder === textView {
            window.makeFirstResponder(window.contentView)
        }
    }

    /// Hiding the notes while editing gives the keys back to the slides and clears undo
    /// (NOTES-04).
    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: MacNotesTextCoordinator) {
        coordinator.dismantle(scrollView.documentView as? NSTextView)
    }
}

/// Reports when the text view gets or loses the keyboard, for the plain-letter shortcuts
/// (NOTES-04), and adds the automatic lists (NOTES-13).
private final class FocusReportingTextView: NSTextView {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        // AppKit gives the keyboard to the window's first key view while the window is
        // being shown, which would be the notes; the slides keep it instead (NAV-01).
        // Clicks, Tab and VoiceOver still reach the notes once the window is on screen.
        guard window?.isVisible == true else { return false }
        let accepted = super.becomeFirstResponder()
        if accepted {
            onFocusChange?(true)
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            onFocusChange?(false)
        }
        return accepted
    }

    // MARK: Automatic lists (NOTES-13)

    /// `* ` or `- ` at the start of a line starts a list. The space is typed first, so
    /// Undo right after the conversion brings back the typed characters.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string
        guard typed == " ", !hasMarkedText(), let textStorage,
              let edit = NotesList.editAfterTypingSpace(in: textStorage, caret: selectedRange().location)
        else { return }
        apply(edit)
    }

    /// Return on an empty list item ends the list.
    override func insertNewline(_ sender: Any?) {
        if let textStorage, let edit = NotesList.editForReturn(in: textStorage, selection: selectedRange(), typingAttributes: typingAttributes) {
            apply(edit)
        } else {
            super.insertNewline(sender)
        }
    }

    /// Backspace at the start of a list item removes its marker.
    override func deleteBackward(_ sender: Any?) {
        if let textStorage, let edit = NotesList.editForBackspace(in: textStorage, selection: selectedRange(), typingAttributes: typingAttributes) {
            apply(edit)
        } else {
            super.deleteBackward(sender)
        }
    }

    /// Applies a list edit as its own undo step, through the text view's own change
    /// handling (undo, delegate, text storage delegate).
    private func apply(_ edit: NotesList.Edit) {
        breakUndoCoalescing()
        guard shouldChangeText(in: edit.range, replacementString: edit.replacement.string) else { return }
        textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
        didChangeText()
        setSelectedRange(edit.selection)
        typingAttributes = edit.typingAttributes
        breakUndoCoalescing()
    }
}

final class MacNotesTextCoordinator: NotesTextCoordinator, NSTextViewDelegate {
    /// The notes' own undo history. The window's undo manager belongs to the PDF document:
    /// text edits registered there would mark the PDF edited, and macOS would ask to save
    /// or duplicate the PDF.
    private let undoManager = UndoManager()

    func load(into textView: NSTextView, page: Int) {
        load(page: page, selection: textView.selectedRange()) { text, selection in
            textView.textStorage?.setAttributedString(text)
            textView.setSelectedRange(selection)
            textView.undoManager?.removeAllActions()
        }
    }

    func dismantle(_ textView: NSTextView?) {
        model.setComposing(false)
        textView?.undoManager?.removeAllActions()
        model.finishEditing()
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        undoManager
    }

    /// Escape and ⌘↩ finish editing, like clicking outside (NOTES-04, changed). Handling
    /// Escape here keeps NSTextView's completion list from opening and stops the key, so
    /// no other Escape action runs. ⌘↩ has no key binding, so it arrives as `noop:`; the
    /// Mac has no Done button that would carry it as a shortcut. Keys while composing stay
    /// with the input method.
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText(),
              commandSelector == #selector(NSResponder.cancelOperation(_:))
              || commandSelector == Selector(("noop:")) && Self.isCommandReturn(NSApp.currentEvent)
        else { return false }
        model.finishEditing()
        return true
    }

    private static func isCommandReturn(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        return modifiers == .command && (event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\u{3}")
    }

    /// Marked text also ends without a change of the text, e.g. when the input method drops it.
    func textViewDidChangeSelection(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView else { return }
        model.setComposing(textView.hasMarkedText())
    }

    func textDidChange(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView else { return }
        model.setComposing(textView.hasMarkedText())
        textChanged(textView.attributedString())
    }
}
#endif
