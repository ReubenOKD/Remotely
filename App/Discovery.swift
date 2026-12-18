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

/// Only resolve advertised services. Some devices advertise AirPlay in
/// addition to a native remote protocol, so prefer the native service.
@MainActor
final class TVScanner: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    @Published private(set) var found = [TVDevice]()
    @Published private(set) var scanning = false
    @Published private(set) var message: String?
    private var browsers = [NetServiceBrowser]()
    private var services = [NetService]()
    private var generation = UUID()
    static let types = ["_androidtvremote2._tcp.", "_roku-ecp._tcp.", "_samsungmsf._tcp.", "_lgsmarttv._tcp.",
                        "_airplay._tcp.", "_googlecast._tcp.", "_amzn-wplay._tcp.", "_viziocast._tcp.", "_webostv._tcp."]
    func scan() async {
        stop()
        let current = generation
        scanning = true
        found = []
        message = nil
        for type in Self.types {
            let browser = NetServiceBrowser()
            browser.delegate = self
            browsers.append(browser)
            browser.searchForServices(ofType:type,inDomain:"local.")
        }
        do { try await Task.sleep(nanoseconds:8_000_000_000) } catch {}
        guard current == generation else { return }
        if found.isEmpty && message == nil {
            message = "No supported TVs advertised on Wi-Fi. Check Local Network access or enter the TV’s IP address."
        }
        stop()
    }
    func stop() {
        generation = UUID()
        for b in browsers { b.stop(); b.delegate = nil }
        for s in services { s.stop(); s.delegate = nil }
        browsers.removeAll()
        services.removeAll()
        scanning = false
    }
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String:NSNumber]) {
        Task { @MainActor in
            guard browsers.contains(browser), errorDict.values.contains(where:{ $0.intValue == -72008 || $0.intValue == -65570 }) else { return }
            message = "Allow Local Network access in iOS settings, then search again."
        }
    }
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        Task { @MainActor in
            guard browsers.contains(browser), services.count < 100 else { return }
            services.append(service)
            service.delegate = self
            service.resolve(withTimeout:4)
        }
    }
    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        Task { @MainActor in
            guard services.contains(where:{ $0 === sender }) else { return }
            let ips = (sender.addresses ?? []).compactMap(Self.address)
            guard let ip = ips.first(where:LocalAddress.valid) else { return }
            let txt = sender.txtRecordData().map(NetService.dictionary(fromTXTRecord:)) ?? [:]
            let name = txt["fn"].flatMap { String(data:$0,encoding:.utf8) } ?? sender.name
            let info = ([name] + ["md","model","manufacturer","am"].compactMap { k in
                txt[k].flatMap { String(data:$0,encoding:.utf8) }
            }).joined(separator:" ").lowercased()
            guard let brand = Self.brand(sender.type,info:info) else { return }
            let current = generation
            var d = TVDevice(name:name,brand:brand,host:ip)
            if brand == .roku { d = await Self.probeRoku(ip) ?? d }
            if brand == .samsung { d = await Self.probeSamsung(ip) ?? d }
            guard generation == current, !found.contains(where:{ $0.id == d.id }) else { return }
            if brand == .renderer && found.contains(where:{ $0.host == ip }) { return }
            if brand != .renderer { found.removeAll { $0.brand == .renderer && $0.host == ip } }
            found.append(d)
        }
    }
    nonisolated static func address(_ data: Data) -> String? {
        guard data.count >= MemoryLayout<sockaddr_in>.size else { return nil }
        var address = data.withUnsafeBytes { $0.loadUnaligned(as:sockaddr_in.self) }
        guard address.sin_family == AF_INET else { return nil }
        var host = [CChar](repeating:0,count:Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET,&address.sin_addr,&host,socklen_t(host.count)) != nil else { return nil }
        return String(cString:host)
    }
    nonisolated static func brand(_ type: String, info: String) -> TVBrand? {
        switch type.lowercased() {
        case "_androidtvremote2._tcp.": return .androidTV
        case "_roku-ecp._tcp.": return .roku
        case "_samsungmsf._tcp.": return .samsung
        case "_lgsmarttv._tcp.", "_webostv._tcp.": return .lg
        case "_amzn-wplay._tcp.": return .fireTV
        case "_viziocast._tcp.": return .vizio
        default:
            if info.contains("roku") { return .roku }
            if info.contains("samsung") { return .samsung }
            if info.contains("webos") || info.contains("lg tv") || info.contains("lg smart") { return .lg }
            if info.contains("fire tv") { return .fireTV }
            if info.contains("vizio") { return .vizio }
            if info.contains("android tv") || info.contains("google tv") { return .androidTV }
            if info.contains("bravia") { return .sony }
            if info.contains("hisense") || info.contains("vidaa") { return .renderer }
            return nil
        }
    }

    nonisolated static func fetch(_ urlString: String, timeout: TimeInterval = 1.2) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        guard let (data, resp) = try? await TVSessionDelegate.plain.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    nonisolated static func probeRoku(_ ip: String) async -> TVDevice? {
        guard let data = await fetch("http://\(ip):8060/query/device-info") else { return nil }
        guard let rec = MiniXML.parse(data, record: "device-info").first else { return nil }
        let name = rec["user-device-name"].flatMap { $0.isEmpty ? nil : $0 }
            ?? rec["friendly-device-name"] ?? "Roku (\(ip))"
        return TVDevice(name: name, brand: .roku, host: ip, mac: rec["wifi-mac"])
    }

    nonisolated static func probeSamsung(_ ip: String) async -> TVDevice? {
        guard let data = await fetch("http://\(ip):8001/api/v2/"),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let dev = obj["device"] as? [String: Any] else { return nil }
        let name = (dev["name"] as? String)?.replacingOccurrences(of: "[TV] ", with: "") ?? "Samsung TV (\(ip))"
        return TVDevice(name: name, brand: .samsung, host: ip, mac: dev["wifiMac"] as? String)
    }

}
