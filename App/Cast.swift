import Foundation
import Network
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// MARK: - Local HTTP file server (the TV pulls the file from the phone)

final class MediaServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "media.server")
    private let fileURL: URL
    private let mime: String
    private let host: String
    private var open = [ObjectIdentifier:NWConnection]()
    private var stopped = false
    let path: String
    init(_ file: URL, _ mime: String, _ host: String) {
        self.fileURL = file
        self.mime = mime
        self.host = host
        self.path = "/\(UUID().uuidString)/media.\(file.pathExtension)"
    }
    func serve() async throws -> UInt16 {
        let l = try NWListener(using:.tcp)
        let gate = Gate<UInt16>()
        listener = l
        l.stateUpdateHandler = { [weak l] state in
            switch state {
            case .ready: if let port = l?.port { gate.succeed(port.rawValue) }
            case .failed(let e): gate.fail(e)
            case .cancelled: gate.fail(CancellationError())
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] conn in
            guard let self, !self.stopped, self.open.count < 6, case .hostPort(let remote,_) = conn.endpoint,
                  remote.debugDescription.split(separator:"%").first.map(String.init)?.replacingOccurrences(of:"::ffff:",with:"") == self.host
            else { conn.cancel(); return }
            let id = ObjectIdentifier(conn)
            self.open[id] = conn
            conn.stateUpdateHandler = { [weak self] state in
                switch state { case .cancelled,.failed: self?.open.removeValue(forKey:id); default: break }
            }
            conn.start(queue:self.queue)
            self.handle(conn,buffer:Data())
        }
        l.start(queue:queue)
        return try await gate.wait(timeout:5)
    }
    func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [self] in
            stopped = true
            open.values.forEach { $0.cancel() }
            open.removeAll()
            try? FileManager.default.removeItem(at:fileURL)
        }
    }
    private func handle(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength:1,maximumLength:8192) { [weak self] data,_,final,error in
            guard let self, let data, !data.isEmpty, error == nil else { conn.cancel(); return }
            let bytes = buffer + data
            if bytes.count > 16384 { conn.cancel(); return }
            if let end = bytes.range(of:Data("\r\n\r\n".utf8)) {
                self.respond(to:String(decoding:bytes[..<end.lowerBound],as:UTF8.self),on:conn)
            } else if !final { self.handle(conn,buffer:bytes) }
            else { conn.cancel() }
        }
    }
    private func respond(to request: String, on conn: NWConnection) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath:fileURL.path)[.size] as? NSNumber)?.int64Value else {
            conn.cancel(); return
        }
        let spec: CastRequest
        do { spec = try CastRequest.parse(request,path:path,size:size) }
        catch {
            let status = (error as? CastRequest.Rejection) == .range ? "416 Range Not Satisfiable\r\nContent-Range: bytes */\(size)" : "404 Not Found"
            let reply = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            conn.send(content:Data(reply.utf8),completion:.contentProcessed { _ in conn.cancel() })
            return
        }
        let start = spec.offset, length = spec.length, end = start + length - 1
        let partial = spec.partial, isHead = spec.head
        let fileURL = self.fileURL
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
        do { try handle.seek(toOffset:UInt64(offset)) } catch { try? handle.close(); conn.cancel(); return }
        var remaining = count
        func next() {
            if remaining <= 0 { try? handle.close(); conn.cancel(); return }
            let chunk = (try? handle.read(upToCount: Int(min(262_144,remaining)))) ?? Data()
            if chunk.isEmpty { try? handle.close(); conn.cancel(); return }
            remaining -= Int64(chunk.count)
            conn.send(content: chunk, completion: .contentProcessed { error in
                if error != nil { try? handle.close(); conn.cancel() } else { next() }
            })
        }
        next()
    }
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
    private var server: MediaServer?
    private var generation = UUID()
    func reset() {
        generation = UUID()
        server?.stop()
        server = nil
        caster?.close()
        caster = nil
        busy = false
        status = "Pick a photo or video to show on your TV."
    }
    private var caster: DLNACaster?

    func cast(_ item: PhotosPickerItem, to device: TVDevice) async {
        guard device.brand != .assistant else { status = "Select a TV directly for DLNA casting."; return }
        guard device.brand != .roku else {
            status = "Roku doesn't accept casts from here. Use the Roku Media Player channel or AirPlay instead."
            return
        }
        guard let ip = LocalNetwork.ipv4() else { status = "Connect to Wi-Fi first."; return }
        reset()
        let id = generation
        busy = true
        defer { if id == generation { busy = false } }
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
            guard id == generation else { try? FileManager.default.removeItem(at:file); return }
            let source = MediaServer(file,mime,device.host)
            server = source
            let port = try await source.serve()
            guard id == generation else { source.stop(); return }
            let c = DLNACaster(host:device.host)
            caster = c
            status = "Sending to \(device.name)…"
            try await c.play(url: "http://\(ip):\(port)\(source.path)", mime: mime, title: "Remotely", isVideo: isVideo)
            guard id == generation else { return }
            status = "Playing on \(device.name). Keep this app open while it plays."
        } catch {
            guard id == generation else { return }
            reset()
            status = error.localizedDescription
        }
    }

    func stop() async {
        let old = caster
        caster = nil
        reset()
        status = "Stopped."
        await old?.stop()
        old?.close()
    }
}

struct CastView: View {
    @EnvironmentObject var store: DeviceStore
    @EnvironmentObject var model: CastModel
    @ViewState private var picked: PhotosPickerItem?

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

            Spacer()
            Text("Casting uses DLNA, so it works on most Samsung and LG TVs and some Android TVs. Your phone must stay on the same Wi-Fi.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .onChange(of: picked) { _, item in
            guard let item, let tv = store.selected else { return }
            picked = nil
            Task { await model.cast(item, to: tv) }
        }
    }
}
