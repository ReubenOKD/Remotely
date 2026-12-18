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
    @Published private(set) var details = [String]()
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
        details = ["This iPhone: \(LocalNetwork.ipv4() ?? "no Wi-Fi address")"]
        for type in Self.types {
            let browser = NetServiceBrowser()
            browser.delegate = self
            browsers.append(browser)
            browser.searchForServices(ofType:type,inDomain:"local.")
        }
        async let sweep: ([(String, TVBrand)], [String]) = Self.sweepSubnet()
        do { try await Task.sleep(nanoseconds:8_000_000_000) } catch {}
        let (hits, log) = await sweep
        details += log.isEmpty ? ["No device on this /24 answered any TV port."] : log
        guard current == generation else { return }
        for (ip, brand) in hits where !found.contains(where:{ $0.host == ip && $0.brand != .renderer }) {
            found.removeAll { $0.host == ip }
            found.append(TVDevice(name:"\(brand.title) (\(ip))",brand:brand,host:ip))
        }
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
            details.append("Bonjour: \(service.type) \(service.name)")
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
            let field = { (k: String) in txt[k].flatMap { String(data:$0,encoding:.utf8) } }
            var name = field("fn") ?? sender.name
            // Hisense VIDAA advertises only AirPlay, with manufacturer blank and
            // integrator=Hisense (e.g. "networksetting", model 55U6KA).
            let info = ([name] + ["md","model","manufacturer","am","integrator"].compactMap(field))
                .joined(separator:" ").lowercased()
            if name.lowercased() == "networksetting", let model = field("model") {
                name = [field("integrator") ?? "", model].filter { !$0.isEmpty }.joined(separator:" ")
            }
            let type = sender.type.lowercased()
            let current = generation
            var detected = Self.brand(sender.type,info:info)
            if detected == nil || type == "_airplay._tcp." || type == "_googlecast._tcp.",
               await Self.portOpen(ip,36669,timeout:2.5) { detected = .vidaa }
            guard let brand = detected, generation == current else { return }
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
            if info.contains("hisense") || info.contains("vidaa") { return .vidaa }
            return nil
        }
    }

    /// Bonjour misses many TVs (Hisense VIDAA never advertises), so also knock on each
    /// address of the local /24 for the TV control ports.
    nonisolated static func sweepSubnet() async -> ([(String, TVBrand)], [String]) {
        guard let mine = LocalNetwork.ipv4() else { return ([], []) }
        let parts = mine.split(separator:".")
        guard parts.count == 4 else { return ([], []) }
        let prefix = parts[0...2].joined(separator:".")
        let ports: [(UInt16, TVBrand)] = [(36669,.vidaa),(38400,.vidaa),(8060,.roku),(55000,.panasonic),(8001,.samsung),(3001,.lg),(6466,.androidTV)]
        let extra: [UInt16] = [80,7000,8009,8008,5555,9197,6467,8002,3000,1925,8080]
        var result = [(String, TVBrand)]()
        var open = [String: [UInt16]]()
        let hosts = (1...254).map { "\(prefix).\($0)" }.filter { $0 != mine }
        // Pass 1: TV control ports only, 32 hosts at a time (about 220 sockets), so the
        // phone is not flooding ARP and slow-waking TVs still get time to answer.
        for chunk in stride(from:0,to:hosts.count,by:32) {
            let slice = Array(hosts[chunk..<min(chunk+32,hosts.count)])
            let hits = await withTaskGroup(of:(String,UInt16,TVBrand)?.self) { group -> [(String,UInt16,TVBrand)] in
                for ip in slice {
                    for (port,brand) in ports { group.addTask { await portOpen(ip,port) ? (ip,port,brand) : nil } }
                }
                var out = [(String,UInt16,TVBrand)]()
                for await item in group { if let item { out.append(item) } }
                return out
            }
            for (ip, port, brand) in hits {
                open[ip, default: []].append(port)
                result.append((ip, brand))
            }
        }
        // Pass 2: the other ports, only on addresses that answered, for the scan details.
        let live = Array(open.keys)
        let more = await withTaskGroup(of:(String,UInt16)?.self) { group -> [(String,UInt16)] in
            for ip in live { for port in extra { group.addTask { await portOpen(ip,port) ? (ip,port) : nil } } }
            var out = [(String,UInt16)]()
            for await item in group { if let item { out.append(item) } }
            return out
        }
        for (ip, port) in more { open[ip, default: []].append(port) }
        // One entry per address; VIDAA's port is the most specific.
        var best = [String: TVBrand]()
        for (ip, brand) in result where best[ip] == nil || brand == .vidaa { best[ip] = brand }
        // 38400 alone is weak evidence (other DLNA servers use it); keep VIDAA only with 36669 too.
        for (ip, brand) in best where brand == .vidaa && open[ip]?.contains(36669) != true
            && ports.contains(where:{ $0.1 != .vidaa && open[ip]?.contains($0.0) == true }) {
            best[ip] = result.first { $0.0 == ip && $0.1 != .vidaa }?.1
        }
        let log = open.keys.sorted().map { "\($0): ports " + open[$0]!.sorted().map(String.init).joined(separator:", ") }
        return (best.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }, log)
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock(); private var done = false
        func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }
    /// True when a TCP connect to ip:port succeeds within `timeout`. `.waiting` is not final:
    /// NWConnection reports it while ARP/route resolution is still under way, so only a
    /// refused connection ends the probe early. The timer guarantees it never hangs.
    nonisolated static func portOpen(_ ip: String, _ port: UInt16, timeout: TimeInterval = 2.0) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue:port) else { return false }
        return await withCheckedContinuation { cont in
            let tcp = NWProtocolTCP.Options()
            tcp.connectionTimeout = max(1, Int(timeout.rounded(.up)))
            let params = NWParameters(tls:nil,tcp:tcp)
            let conn = NWConnection(host:NWEndpoint.Host(ip),port:nwPort,using:params)
            let once = Once()
            let finish: @Sendable (Bool) -> Void = { ok in
                if once.first() { conn.stateUpdateHandler = nil; conn.cancel(); cont.resume(returning:ok) }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                case .waiting(let error):
                    if case .posix(let code) = error, code == .ECONNREFUSED { finish(false) }
                default: break
                }
            }
            conn.start(queue:.global())
            DispatchQueue.global().asyncAfter(deadline:.now()+timeout) { finish(false) }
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
