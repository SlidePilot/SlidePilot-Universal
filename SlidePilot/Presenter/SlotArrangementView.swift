import SlidePilotCore
import SwiftUI

/// The visible slots of a presenter layout in its arrangement (LAY-01 to LAY-04): columns
/// with a draggable separator, the pair of small slots of a triple arrangement, and the
/// padding around each slot. Shared by the presenter and the remote (REM-07), which fill the
/// slots with their own content.
///
/// `cell` is applied to each padded slot, inside the Mac columns, which host their own views.
struct SlotArrangementView<Slot: View, Cell: ViewModifier>: View {
    let layout: PresenterLayoutModel
    /// The space around each slot (LAY-04).
    let padding: CGFloat
    let cell: Cell
    @ViewBuilder let slot: (PresenterSlot) -> Slot

    init(
        layout: PresenterLayoutModel, padding: CGFloat, cell: Cell = EmptyModifier(),
        @ViewBuilder slot: @escaping (PresenterSlot) -> Slot
    ) {
        self.layout = layout
        self.padding = padding
        self.cell = cell
        self.slot = slot
    }

    var body: some View {
        let slots = layout.layout.visibleSlots
        let arrangement = layout.arrangement
        Group {
            switch arrangement {
            case .single:
                single(slots[0])
            case .double:
                columns(arrangement) {
                    single(slots[0])
                } trailing: {
                    single(slots[1])
                }
            case .tripleLeft:
                columns(arrangement) {
                    single(slots[2])
                } trailing: {
                    stack(slots[0], slots[1])
                }
            case .tripleRight:
                columns(arrangement) {
                    stack(slots[0], slots[1])
                } trailing: {
                    single(slots[2])
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(iOS)
        // The slot pickers name the places by the stacked columns (LAY-04). The same test
        // as `TouchSplitView`, which fills this view.
        .onGeometryChange(for: Bool.self) { proxy in
            PresenterSplit.stacksVertically(width: proxy.size.width, height: proxy.size.height, separatorWidth: 1)
        } action: { [layout] isStacked in
            layout.isStacked = isStacked
        }
        #endif
    }

    private func single(_ kind: PresenterSlot) -> some View {
        slot(kind)
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(cell)
    }

    /// The two small slots of a triple arrangement, each half the column (LAY-03): on top
    /// of each other in a column, side by side once the window stacks the columns into
    /// rows, so the slides stay as large as the row allows (#206).
    private func stack(_ first: PresenterSlot, _ second: PresenterSlot) -> some View {
        let sideBySide = layout.isStacked
        let pair = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        let leadingEdge: Edge.Set = sideBySide ? .leading : .top
        let trailingEdge: Edge.Set = sideBySide ? .trailing : .bottom
        let across: Edge.Set = sideBySide ? .vertical : .horizontal
        return pair {
            slot(first)
                .padding(across.union(leadingEdge), padding)
                .padding(trailingEdge, padding / 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(cell)
            slot(second)
                .padding(across.union(trailingEdge), padding)
                .padding(leadingEdge, padding / 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(cell)
        }
    }

    @ViewBuilder
    private func columns<Leading: View, Trailing: View>(
        _ arrangement: PresenterArrangement,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        let fraction = layout.leadingFraction(in: arrangement)
        #if os(macOS)
        let onDrag = { [layout] (fraction: Double) in layout.setLeadingFraction(fraction, in: arrangement) }
        MacSplitView(fraction: fraction, onDrag: onDrag, leading: leading, trailing: trailing)
            .frame(minWidth: 2 * PresenterSplit.minimumColumnWidth + 1)
        #else
        // The stacked rows keep their own position (#256).
        TouchSplitView(
            fraction: fraction, stackedFraction: layout.leadingFraction(in: arrangement, stacked: true),
            onDrag: { [layout] fraction, stacked in layout.setLeadingFraction(fraction, in: arrangement, stacked: stacked) },
            leading: leading, trailing: trailing
        )
        #endif
    }
}
