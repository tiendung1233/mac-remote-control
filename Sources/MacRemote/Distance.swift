import CoreBluetooth
import KVMCore

/// Listens for the Mac mini's Bluetooth beacon and decides near/far. Main thread only.
/// It keeps a Bluetooth connection open just to read its strength: passive scanning on macOS delivers a reading
/// only every few seconds and jumps by 10 dB, a connection gives steady ones twice a second.
final class Distance: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onChange: (() -> Void)?
    /// Set to also open the channel that carries input when the network is down.
    var onChannel: ((CBL2CAPChannel) -> Void)?
    var wantsChannel = false { didSet { if wantsChannel != oldValue { nextOpen = 0 } } }
    private var channel: CBL2CAPChannel?, nextOpen = 0.0
    private(set) var radio = RadioState.starting
    private(set) var filter: ProximityFilter
    private(set) var calibrating = false
    var state: ProximityFilter.State { radio == .ready ? filter.state : .unknown }

    private let uuid: CBUUID
    private let verbose = CommandLine.arguments.contains { $0 == "--log-distance" || $0 == "--bt" }
    private var manager: CBCentralManager?
    private var timer: Timer?
    private var peer: CBPeripheral?
    private var connectingSince = 0.0
    private var calibration: [Double] = []
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(uuid: CBUUID, reference: Double) {
        self.uuid = uuid
        filter = ProximityFilter(reference: reference, now: ProcessInfo.processInfo.systemUptime)
    }

    /// The first call makes macOS ask for Bluetooth permission.
    func start() {
        guard timer == nil else { return }
        filter = ProximityFilter(reference: filter.reference, now: now)
        if manager == nil { manager = CBCentralManager(delegate: self, queue: .main) } else { centralManagerDidUpdateState(manager!) }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if manager?.state == .poweredOn { manager?.stopScan(); peer.map { manager?.cancelPeripheralConnection($0) } }
        peer = nil
        filter = ProximityFilter(reference: filter.reference, now: now)
    }

    /// Restart the clock, e.g. after waking up or when the beacon was only just switched on.
    func restart() { filter = ProximityFilter(reference: filter.reference, now: now) }

    private func scan() {
        guard let manager, manager.state == .poweredOn, timer != nil, peer == nil, !manager.isScanning else { return }
        manager.scanForPeripherals(withServices: [uuid])
    }

    private func tick() {
        let before = state
        _ = filter.update(now: now)
        if let peer {
            if peer.state == .connected { peer.readRSSI(); openChannel(peer) } else if now - connectingSince > 8 { lost(peer) }
        } else { scan() }
        if verbose { print(String(format: "distance: %@ level %.1f metres %.1f radio %d", "\(state)", filter.level ?? 0, filter.metres ?? 0, radio.rawValue)) }
        if before != state || verbose { onChange?() }
    }

    func centralManagerDidUpdateState(_ m: CBCentralManager) {
        radio = RadioState(m.state, CBManager.authorization)
        if m.state != .poweredOn { peer = nil }
        restart()
        scan()
        onChange?()
    }

    func centralManager(_ m: CBCentralManager, didDiscover p: CBPeripheral, advertisementData _: [String: Any], rssi _: NSNumber) {
        guard peer == nil else { return }
        m.stopScan()
        peer = p
        p.delegate = self
        connectingSince = now
        m.connect(p)
    }
    func centralManager(_: CBCentralManager, didFailToConnect p: CBPeripheral, error _: Error?) { lost(p) }
    func centralManager(_: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error _: Error?) { lost(p) }

    /// Call when the channel broke down; a new one is opened shortly.
    func channelClosed() { channel = nil; nextOpen = now + 2 }

    private func trace(_ s: @autoclosure () -> String) { if verbose { print("bt:", s()) } }
    private func openChannel(_ p: CBPeripheral) {
        guard wantsChannel, channel == nil, now >= nextOpen else { return }
        nextOpen = now + 6 // try again if this attempt leads nowhere
        p.discoverServices([uuid])
    }
    func peripheral(_ p: CBPeripheral, didDiscoverServices e: Error?) {
        trace("services \(p.services?.count ?? 0) \(e.map { "\($0)" } ?? "")")
        p.services?.first { $0.uuid == uuid }.map { p.discoverCharacteristics(nil, for: $0) }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error e: Error?) {
        let number = s.characteristics?.lazy.compactMap { Beacon.channelNumber($0.uuid, of: self.uuid) }.first
        trace("channel number \(number ?? 0) \(e.map { "\($0)" } ?? "")")
        if let number, wantsChannel, channel == nil { p.openL2CAPChannel(number) }
    }
    func peripheral(_: CBPeripheral, didModifyServices _: [CBService]) { nextOpen = 0 }
    func peripheral(_ p: CBPeripheral, didOpen c: CBL2CAPChannel?, error e: Error?) {
        trace("channel \(c != nil) \(e.map { "\($0)" } ?? "")")
        guard let c else { return lost(p) } // maybe an outdated number: look again from the start
        guard wantsChannel, channel == nil else { return }
        channel = c
        onChannel?(c)
    }

    private func lost(_ p: CBPeripheral) {
        guard p === peer else { return }
        channel = nil
        nextOpen = 0
        if manager?.state == .poweredOn { manager?.cancelPeripheralConnection(p) }
        peer = nil // the next tick looks for it again
    }

    func peripheral(_ p: CBPeripheral, didReadRSSI rssi: NSNumber, error: Error?) {
        guard error == nil, p === peer else { return }
        if verbose { print("rssi", rssi) }
        filter.add(rssi: rssi.intValue, now: now)
        if calibrating, rssi.intValue < 0 { calibration.append(rssi.doubleValue) }
    }

    /// Measures for 8 s where the MacBook is now; that strength then counts as "2 m". Gives (dBm, spread) or nil.
    func calibrate(_ done: @escaping ((level: Double, spread: Double)?) -> Void) {
        guard !calibrating, radio == .ready else { return done(nil) }
        calibrating = true
        calibration = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [self] in
            calibrating = false
            guard calibration.count >= 8 else { return done(nil) }
            let mid = ProximityFilter.median(calibration)
            let spread = ProximityFilter.median(calibration.map { abs($0 - mid) })
            filter.reference = mid
            done((mid, spread))
        }
    }

    func setReference(_ r: Double) { filter.reference = r }
}
