import CoreGraphics

/// The target pages of a PDF's internal links (NAV-10), read with CoreGraphics: on iOS,
/// PDFKit takes about 25 ms per page for the annotations, several seconds for a long deck.
/// Not for showing links (`SlideLink`): it only knows `/GoTo` targets.
struct PDFLinkTargets {
    private let document: CGPDFDocument
    /// Pages by the address of their dictionary, which CoreGraphics creates once per document.
    private var pages: [CGPDFDictionaryRef: Int] = [:]
    private var namedPages: [String: Int] = [:]

    init(document: CGPDFDocument) {
        self.document = document
        for index in 0..<document.numberOfPages {
            if let dictionary = document.page(at: index + 1)?.dictionary {
                pages[dictionary] = index
            }
        }
        guard let catalog = document.catalog else { return }
        // PDF 1.1 names, then the name tree that pdfTeX writes.
        if let destinations = Self.dictionary(catalog, "Dests") {
            var names: [String: Int] = [:]
            CGPDFDictionaryApplyBlock(destinations, { key, object, _ in
                names[String(cString: key)] = page(of: object)
                return true
            }, nil)
            namedPages = names
        }
        if let names = Self.dictionary(catalog, "Names"), let tree = Self.dictionary(names, "Dests") {
            var visited: Set<CGPDFDictionaryRef> = []
            collectNames(tree, visited: &visited)
        }
    }

    /// The links of a page in the order of the PDF: the target page, or `nil` for links
    /// without one (named actions, URLs).
    func links(onPage index: Int) -> [Int?] {
        guard let page = document.page(at: index + 1)?.dictionary else { return [] }
        var annotations: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(page, "Annots", &annotations), let annotations else { return [] }
        var links: [Int?] = []
        for index in 0..<CGPDFArrayGetCount(annotations) {
            var annotation: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                  Self.name(annotation, "Subtype") == "Link"
            else { continue }
            links.append(target(of: annotation))
        }
        return links
    }

    private func target(of link: CGPDFDictionaryRef) -> Int? {
        if let action = Self.dictionary(link, "A") {
            return Self.name(action, "S") == "GoTo" ? destination(action, "D") : nil
        }
        return destination(link, "Dest")
    }

    private func destination(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Int? {
        var object: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(dictionary, key, &object), let object else { return nil }
        var string: CGPDFStringRef?
        if CGPDFObjectGetValue(object, .string, &string), let string {
            return Self.text(string).flatMap { namedPages[$0] }
        }
        var name: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(object, .name, &name), let name {
            return namedPages[String(cString: name)]
        }
        return page(of: object)
    }

    /// The page of an explicit destination: an array that starts with the page, also as `/D`
    /// of a dictionary.
    private func page(of object: CGPDFObjectRef) -> Int? {
        var array: CGPDFArrayRef?
        if !CGPDFObjectGetValue(object, .array, &array) {
            var dictionary: CGPDFDictionaryRef?
            guard CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary else { return nil }
            CGPDFDictionaryGetArray(dictionary, "D", &array)
        }
        var page: CGPDFDictionaryRef?
        guard let array, CGPDFArrayGetDictionary(array, 0, &page), let page else { return nil }
        return pages[page]
    }

    /// `visited` and `depth` guard against a damaged tree that refers to itself or never ends;
    /// real ones have a few levels.
    private mutating func collectNames(
        _ node: CGPDFDictionaryRef, visited: inout Set<CGPDFDictionaryRef>, depth: Int = 0
    ) {
        guard depth < 64, visited.insert(node).inserted else { return }
        var names: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(node, "Names", &names), let names {
            for index in stride(from: 0, to: CGPDFArrayGetCount(names) - 1, by: 2) {
                var key: CGPDFStringRef?
                var value: CGPDFObjectRef?
                guard CGPDFArrayGetString(names, index, &key), let key, let text = Self.text(key),
                      CGPDFArrayGetObject(names, index + 1, &value), let value
                else { continue }
                namedPages[text] = page(of: value)
            }
        }
        var kids: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(node, "Kids", &kids), let kids {
            for index in 0..<CGPDFArrayGetCount(kids) {
                var kid: CGPDFDictionaryRef?
                if CGPDFArrayGetDictionary(kids, index, &kid), let kid {
                    collectNames(kid, visited: &visited, depth: depth + 1)
                }
            }
        }
    }

    private static func dictionary(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(dictionary, key, &value) ? value : nil
    }

    private static func name(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, key, &value), let value else { return nil }
        return String(cString: value)
    }

    private static func text(_ string: CGPDFStringRef) -> String? {
        CGPDFStringCopyTextString(string) as String?
    }
}
