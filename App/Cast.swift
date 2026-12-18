import Foundation
import Network
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// MARK: - Local HTTP file server (the TV pulls the file from the phone)

final class MediaServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "media.server")
    private var fileURL: URL?
    private var mime = "application/octet-stream"
    private(set) var port: UInt16 = 0

    func serve(file: URL, mime: String) async throws -> UInt16 {
        stop()
        fileURL = file
        self.mime = mime
        let l = try NWListener(using: .tcp)
        let gate = Gate<UInt16>()
        l.stateUpdateHandler = { state in
            switch state {
            case .ready: gate.succeed(l.port?.rawValue ?? 0)
            case .failed(let e): gate.fail(e)
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        l.start(queue: queue)
        listener = l
        port = try await gate.wait(timeout: 5)
        return port
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8) else { conn.cancel(); return }
            self.respond(to: request, on: conn)
        }
    }

    private func respond(to request: String, on conn: NWConnection) {
        guard let fileURL,
              let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value
        else { conn.cancel(); return }

        let lines = request.components(separatedBy: "\r\n")
        let isHead = lines.first?.hasPrefix("HEAD") == true
        var start: Int64 = 0
        var end: Int64 = size - 1
        var partial = false
        if let range = lines.first(where: { $0.lowercased().hasPrefix("range:") }),
           let eq = range.firstIndex(of: "=") {
            let spec = range[range.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
            if let s = parts.first.flatMap({ Int64($0) }) {
                start = s
                if parts.count > 1, let e = Int64(parts[1]) { end = min(e, size - 1) }
                partial = true
            }
        }
        if start >= size { start = 0; end = size - 1; partial = false }
        let length = end - start + 1

        var head = partial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        head += "Content-Type: \(mime)\r\n"
        head += "Content-Length: \(length)\r\n"
        head += "Accept-Ranges: bytes\r\n"
        if partial { head += "Content-Range: bytes \(start)-\(end)/\(size)\r\n" }
        head += "transferMode.dlna.org: Streaming\r\n"
        head += "contentFeatures.dlna.org: DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000\r\n"
        head += "Connection: close\r\n\r\n"

        conn.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] _ in
            if isHead { conn.cancel(); return }
            self?.stream(fileURL, from: start, count: length, on: conn)
        })
    }

    private func stream(_ url: URL, from offset: Int64, count: Int64, on conn: NWConnection) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { conn.cancel(); return }
        try? handle.seek(toOffset: UInt64(offset))
        var remaining = count
        func next() {
            if remaining <= 0 { try? handle.close(); conn.cancel(); return }
            let chunk = handle.readData(ofLength: Int(min(262_144, remaining)))
            if chunk.isEmpty { try? handle.close(); conn.cancel(); return }
            remaining -= Int64(chunk.count)
            conn.send(content: chunk, completion: .contentProcessed { error in
                if error != nil { try? handle.close(); conn.cancel() } else { next() }
            })
        }
        next()
    }
}

// MARK: - DLNA / UPnP control

/// Sends a URL to the TV's UPnP MediaRenderer (works on most Samsung, LG and some Android TVs; not Roku).
final class DLNACaster {
    private var controlURL: URL?
    private let host: String

    init(host: String) { self.host = host }

