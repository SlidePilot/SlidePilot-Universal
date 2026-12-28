import SlidePilotCore
import SlidePilotRendering
import SwiftUI

#if os(macOS)
typealias TextStorageEditActions = NSTextStorageEditActions
#else
typealias TextStorageEditActions = NSTextStorage.EditActions
#endif

/// Which note the notes text view shows, and how its text comes and goes: what the Mac's and
/// the iPad's text view share (NOTES-04). A subclass per platform is the text view's delegate.
class NotesTextCoordinator: NSObject, NSTextStorageDelegate {
    let model: NotesModel
    /// The page and the note the text view shows.
    private(set) var page: Int?
    private var loadedNote: Data?
    private var isLoading = false

    init(model: NotesModel) {
        self.model = model
    }

    /// Whether the text view already shows the note of `page`. Build steps that share a note
    /// (NOTES-14) keep the text as it is, with its scroll position, selection and undo.
    func shows(page: Int) -> Bool {
        guard let shown = self.page, loadedNote == model.note(forPage: page) else { return false }
        guard shown != page else { return true }
        guard model.sharesNote(shown, page) else { return false }
        self.page = page
        return true
    }

    /// Shows the notes of `page`. On the same page (new font size, replaced notes) the
    /// selection stays.
    /// - Parameters:
    ///   - selection: The text view's selection before.
    ///   - show: Puts the text and the selection into the text view and clears its undo, whose
    ///     actions refer to the text that was replaced.
    func load(page: Int, selection: NSRange, show: (NSAttributedString, NSRange) -> Void) {
        isLoading = true
        defer { isLoading = false }
        let isSamePage = self.page == page
        let text = NSMutableAttributedString(attributedString: model.text(forPage: page) ?? NSAttributedString())
        text.addAttribute(.foregroundColor, value: Self.textColor, range: NSRange(location: 0, length: text.length))
        let location = isSamePage ? min(selection.location, text.length) : 0
        let length = isSamePage ? min(selection.length, text.length - location) : 0
        show(text, NSRange(location: location, length: length))
        self.page = page
        loadedNote = model.note(forPage: page)
    }

    /// The text view's text changed: by the user, or by `load`, which stores nothing.
    func textChanged(_ text: NSAttributedString) {
        guard !isLoading, let page else { return }
        model.setText(text, forPage: page, replacing: loadedNote)
        loadedNote = model.note(forPage: page)
    }

    /// The typing attributes that give text typed on an empty page the notes font size
    /// (NOTES-05); `nil` when `current` has that size, so bold or italic chosen before typing
    /// stays.
    func typingAttributes(forEmptyPage page: Int, current: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any]? {
        let size = model.fontSize(forPage: page)
        guard (current[.font] as? NotesFont)?.pointSize != size else { return nil }
        return [.font: NotesFont.systemFont(ofSize: size), .foregroundColor: Self.textColor]
    }

    /// Notes always use the system text color (NOTES-04): colors from the font or formatting
    /// panel or pasted text are replaced before they are drawn.
    /// Nonisolated like the delegate protocol; it touches only its arguments.
    nonisolated func textStorage(
        _ textStorage: NSTextStorage,
        willProcessEditing editedMask: TextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedRange.length > 0 else { return }
        textStorage.removeAttribute(.backgroundColor, range: editedRange)
        textStorage.addAttribute(.foregroundColor, value: Self.textColor, range: editedRange)
    }

    #if os(macOS)
    nonisolated private static var textColor: NSColor { .textColor }
    #else
    nonisolated private static var textColor: UIColor { .label }
    #endif
}
