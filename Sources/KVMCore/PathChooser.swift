/// Which connection carries mouse and keyboard.
public enum LinkPath: String, Sendable { case none, network, bluetooth }

/// Picks the path from what the user switched on and what works right now. The network wins when both do.
public struct PathChooser {
    public var useNetwork = true, useBluetooth = true
    public init() {}

    /// `networkFresh`: it answered just now. `networkSteady`: it has been doing so for a while.
    /// `waited`: nothing worked long enough that the network should not be waited for any more.
    public func choose(now current: LinkPath, networkReady: Bool, networkFresh: Bool, networkSteady: Bool,
                       bluetoothReady: Bool, waited: Bool, held: Bool) -> LinkPath {
        let net = useNetwork && networkReady, bt = useBluetooth && bluetoothReady
        switch current {
        case .network where net: return !networkFresh && bt ? .bluetooth : .network
        // Back to the network never happens in the middle of a drag or key press.
        case .bluetooth where bt: return net && networkFresh && networkSteady && !held ? .network : .bluetooth
        case .none: return net ? .network : bt && (waited || !useNetwork) ? .bluetooth : .none
        case .network, .bluetooth: return net ? .network : bt ? .bluetooth : .none // the one in use is gone
        }
    }
}
