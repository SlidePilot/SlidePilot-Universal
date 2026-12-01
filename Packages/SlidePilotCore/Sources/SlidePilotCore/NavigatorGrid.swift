/// The slide navigator's grid (LAY-11).
public enum NavigatorGrid {
    /// As many columns of at least `minimumItemWidth` as fit into `width`, at least one.
    public static func columns(width: Double, minimumItemWidth: Double, spacing: Double) -> Int {
        let slot = minimumItemWidth + spacing
        guard slot > 0, width.isFinite else { return 1 }
        return max(Int((width + spacing) / slot), 1)
    }
}
