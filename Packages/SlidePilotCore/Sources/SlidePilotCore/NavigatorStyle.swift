/// How the slide navigator arranges the thumbnails (LAY-11), or the PDF's outline instead
/// (LAY-12). One choice for the whole app.
public enum NavigatorStyle: String, CaseIterable, Sendable {
    case list, grid, contents

    /// The user defaults key of the stored choice.
    public static let storageKey = "navigatorStyle"

    /// The style the navigator shows: a PDF without an outline shows the list instead of the
    /// contents, and the stored choice stays for the next PDF.
    public func shown(hasOutline: Bool) -> NavigatorStyle {
        self == .contents && !hasOutline ? .list : self
    }
}
