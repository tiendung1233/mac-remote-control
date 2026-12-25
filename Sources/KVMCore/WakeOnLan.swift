import Darwin
import Foundation

/// An Ethernet or Wi-Fi port of a Mac on its local network.
public struct LanPort: Equatable, Sendable {
    public var mac: [UInt8], ip: UInt32, mask: UInt32 // addresses in host byte order
    public var index: UInt32 = 0
    public init(mac: [UInt8], ip: UInt32, mask: UInt32, index: UInt32 = 0) { self.mac = mac; self.ip = ip; self.mask = mask; self.index = index }

    public var broadcast: UInt32 { ip | ~mask }
    public func sameNetwork(as o: LanPort) -> Bool { mask != 0 && mask == o.mask && ip & mask == o.ip & mask }

    /// The ports of this Mac that have an address. Only en*: not Tailscale, not virtual machine bridges.
    public static func local() -> [LanPort] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var macs: [String: [UInt8]] = [:], found: [(String, UInt32, UInt32)] = []
        var next = list
        while let i = next?.pointee {
            next = i.ifa_next
            let name = String(cString: i.ifa_name)
            guard name.hasPrefix("en"), let a = i.ifa_addr, i.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            if a.pointee.sa_family == UInt8(AF_LINK) {
                a.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { d in
                    guard d.pointee.sdl_alen == 6 else { return }
                    let start = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)! + Int(d.pointee.sdl_nlen)
                    macs[name] = [UInt8](UnsafeRawBufferPointer(start: UnsafeRawPointer(d) + start, count: 6))
                }
            } else if a.pointee.sa_family == UInt8(AF_INET), let m = i.ifa_netmask {
                func v4(_ p: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                    p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
                }
                found.append((name, v4(a), v4(m)))
            }
        }
        return found.compactMap { n, ip, mask in macs[n].map { LanPort(mac: $0, ip: ip, mask: mask, index: if_nametoindex(n)) } }
    }

    // Stored and sent as 14 bytes per port.
    public static func encode(_ ports: [LanPort]) -> Data {
        var d = Data()
        for p in ports.prefix(8) where p.mac.count == 6 {
            d.append(contentsOf: p.mac)
            for v in [p.ip, p.mask] { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        }
        return d
    }
    public static func decode(_ d: Data) -> [LanPort]? {
        guard d.count % 14 == 0, d.count <= 8 * 14 else { return nil }
        let b = [UInt8](d)
        return stride(from: 0, to: b.count, by: 14).map { i in
            func u32(_ at: Int) -> UInt32 { b[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) } }
            return LanPort(mac: Array(b[i..<i + 6]), ip: u32(i + 6), mask: u32(i + 10))
        }
    }
}

/// Wakes a sleeping Mac on the same local network. The packet carries no secret and can do nothing but wake.
public enum WakeOnLan {
    public static func packet(for mac: [UInt8]) -> Data { Data([UInt8](repeating: 0xff, count: 6) + (0..<16).flatMap { _ in mac }) }

    /// Which of our ports shares a network with which of theirs.
    public static func routes(from mine: [LanPort], to theirs: [LanPort]) -> [(from: LanPort, mac: [UInt8])] {
        mine.flatMap { m in theirs.filter { m.sameNetwork(as: $0) }.map { (m, $0.mac) } }
    }

    /// nil when sent, otherwise what went wrong.
    public static func send(mac: [UInt8], from port: LanPort) -> String? {
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        guard s >= 0 else { return String(cString: strerror(errno)) }
        defer { close(s) }
        var on: Int32 = 1, index = port.index
        setsockopt(s, SOL_SOCKET, SO_BROADCAST, &on, 4)
        setsockopt(s, IPPROTO_IP, IP_BOUND_IF, &index, 4) // the local cable or Wi-Fi, never the Tailscale tunnel
        var to = sockaddr_in()
        to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        to.sin_family = sa_family_t(AF_INET)
        to.sin_port = UInt16(9).bigEndian
        to.sin_addr.s_addr = port.broadcast.bigEndian
        let data = packet(for: mac)
        let n = data.withUnsafeBytes { raw in
            withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(s, raw.baseAddress, raw.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            } }
        }
        return n == data.count ? nil : String(cString: strerror(errno))
    }
}
