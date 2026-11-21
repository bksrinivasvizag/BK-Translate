import Foundation
import Darwin
import SystemConfiguration

struct NetError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

/// Lets several threads wait for "stop" with a timeout.
final class StopSignal {
    private let cond = NSCondition()
    private var stopped = false

    func stop() {
        cond.lock(); stopped = true; cond.broadcast(); cond.unlock()
    }

    var isStopped: Bool {
        cond.lock(); defer { cond.unlock() }
        return stopped
    }

    /// Waits up to `seconds`; returns true if stop was requested.
    func wait(_ seconds: Double) -> Bool {
        cond.lock(); defer { cond.unlock() }
        if stopped { return true }
        _ = cond.wait(until: Date().addingTimeInterval(seconds))
        return stopped
    }
}

enum Net {
    static func ipv4(_ s: String) -> in_addr? {
        var a = in_addr()
        return inet_pton(AF_INET, s, &a) == 1 ? a : nil
    }

    static func text(_ a: in_addr) -> String {
        var a = a
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &a, &buf, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buf)
    }

    static func isMulticast(_ a: in_addr) -> Bool {
        return (UInt32(bigEndian: a.s_addr) >> 28) == 14
    }

    static func resolve(_ host: String) throws -> in_addr {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var res: UnsafeMutablePointer<addrinfo>?
        let r = getaddrinfo(host, nil, &hints, &res)
        if r != 0 { throw NetError(String(cString: gai_strerror(r))) }
        defer { freeaddrinfo(res) }
        guard let ai = res, let sa = ai.pointee.ai_addr else { throw NetError("it has no IPv4 address") }
        return sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
    }

    static func errText(_ e: Int32) -> String {
        let base = String(cString: strerror(e))
        if e == EHOSTUNREACH || e == ENETUNREACH {
            return base + " (for local addresses: allow Local Network for bktranslation in System Settings > Privacy & Security > Local Network)"
        }
        return base
    }

    /// Up IPv4 adapters (not loopback): address plus a readable label, e.g. "192.168.20.38   en0 (Ethernet)".
    static func interfaces() -> [(ip: String, label: String)] {
        var names: [String: String] = [:]
        if let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for i in all {
                if let bsd = SCNetworkInterfaceGetBSDName(i) as String?,
                   let disp = SCNetworkInterfaceGetLocalizedDisplayName(i) as String? {
                    names[bsd] = disp
                }
            }
        }
        var result: [(ip: String, label: String)] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0 else { return [] }
        defer { freeifaddrs(ifap) }
        var p = ifap
        while let ifa = p {
            let flags = Int32(ifa.pointee.ifa_flags)
            if let sa = ifa.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET),
               (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 {
                let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                let ip = text(addr)
                if !ip.hasPrefix("169.254.") {
                    let bsd = String(cString: ifa.pointee.ifa_name)
                    let label = "\(ip)   \(bsd)" + (names[bsd].map { " (\($0))" } ?? "")
                    result.append((ip: ip, label: label))
                }
            }
            p = ifa.pointee.ifa_next
        }
        return result
    }
}

func formatCount(_ n: Int) -> String {
    return NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal)
}

func dbText(_ x: Float) -> String {
    return x > 0 ? String(format: "%.1f", 20 * log10(x)) : "-120"
}
