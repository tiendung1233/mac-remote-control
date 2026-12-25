import CoreBluetooth
import KVMCore

/// Broadcasts a small Bluetooth signal so the MacBook can tell how close it is, and offers the channel used when the
/// network is down. Anyone in range can open that channel; BluetoothLink then demands the shared key. Main thread only.
final class Advertiser: NSObject, CBPeripheralManagerDelegate {
    var onState: ((RadioState) -> Void)?
    var onChannel: ((CBL2CAPChannel) -> Void)?
    private var published = false
    private let uuid: CBUUID
    private var manager: CBPeripheralManager?

    init(uuid: CBUUID) { self.uuid = uuid }

    /// The first call makes macOS ask for Bluetooth permission.
    func start() { if manager == nil { manager = CBPeripheralManager(delegate: self, queue: .main) } }

    /// Tells the MacBook how Bluetooth is doing here.
    func report() { if let manager { onState?(RadioState(manager.state, CBManager.authorization)) } }

    private func apply() {
        guard let manager else { return }
        if manager.state == .poweredOn {
            if !published { published = true; manager.publishL2CAPChannel(withEncryption: false) }
            if !manager.isAdvertising { manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [uuid]]) }
        } else { published = false }
        report()
    }

    func peripheralManager(_ m: CBPeripheralManager, didPublishL2CAPChannel psm: CBL2CAPPSM, error: Error?) {
        guard error == nil else { log("bluetooth channel: \(error!)"); published = false; return }
        // The number can change, so the MacBook has to be told. macOS answers reads of a value with an error (ATT 242)
        // but does list the characteristic, so its identifier carries the number.
        log("bluetooth channel: number \(psm)")
        let number = CBMutableCharacteristic(type: Beacon.channelUUID(uuid, number: psm), properties: .read, value: nil, permissions: .readable)
        let service = CBMutableService(type: uuid, primary: true)
        service.characteristics = [number]
        m.removeAllServices()
        m.add(service)
    }
    func peripheralManager(_: CBPeripheralManager, didAdd _: CBService, error: Error?) { if let error { log("bluetooth service: \(error)") } }
    func peripheralManager(_ m: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error _: Error?) {
        guard let channel else { return }
        if let c = channel.peer as? CBCentral { m.setDesiredConnectionLatency(.low, for: c) }
        onChannel?(channel)
    }

    func peripheralManagerDidUpdateState(_: CBPeripheralManager) { apply() }
    func peripheralManagerDidStartAdvertising(_: CBPeripheralManager, error: Error?) {
        log("bluetooth beacon: \(error.map { "\($0)" } ?? "on")")
        if error != nil { onState?(.unsupported) }
    }
}
