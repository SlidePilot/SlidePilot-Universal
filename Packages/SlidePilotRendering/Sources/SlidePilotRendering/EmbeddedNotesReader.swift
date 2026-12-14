import CoreGraphics
import PDFKit
import SlidePilotCore

/// Reads the text annotations of a PDF (NOTES-15) with CoreGraphics, which is much faster
/// than PDFKit's annotation objects (see `PDFLinkTargets`). Every `/Text` annotation counts,
/// hidden ones included, in the order of the page's `/Annots` array. Other annotation types
/// are left out.
enum EmbeddedNotesReader {
    static func notes(of document: CGPDFDocument) -> EmbeddedNotes {
        let pages = (0..<document.numberOfPages).map { index in
            document.page(at: index + 1)?.dictionary.map(texts(onPage:)) ?? []
        }
        return EmbeddedNotes(pages: pages)
    }

    private static func texts(onPage page: CGPDFDictionaryRef) -> [String] {
        var annotations: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(page, "Annots", &annotations), let annotations else { return [] }
        var texts: [String] = []
        for index in 0..<CGPDFArrayGetCount(annotations) {
            var annotation: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                  isTextNote(annotation)
            else { continue }
            var contents: CGPDFStringRef?
            guard CGPDFDictionaryGetString(annotation, "Contents", &contents), let contents,
                  let text = CGPDFStringCopyTextString(contents) as String?
            else { continue }
            texts.append(text)
        }
        return texts
    }

    private static func isTextNote(_ annotation: CGPDFDictionaryRef) -> Bool {
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(annotation, "Subtype", &subtype), let subtype else { return false }
        return String(cString: subtype) == "Text"
    }
}

extension PDFPage {
    /// Hides the icons of sticky notes and their pop-ups on this in-memory page, so they are
    /// never drawn on a slide (NOTES-15): the audience must not see the presenter's notes.
    /// The PDF data itself is not changed; other annotation types still draw.
    func hideTextNotes() {
        for annotation in annotations where annotation.type == "Text" {
            annotation.shouldDisplay = false
            annotation.popup?.shouldDisplay = false
        }
    }
}
