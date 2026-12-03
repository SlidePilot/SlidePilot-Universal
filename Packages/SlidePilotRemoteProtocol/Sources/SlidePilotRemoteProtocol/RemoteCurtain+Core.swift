import SlidePilotCore

extension RemoteCurtain {
    /// The curtain the presentation shows (CUR-01), for the controller (REM-04).
    public init(_ curtain: Curtain) {
        self = switch curtain {
        case .none: .none
        case .black: .black
        case .white: .white
        }
    }

    /// What the audience sees instead of the slide: a curtain or the frozen slide (CUR-01,
    /// CUR-05). A break is not sent; the controller shows the slide behind it.
    public init(_ state: CurtainState) {
        self = state.isFrozen ? .frozen : RemoteCurtain(state.shown)
    }
}

extension Curtain {
    /// The curtain a controller asks for (REM-05). A freeze is no curtain.
    public init(_ curtain: RemoteCurtain) {
        self = switch curtain {
        case .none, .frozen: .none
        case .black: .black
        case .white: .white
        }
    }
}

extension CurtainState {
    /// Shows what a controller asks for, or what the host reports to the controller (REM-05,
    /// REM-07): a curtain, the freeze or neither. `.none` also ends a freeze; a break is left
    /// alone, since the remote does not show it.
    public mutating func apply(_ remote: RemoteCurtain) {
        switch remote {
        case .frozen:
            isFrozen = true
        case .none:
            isFrozen = false
            shown = .none
        case .black, .white:
            shown = Curtain(remote)
        }
    }
}
