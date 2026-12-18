import Foundation
import Network

enum LocalNetwork {
    /// The iPhone's Wi-Fi IPv4 address, e.g. "192.168.1.23".
    static func ipv4() -> String? {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return nil }
        defer { freeifaddrs(addrs) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            let ifa = p.pointee
            if let addr = ifa.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET),
               String(cString: ifa.ifa_name) == "en0" {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                return String(cString: host)
            }
            ptr = ifa.ifa_next
        }
        return nil
    }
}

/// Finds TVs by probing every address on the local /24 for each brand's control port.
/// (Multicast discovery needs a special Apple entitlement, plain TCP probing doesn't.)
@MainActor
final class TVScanner: ObservableObject {
    @Published var found: [TVDevice] = []
    @Published var scanning = false
    @Published var progress = 0.0
    @Published var message: String?

    func scan() async {
        guard !scanning else { return }
        guard let me = LocalNetwork.ipv4() else {
            message = "Connect to Wi-Fi first."
            return
        }
        scanning = true
        found = []
        message = nil
        progress = 0
        let prefix = me.split(separator: ".").prefix(3).joined(separator: ".")
        let hosts = (1...254).map { "\(prefix).\($0)" }.filter { $0 != me }

        var done = 0
        await withTaskGroup(of: TVDevice?.self) { group in
            var iterator = hosts.makeIterator()
            func addNext() {
                if let ip = iterator.next() { group.addTask { await Self.probe(ip) } }
            }
            for _ in 0..<40 { addNext() }
            for await result in group {
                done += 1
                progress = Double(done) / Double(hosts.count)
                if let tv = result, !found.contains(where: { $0.id == tv.id }) { found.append(tv) }
                addNext()
            }
        }
        scanning = false
        if found.isEmpty {
            message = "No TVs found. Make sure the TV is on, on the same Wi-Fi, and that Local Network access is allowed for Remotely in Settings. You can also add one by IP address."
        }
    }

    // MARK: Probes

    nonisolated static func probe(_ ip: String) async -> TVDevice? {
        if let d = await probeRoku(ip) { return d }
        if let d = await probeSamsung(ip) { return d }
        async let lg = tcpOpen(ip, 3001, timeout: 1.0)
        async let lg2 = tcpOpen(ip, 3000, timeout: 1.0)
        async let atv = tcpOpen(ip, 6466, timeout: 1.0)
        let (isLG, isLG2, isATV) = await (lg, lg2, atv)
        if isATV { return TVDevice(name: "Android TV (\(ip))", brand: .androidTV, host: ip) }
        if isLG || isLG2 { return TVDevice(name: "LG TV (\(ip))", brand: .lg, host: ip) }
        return nil
    }

    nonisolated static func fetch(_ urlString: String, timeout: TimeInterval = 1.2) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    nonisolated static func probeRoku(_ ip: String) async -> TVDevice? {
        guard let data = await fetch("http://\(ip):8060/query/device-info") else { return nil }
        let rec = MiniXML.parse(data, record: "device-info").first
        let name = rec?["user-device-name"].flatMap { $0.isEmpty ? nil : $0 }
            ?? rec?["friendly-device-name"] ?? "Roku (\(ip))"
        return TVDevice(name: name, brand: .roku, host: ip, mac: rec?["wifi-mac"])
    }

    nonisolated static func probeSamsung(_ ip: String) async -> TVDevice? {
        guard let data = await fetch("http://\(ip):8001/api/v2/"),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let dev = obj["device"] as? [String: Any]
        let name = (dev?["name"] as? String)?.replacingOccurrences(of: "[TV] ", with: "") ?? "Samsung TV (\(ip))"
        return TVDevice(name: name, brand: .samsung, host: ip, mac: dev?["wifiMac"] as? String)
    }

    nonisolated static func tcpOpen(_ host: String, _ port: UInt16, timeout: TimeInterval) async -> Bool {
        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let gate = Gate<Bool>()
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready: gate.succeed(true)
            case .failed, .cancelled: gate.succeed(false)
            default: break
            }
        }
        conn.start(queue: .global())
        let ok = (try? await gate.wait(timeout: timeout)) ?? false
        conn.cancel()
        return ok
    }
}