    func prepare() async throws {
        if controlURL != nil { return }
        var locations: [String] = []
        if let loc = await ssdpLocation() { locations.append(loc) }
        locations.append("http://\(host):9197/dmr")   // Samsung's usual description URL
        for loc in locations {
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
        guard let url = URL(string: location),
              let data = await TVScanner.fetch(location, timeout: 3) else { return nil }
        let services = MiniXML.parse(data, record: "service")
        guard let av = services.first(where: { ($0["serviceType"] ?? "").contains("AVTransport") }),
              let path = av["controlURL"] else { return nil }
        return URL(string: path, relativeTo: url)?.absoluteURL
    }

    private func soap(_ action: String, body: String) async throws {
        guard let controlURL else { throw TVError.unsupported("Casting") }
        let envelope = """
        <?xml version="1.0" encoding="utf-8"?>\
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">\
        <s:Body><u:\(action) xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><InstanceID>0</InstanceID>\(body)</u:\(action)></s:Body></s:Envelope>
        """
        var req = URLRequest(url: controlURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"urn:schemas-upnp-org:service:AVTransport:1#\(action)\"", forHTTPHeaderField: "SOAPAction")
        req.httpBody = Data(envelope.utf8)
        let (_, resp) = try await URLSession.shared.data(for: req)
        if let code = (resp as? HTTPURLResponse)?.statusCode, code >= 300 {
            throw TVError.badResponse("TV refused \(action) (HTTP \(code))")
        }
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    func play(url: String, mime: String, title: String, isVideo: Bool) async throws {
        try await prepare()
        let cls = isVideo ? "object.item.videoItem" : "object.item.imageItem.photo"
        let didl = "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\"><item id=\"0\" parentID=\"-1\" restricted=\"1\"><dc:title>\(Self.xmlEscape(title))</dc:title><upnp:class>\(cls)</upnp:class><res protocolInfo=\"http-get:*:\(mime):*\">\(Self.xmlEscape(url))</res></item></DIDL-Lite>"
        try? await soap("Stop", body: "")
        try await soap("SetAVTransportURI", body: "<CurrentURI>\(Self.xmlEscape(url))</CurrentURI><CurrentURIMetaData>\(Self.xmlEscape(didl))</CurrentURIMetaData>")
        try await soap("Play", body: "<Speed>1</Speed>")
    }

    func stop() async { try? await soap("Stop", body: "") }
}

// MARK: - Picked media

struct MovieFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return MovieFile(url: dest)
        }
    }
}

@MainActor
final class CastModel: ObservableObject {
    @Published var status = "Pick a photo or video to show on your TV."
    @Published var busy = false
    private let server = MediaServer()
    private var caster: DLNACaster?

    func cast(_ item: PhotosPickerItem, to device: TVDevice) async {
        guard device.brand != .roku else {
            status = "Roku doesn't accept casts from here. Use the Roku Media Player channel or AirPlay instead."
            return
        }
        guard let ip = LocalNetwork.ipv4() else { status = "Connect to Wi-Fi first."; return }
        busy = true
        defer { busy = false }
        do {
            status = "Preparing…"
            let file: URL
            let mime: String
            let isVideo: Bool
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let movie = try await item.loadTransferable(type: MovieFile.self) else { throw TVError.badResponse("couldn't read the video") }
                file = movie.url
                mime = movie.url.pathExtension.lowercased() == "mp4" ? "video/mp4" : "video/quicktime"
                isVideo = true
            } else {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data),
                      let jpeg = image.jpegData(compressionQuality: 0.92) else { throw TVError.badResponse("couldn't read the photo") }
                file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
                try jpeg.write(to: file)
                mime = "image/jpeg"
                isVideo = false
            }
            let port = try await server.serve(file: file, mime: mime)
            let c = caster ?? DLNACaster(host: device.host)
            caster = c
            status = "Sending to \(device.name)…"
            try await c.play(url: "http://\(ip):\(port)/media.\(file.pathExtension)", mime: mime, title: "Remotely", isVideo: isVideo)
            status = "Playing on \(device.name). Keep this app open while it plays."
        } catch {
            status = error.localizedDescription
        }
    }

    func stop() async {
        await caster?.stop()
        server.stop()
        status = "Stopped."
    }
}

struct CastView: View {
    @EnvironmentObject var store: DeviceStore
    @StateObject private var model = CastModel()
    @State private var picked: PhotosPickerItem?

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "tv.and.mediabox")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
            Text(model.status)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            PhotosPicker(selection: $picked, matching: .any(of: [.images, .videos])) {
                Label("Choose photo or video", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.busy || store.selected == nil)
            Button("Stop casting", role: .destructive) { Task { await model.stop() } }
                .disabled(model.busy)
            Spacer()
            Text("Casting uses DLNA, so it works on most Samsung and LG TVs and some Android TVs. Your phone must stay on the same Wi-Fi.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .onChange(of: picked) { _, item in
            guard let item, let tv = store.selected else { return }
            Task { await model.cast(item, to: tv) }
        }
    }
}
