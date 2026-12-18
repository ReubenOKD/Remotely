import Foundation
import Network

// MARK: - DLNA / UPnP control

/// Sends a URL to the TV's UPnP MediaRenderer (works on most Samsung, LG and some Android TVs; not Roku).
final class DLNACaster {
    private var controlURL: URL?
    private(set) var audioURL: URL?
    let host: String
    private let session = TVSessionDelegate.session()
    deinit { session.invalidateAndCancel() }
    func close() { session.invalidateAndCancel() }

    init(host: String) { self.host = host }

    func prepare() async throws {
        guard LocalAddress.valid(host) else { throw TVError.badResponse("invalid address") }
        if controlURL != nil { return }
        var locations: [String] = []
        if let loc = await ssdpLocation() { locations.append(loc) }
        locations.append("http://\(host):9197/dmr")   // Samsung's usual description URL
        locations += ["http://\(host):1400/xml/device_description.xml","http://\(host):7676/smp_7_"]
        for loc in locations {
            try Task.checkCancellation()
            if let url = await findControlURL(location: loc) {
                controlURL = url
                return
            }
        }
        throw TVError.unsupported("Casting (this TV doesn't expose a DLNA player)")
    }

    /// Unicast SSDP (no multicast entitlement needed).
    private func ssdpLocation() async -> String? {
        let search = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
        let conn = NWConnection(host: NWEndpoint.Host(host), port: 1900, using: .udp)
        let gate = Gate<String?>()
        conn.stateUpdateHandler = { state in
            if case .ready = state {
                conn.send(content: Data(search.utf8), completion: .contentProcessed { _ in })
                conn.receiveMessage { data, _, _, _ in
                    let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    let loc = text.components(separatedBy: "\r\n")
                        .first { $0.lowercased().hasPrefix("location:") }
                        .map { String($0.dropFirst("location:".count)).trimmingCharacters(in: .whitespaces) }
                    gate.succeed(loc)
                }
            }
        }
        conn.start(queue: .global())
        let result = (try? await gate.wait(timeout: 3)) ?? nil
        conn.cancel()
        return result
    }

    private func findControlURL(location: String) async -> URL? {
        guard let url = URL(string:location), url.host == host, ["http","https"].contains(url.scheme),
              let (data, response) = try? await session.data(for:URLRequest(url:url,timeoutInterval:2)),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let services = MiniXML.parse(data, record: "service")
        func service(_ name: String) -> URL? {
            guard let entry = services.first(where: { ($0["serviceType"] ?? "").contains(":\(name):") }),
                  let path = entry["controlURL"], let endpoint = URL(string:path,relativeTo:url)?.absoluteURL,
                  endpoint.host == host, ["http","https"].contains(endpoint.scheme), endpoint.user == nil else { return nil }
            return endpoint
        }
        audioURL = service("RenderingControl")
        return service("AVTransport")
    }

    @discardableResult func soap(_ action: String, body: String, audio: Bool = false) async throws -> Data {
        guard let controlURL = audio ? audioURL : controlURL else { throw TVError.unsupported(audio ? "DLNA audio" : "Casting") }
        let service = audio ? "RenderingControl" : "AVTransport"
        let envelope = """
        <?xml version="1.0" encoding="utf-8"?>\
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">\
        <s:Body><u:\(action) xmlns:u="urn:schemas-upnp-org:service:\(service):1"><InstanceID>0</InstanceID>\(body)</u:\(action)></s:Body></s:Envelope>
        """
        var req = URLRequest(url: controlURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"urn:schemas-upnp-org:service:\(service):1#\(action)\"", forHTTPHeaderField: "SOAPAction")
        req.httpBody = Data(envelope.utf8)
        let (data, resp) = try await session.data(for: req)
        if let code = (resp as? HTTPURLResponse)?.statusCode, code >= 300 {
            throw TVError.badResponse("TV refused \(action) (HTTP \(code))")
        }
        return data
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    func play(url: String, mime: String, title: String, isVideo: Bool) async throws {
        try await prepare()
        let cls = isVideo ? "object.item.videoItem" : "object.item.imageItem.photo"
        let didl = "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\"><item id=\"0\" parentID=\"-1\" restricted=\"1\"><dc:title>\(Self.xmlEscape(title))</dc:title><upnp:class>\(cls)</upnp:class><res protocolInfo=\"http-get:*:\(mime):*\">\(Self.xmlEscape(url))</res></item></DIDL-Lite>"
        _ = try? await soap("Stop", body: "")
        try await soap("SetAVTransportURI", body: "<CurrentURI>\(Self.xmlEscape(url))</CurrentURI><CurrentURIMetaData>\(Self.xmlEscape(didl))</CurrentURIMetaData>")
        try await soap("Play", body: "<Speed>1</Speed>")
    }

    func stop() async { _ = try? await soap("Stop", body: "") }
}

final class RendererClient: TVClient {
    let device: TVDevice
    private let renderer: DLNACaster
    init(device: TVDevice) { self.device = device; renderer = DLNACaster(host:device.host) }
    func connect() async throws { try await renderer.prepare() }
    func disconnect() { renderer.close() }
    func send(_ key: RemoteKey) async throws {
        switch key {
        case .play: try await renderer.soap("Play",body:"<Speed>1</Speed>")
        case .pause: try await renderer.soap("Pause",body:"")
        case .volumeUp,.volumeDown,.mute:
            let name = key == .mute ? "Mute" : "Volume"
            let channel = "<Channel>Master</Channel>"
            let data = try await renderer.soap("Get" + name,body:channel,audio:true)
            guard let value = MiniXML.parse(data, record:"Current" + name).first?["_text"] else {
                throw TVError.badResponse("no current \(name)")
            }
            let next: Int
            if key == .mute { next = ["true","1"].contains(value.lowercased()) ? 0 : 1 }
            else if let level = Int(value), (0...100).contains(level) {
                next = min(100,max(0,level + (key == .volumeUp ? 1 : -1)))
            } else { throw TVError.badResponse("volume range") }
            try await renderer.soap("Set" + name,body:channel + "<Desired\(name)>\(next)</Desired\(name)>",audio:true)
        default: throw TVError.unsupported(key.title)
        }
    }
}
