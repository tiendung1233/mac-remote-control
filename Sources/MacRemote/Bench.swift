import AppKit
import CoreBluetooth
import KVMCore
import LocalAuthentication

/// `MacRemote --bench`: drives the Mac mini with synthetic input (no capture on this Mac) and prints delays.
/// Reads extra commands from stdin, one per line: `raw <base64>`, `key <code> <flags>`, `move <dx> <dy>`, `click`,
/// `edge <1-4> <ratio>`, `hold <code>`, `sleep <ms>`.
enum Bench {
    static func run(_ client: Client, beacon: CBUUID) -> Never {
        let radio = Distance(uuid: beacon, reference: ProximityFilter.defaultReference)
        if CommandLine.arguments.contains("--bt") {
            radio.wantsChannel = true
            radio.onChannel = { client.attach($0) }
            client.onBluetoothClosed = { print("bluetooth closed"); radio.channelClosed() }
            radio.start()
        }
        var samples: [Double] = []
        client.onChange = { if let ms = client.latencyMs { samples.append(ms) } }
        client.onMessage = { // never print clipboard contents
            if case let .lan(d) = $0 { UserDefaults.standard.set(d, forKey: "miniLan") }
            if case let .clipboard(_, last, d) = $0 { print("clipboard from agent:", d.count, "bytes, last:", last) } else { print("from agent:", $0) }
        }
        let only = CommandLine.arguments.contains("--bt-only") // start with the network switched off
        if only { client.setPaths(network: false, bluetooth: true) }
        client.start()
        func spin(_ s: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: s)) }
        let limit = Date(timeIntervalSinceNow: only ? 25 : 8)
        while !(client.connected && client.latencyMs != nil), Date() < limit { spin(0.05) }
        print("connected:", client.connected, "agent can inject:", client.remoteCanInject, client.lastError)
        guard client.connected else { exit(1) }
        if !CommandLine.arguments.contains("--bt") { client.send(.enter(edge: .none, ratio: -1, feel: .normal)) }
        while let line = readLine() {
            let p = line.split(separator: " ").map(String.init)
            switch p.first {
            case "unlock": // unlock <harmless text>: the whole way except Touch ID; use with an agent that only rehearses
                let before = client.onMessage
                var ended = false
                client.onMessage = {
                    if case let .unlockReady(key) = $0, let d = try? UnlockCrypto.seal(Data(p[1].utf8), for: key) {
                        print("ready, sending"); client.sendOverNetwork(.unlock(d)) { print("sent:", $0) }
                    } else if case let .unlockResult(r) = $0 { print("unlock result:", r); ended = true } else { before?($0) }
                }
                client.sendOverNetwork(.unlockRequest) { if !$0 { print("refused: not on the network path"); ended = true } }
                let l = Date(timeIntervalSinceNow: 15)
                while !ended, Date() < l { spin(0.05) }
                client.onMessage = before
            case "vault": // stores a dummy and checks that nothing opens it without a finger
                let v = PasswordVault(service: "macremote.test"), c = LAContext()
                c.interactionNotAllowed = true
                do { try v.save(Data("dummy-7@".utf8)); print("vault: saved", v.exists) } catch { print("vault:", error) }
                do { _ = try v.load(c); print("vault: OPENED WITHOUT TOUCH ID") } catch { print("vault: refused without Touch ID, code", (error as NSError).code) }
                try? v.delete()
                print("vault: deleted", !v.exists)
            case "display": client.send(.display(on: p[1] == "on"))
            case "leave": client.send(.leave)
            case "enter": client.send(.enter(edge: .top, ratio: -1, feel: .normal))
            case "wol":
                let mini = UserDefaults.standard.data(forKey: "miniLan").flatMap(LanPort.decode) ?? []
                for r in WakeOnLan.routes(from: LanPort.local(), to: mini) { print("magic packet:", WakeOnLan.send(mac: r.mac, from: r.from) ?? "sent") }
            case "net": client.simulateNetworkLoss(p[1] == "off"); print(String(format: "network %@ at %.2f", p[1], ProcessInfo.processInfo.systemUptime))
            case "waitbt": let l = Date(timeIntervalSinceNow: 14); while !client.bluetoothReady, Date() < l { spin(0.05) }; print("bluetooth ready:", client.bluetoothReady); if !client.bluetoothReady { exit(1) }
            case "path": print("path now:", client.path.rawValue, "| network link:", client.networkReady, "| bluetooth link:", client.bluetoothReady, "| distance:", radio.state)
            case "paths": // paths <network on|off> <bluetooth on|off>, like the two switches in the menu
                print(String(format: "switches: network %@, bluetooth %@ at %.2f", p[1], p[2], ProcessInfo.processInfo.systemUptime))
                radio.wantsChannel = p[2] == "on"
                client.setPaths(network: p[1] == "on", bluetooth: p[2] == "on")
            case "load": // load <what: idle|move|scroll|both> <hz> <seconds>: delay seen by a ping sent after every event
                var rtt: [Double] = []
                let lock = NSLock()
                client.onPong = { ms in lock.withLock { rtt.append(ms) } }
                let hz = Double(p[2])!, n = Int(hz * Double(p[3])!), t0 = ProcessInfo.processInfo.systemUptime
                for i in 0..<n {
                    if p[1] == "move" || p[1] == "both" { client.send(.mouse(kind: .move, button: 0, dx: i % 2 == 0 ? 1 : -1, dy: 0, clicks: 0, flags: 0)) }
                    if p[1] == "scroll" || p[1] == "both", let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: i % 2 == 0 ? 1 : -1, wheel2: 0, wheel3: 0) {
                        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
                        e.data.map { client.send(.raw($0 as Data)) }
                    }
                    // load swipe <hz> <seconds> <base64 of one middle frame>
                    if p[1] == "swipe", let d = Data(base64Encoded: p[4]), let e = CGEvent(withDataAllocator: nil, data: d as CFData) {
                        HIDEvent.retime(e)
                        e.setDoubleValueField(CGEventField(rawValue: 124)!, value: Double(i % 100) / 100)
                        e.data.map { client.send(.raw($0 as Data)) }
                    }
                    if i % 4 == 0 { client.send(.ping(mach_absolute_time())) }
                    spin(max(0, t0 + Double(i + 1) / hz - ProcessInfo.processInfo.systemUptime))
                }
                spin(1)
                client.onPong = nil
                let s = lock.withLock { rtt.sorted() }
                if !s.isEmpty { print(String(format: "%@ %.0f Hz over %@: n=%d RTT median %.1f p95 %.1f max %.1f ms", p[1], hz, client.path.rawValue, s.count, s[s.count / 2], s[min(s.count - 1, s.count * 95 / 100)], s.last!)) }
            case "fast": // like raw, through the same speed-up the app applies
                if let d = Data(base64Encoded: p[1]), let e = CGEvent(withDataAllocator: nil, data: d as CFData) {
                    HIDEvent.speedUpSpaceSwitch(e)
                    e.data.map { client.send(.raw($0 as Data)) }
                }
            case "raw": Data(base64Encoded: p[1]).map { client.send(.raw($0)) }
            case "move": client.send(.mouse(kind: .move, button: 0, dx: Double(p[1])!, dy: Double(p[2])!, clicks: 0, flags: 0))
            case "click":
                client.send(.mouse(kind: .down, button: 0, dx: 0, dy: 0, clicks: 1, flags: 0))
                client.send(.mouse(kind: .up, button: 0, dx: 0, dy: 0, clicks: 1, flags: 0))
            case "key":
                client.send(.key(kind: .down, code: UInt16(p[1])!, flags: UInt64(p[2])!, isRepeat: false))
                client.send(.key(kind: .up, code: UInt16(p[1])!, flags: UInt64(p[2])!, isRepeat: false))
            case "edge": client.send(.enter(edge: Edge(rawValue: UInt8(p[1])!)!, ratio: Double(p[2])!, feel: .normal))
            case "hold": client.send(.key(kind: .down, code: UInt16(p[1])!, flags: 0, isRepeat: false))
            case "sleep": spin(Double(p[1])! / 1000)
            default: break
            }
        }
        client.send(.leave)
        spin(0.6)
        let s = samples.sorted()
        if let mid = s.dropFirst(s.count / 2).first, let last = s.last {
            print(String(format: "RTT ms: n=%d min=%.2f median=%.2f p95=%.2f max=%.2f", s.count, s[0], mid,
                         s[min(s.count - 1, s.count * 95 / 100)], last))
        }
        exit(0)
    }
}
