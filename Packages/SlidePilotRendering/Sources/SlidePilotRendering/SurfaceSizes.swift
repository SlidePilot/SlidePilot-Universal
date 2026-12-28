import Foundation
import Synchronization

/// The sizes at which slides are shown right now: presenter, audience screen, next-slide
/// preview, notes half and remote controllers. `RenderCache` renders a slide at the largest of
/// them, so every surface can use the same image (PRE-01, ADR 0005).
///
/// Belongs to the document, not to one cache: the cache of a reloaded PDF (DOC-08) knows the
/// sizes before the first surface asks it for an image. A lock instead of an actor, so a surface
/// that disappears is gone at once and in order with the others.
public final class SurfaceSizes: Sendable {
    fileprivate struct Surface {
        let region: PageRegion
        let box: PixelSize
    }

    private let surfaces = Mutex<[UUID: Surface]>([:])

    public init() {}

    /// The boxes in which `region` is shown now.
    func boxes(showing region: PageRegion) -> [PixelSize] {
        surfaces.withLock { surfaces in
            surfaces.values.filter { $0.region == region }.map(\.box)
        }
    }

    fileprivate func set(_ surface: Surface?, for id: UUID) {
        surfaces.withLock { $0[id] = surface }
    }
}

/// The entry of one surface in the `SurfaceSizes` of the document it shows. The surface keeps it
/// and withdraws it when it disappears; releasing it withdraws it too.
@MainActor
public final class SurfaceRegistration {
    private let id = UUID()
    private var sizes: SurfaceSizes?

    public init() {}

    /// Registers the surface with `sizes`, or updates its entry. A surface that now shows
    /// another document (the external display follows the active window) leaves the old one.
    public func update(in sizes: SurfaceSizes, region: PageRegion, box: PixelSize) {
        if self.sizes !== sizes { withdraw() }
        self.sizes = sizes
        sizes.set(.init(region: region, box: box), for: id)
    }

    public func withdraw() {
        sizes?.set(nil, for: id)
        sizes = nil
    }

    deinit {
        sizes?.set(nil, for: id)
    }
}
