/// What waits for a step of the sync engine: each element once, in the order it was marked, so a
/// run can be repeated.
struct SyncMarks<Element: Hashable & Sendable>: Sendable {
    private var order: [Element] = []
    /// Where `order` starts; what was taken before it goes once nothing is left.
    private var start = 0
    private var marked: Set<Element> = []

    var isEmpty: Bool { marked.isEmpty }
    var first: Element? { isEmpty ? nil : order[start] }

    /// Does nothing if it is marked already.
    mutating func insert(_ element: Element) {
        if marked.insert(element).inserted { order.append(element) }
    }

    /// An element taken can be marked again, behind the others.
    mutating func popFirst() -> Element? {
        guard let first else { return nil }
        marked.remove(first)
        start += 1
        if isEmpty { (order, start) = ([], 0) }
        return first
    }
}
