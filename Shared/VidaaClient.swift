import Foundation
import Network

// Older, non-PIN VIDAA firmware speaks MQTT 3.1.1 over plain TCP. This
// implementation is selected explicitly and is never tried on a TLS failure.
enum MQTT {
    static func string(_ text: String) throws -> [UInt8] {
        let bytes = Array(text.utf8)
        guard bytes.count <= 65_535 else { throw TVError.badResponse("MQTT field too long") }
        return [UInt8(bytes.count >> 8),UInt8(bytes.count & 255)] + bytes
    }
    static func packet(_ type: UInt8, _ payload: [UInt8]) -> Data {
        Data([type] + PB.varint(UInt64(payload.count)) + payload)
    }
    static func connect(_ id: String) throws -> Data {
        var b = try string("MQTT") + [4,0xc2,0,45]
        b += try string(id)
        b += try string("hisenseservice")
        b += try string("multimqttservice")
        return packet(0x10,b)
    }
    static func publish(_ id: String, action: String, body: String) throws -> Data {
        let service = action == "sendkey" ? "remote_service" : "ui_service"
        return packet(0x30,try string("/remoteapp/tv/\(service)/\(id)/actions/\(action)") + body.utf8)
    }
    static func unpack(_ bytes: inout [UInt8]) throws -> (UInt8,[UInt8])? {
        guard let type = bytes.first else { return nil }
        var i = 1
        guard let len = PB.readVarint(bytes,&i) else {
            if i > 4 { throw TVError.badResponse("invalid MQTT header") }
            return nil
        }
        guard len <= 1_048_576, i <= 5 else { throw TVError.badResponse("MQTT packet too large") }
        let end = i + Int(len)
        guard bytes.count >= end else { return nil }
        let body = Array(bytes[i..<end])
        bytes.removeFirst(end)
        return (type,body)
    }
}

final class VidaaClient: TVClient {
    let device: TVDevice
    private let id: String
    private let connection: NWConnection
    private var keepAlive: Task<Void,Never>?
    private var buffer = [UInt8]()
    init(device: TVDevice) {
        self.device = device
        let bytes = (0..<5).map { _ in String(format:"%02X",UInt8.random(in:0...255)) }
        id = "02:" + bytes.joined(separator:":") + "$normal"
        connection = NWConnection(host:.init(device.host),port:36669,using:.tcp)
    }
    private func write(_ data: Data) async throws {
        let gate = Gate<Void>()
        connection.send(content:data,completion:.contentProcessed { e in
            if let e { gate.fail(e) } else { gate.succeed(()) }
        })
        try await gate.wait(timeout:4)
    }
    private func read() async throws -> (UInt8,[UInt8]) {
        while true {
            if let packet = try MQTT.unpack(&buffer) { return packet }
            let gate = Gate<Data>()
            connection.receive(minimumIncompleteLength:1,maximumLength:65536) { data,_,_,_ in
                if let data, !data.isEmpty { gate.succeed(data) }
                else { gate.fail(TVError.unreachable("VIDAA may require PIN pairing or TLS")) }
            }
            buffer += try await gate.wait(timeout:4)
        }
    }
    func connect() async throws {
        let gate = Gate<Void>()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: gate.succeed(())
            case .failed(let e): gate.fail(e)
            case .cancelled: gate.fail(CancellationError())
            default: break
            }
        }
        connection.start(queue:.global())
        try await gate.wait(timeout:5)
        try await write(MQTT.connect(id))
        let response = try await read()
        guard response.0 == 0x20, response.1.count == 2, response.1[1] == 0 else { throw TVError.pairingDenied }
        keepAlive = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds:25_000_000_000)
                    try await self?.write(Data([0xc0,0]))
                    guard let self else { return }
                    for _ in 0..<12 { if try await self.read().0 == 0xd0 { break } }
                }
            } catch { self?.connection.cancel() }
        }
    }
    func disconnect() { keepAlive?.cancel(); connection.cancel() }
    func send(_ key: RemoteKey) async throws { try await write(MQTT.publish(id,action:"sendkey",body:key.vidaa)) }
    func apps() async throws -> [TVApp] {
        let topic = "/remoteapp/mobile/\(id)/ui_service/data/applist"
        try await write(MQTT.packet(0x82, [0,1] + (try MQTT.string(topic)) + [0]))
        let ack = try await read()
        guard ack.0 == 0x90, ack.1.last != 0x80 else { return [] }
        try await write(MQTT.publish(id,action:"applist",body:""))
        let message = try await read()
        let prefix = try MQTT.string(topic)
        guard message.0 == 0x30, message.1.starts(with:prefix) else { return [] }
        let response = try JSONSerialization.jsonObject(with: Data(message.1.dropFirst(prefix.count)))
        let list = (response as? [JSON]) ?? ((response as? JSON)?["applist"] as? [JSON]) ?? []
        return list.compactMap { row in
            guard let title = row["name"] as? String, let data = try? JSONSerialization.data(withJSONObject:row,options:.sortedKeys) else { return nil }
            return TVApp(id:String(decoding:data,as:UTF8.self), name:title)
        }
    }
    func launch(_ app: TVApp) async throws { try await write(MQTT.publish(id,action:"launchapp",body:app.id)) }
}
