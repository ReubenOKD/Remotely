import Foundation
import Network

/// One-shot async result you can complete from any thread, with a timeout.
final class Gate<T> {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var result: Result<T, Error>?

    func complete(_ r: Result<T, Error>) {
        lock.lock()
        if result != nil { lock.unlock(); return }
        result = r
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: r)
    }

    func succeed(_ value: T) { complete(.success(value)) }
    func fail(_ error: Error) { complete(.failure(error)) }

    func wait(timeout: TimeInterval?) async throws -> T {
        var timer: Task<Void, Never>?
        if let timeout {
            timer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if Task.isCancelled { return }
                self?.fail(TVError.timeout)
            }
        }
        defer { timer?.cancel() }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            lock.lock()
            if let r = result {
                lock.unlock()
                c.resume(with: r)
            } else {
                continuation = c
                lock.unlock()
            }
        }
    }
}

/// Collects repeated XML elements into dictionaries (attributes + child element text).
final class MiniXML: NSObject, XMLParserDelegate {
    private let recordName: String
    private var current: [String: String]?
    private var currentChild: String?
    private var text = ""
    private(set) var records: [[String: String]] = []

    init(recordName: String) { self.recordName = recordName }

    static func parse(_ data: Data, record: String) -> [[String: String]] {
        let handler = MiniXML(recordName: record)
        let p = XMLParser(data: data)
        p.delegate = handler
        p.parse()
        return handler.records
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        if name == recordName {
            current = attributes
        } else if current != nil {
            currentChild = name
        }
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                qualifiedName: String?) {
        if name == recordName {
            if var c = current {
                c["_text"] = text.trimmingCharacters(in: .whitespacesAndNewlines)
                records.append(c)
            }
            current = nil
        } else if current != nil, currentChild == name {
            current?[name] = text.trimmingCharacters(in: .whitespacesAndNewlines)
            currentChild = nil
        }
        text = ""
    }
}

/// Wake-on-LAN magic packet (used to switch TVs on, since most can't be reached when off).
/// Sent straight to the TV and to the subnet broadcast address; iOS may block plain broadcasts
/// without a special entitlement, so the direct packet is the one that usually works.
enum WakeOnLAN {
    static func send(mac: String, host: String) {
        let bytes = mac.split(whereSeparator: { ":-".contains($0) }).compactMap { UInt8($0, radix: 16) }
        guard bytes.count == 6 else { return }
        var packet = Data(repeating: 0xFF, count: 6)
        for _ in 0..<16 { packet.append(contentsOf: bytes) }

        var targets = [host, "255.255.255.255"]
        let parts = host.split(separator: ".")
        if parts.count == 4 { targets.append(parts.prefix(3).joined(separator: ".") + ".255") }

        for target in targets {
            for port: UInt16 in [9, 7] {
                let conn = NWConnection(host: NWEndpoint.Host(target), port: NWEndpoint.Port(rawValue: port)!, using: .udp)
                conn.start(queue: .global())
                conn.send(content: packet, completion: .contentProcessed { _ in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { conn.cancel() }
                })
            }
        }
    }
}

/// Accepts the TVs' self-signed certificates (they only live on the local network).
final class TrustAllDelegate: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

extension String {
    var urlEncoded: String { addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? self }
}
