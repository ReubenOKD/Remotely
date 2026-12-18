import Foundation

/// One connection to one TV. Every brand implements this.
protocol TVClient: AnyObject {
    var device: TVDevice { get }
    /// True if the TV has a real pointer (touchpad moves a cursor). Otherwise swipes become arrow keys.
    var supportsPointer: Bool { get }

    func connect() async throws
    func disconnect()
    func send(_ key: RemoteKey) async throws
    func sendText(_ text: String) async throws
    func backspace() async throws
    func moveCursor(dx: Int, dy: Int) async throws
    func click() async throws
    func apps() async throws -> [TVApp]
    func launch(_ app: TVApp) async throws
    func channels() async throws -> [TVChannel]
    func tune(_ channel: TVChannel) async throws
}

extension TVClient {
    var supportsPointer: Bool { false }
    func moveCursor(dx: Int, dy: Int) async throws {}
    func click() async throws { try await send(.ok) }
    func apps() async throws -> [TVApp] { [] }
    func launch(_ app: TVApp) async throws { throw TVError.unsupported("Launching apps") }
    func channels() async throws -> [TVChannel] { [] }
    func tune(_ channel: TVChannel) async throws { throw TVError.unsupported("Channel list") }
    func backspace() async throws { throw TVError.unsupported("Backspace") }
    func sendText(_ text: String) async throws { throw TVError.unsupported("Typing") }

    /// Presses a numeric channel number then OK, for TVs without a channel list API.
    func enterNumber(_ digits: String) async throws {
        for ch in digits {
            if let key = RemoteKey.allCases.first(where: { $0.digit == ch }) {
                try await send(key)
                try await Task.sleep(nanoseconds: 150_000_000)
            }
        }
        try await send(.ok)
    }
}

enum TVClientFactory {
    static func make(for device: TVDevice) -> TVClient {
        switch device.brand {
        case .roku: return RokuClient(device: device)
        case .samsung: return SamsungClient(device: device)
        case .lg: return LGClient(device: device)
        case .androidTV: return AndroidTVClient(device: device)
        }
    }
}

/// Keeps one live connection for the UI, reconnecting when needed.
@MainActor
final class TVController: ObservableObject {
    enum State: Equatable { case idle, connecting, connected, failed(String) }

    @Published private(set) var state: State = .idle
    @Published private(set) var apps: [TVApp] = []
    @Published private(set) var channels: [TVChannel] = []
    @Published var toast: String?

    private(set) var device: TVDevice?
    private var client: TVClient?

    var supportsPointer: Bool { client?.supportsPointer ?? false }

    func use(_ device: TVDevice?) async {
        if device?.id == self.device?.id, state == .connected { return }
        client?.disconnect()
        client = nil
        apps = []
        channels = []
        guard let device else { self.device = nil; state = .idle; return }
        // Re-read from disk so a token saved by an earlier pairing isn't lost.
        let fresh = DeviceStore.loadDevices().first { $0.id == device.id } ?? device
        self.device = fresh
        await connect(fresh)
    }

    func reconnect() async {
        guard let d = DeviceStore.loadDevices().first(where: { $0.id == device?.id }) ?? device else { return }
        client?.disconnect()
        client = nil
        await connect(d)
    }

    private func connect(_ device: TVDevice) async {
        state = .connecting
        let c = TVClientFactory.make(for: device)
        do {
            try await c.connect()
            client = c
            state = .connected
            Task { await self.loadLists() }
        } catch {
            c.disconnect()
            state = .failed(error.localizedDescription)
        }
    }

    private func loadLists() async {
        guard let client else { return }
        apps = (try? await client.apps()) ?? []
        channels = (try? await client.channels()) ?? []
    }

    func press(_ key: RemoteKey) {
        if key == .power, state != .connected, let mac = device?.mac {
            WakeOnLAN.send(mac: mac, host: device?.host ?? "")
            toast = "Waking the TV…"
            Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                await self.reconnect()
            }
            return
        }
        run { try await $0.send(key) }
    }

    func type(_ text: String) { run { try await $0.sendText(text) } }
    func backspace(_ count: Int = 1) { run { for _ in 0..<count { try await $0.backspace() } } }
    func move(dx: Int, dy: Int) { run(quiet: true) { try await $0.moveCursor(dx: dx, dy: dy) } }
    func click() { run { try await $0.click() } }
    func launch(_ app: TVApp) { run { try await $0.launch(app) } }
    func tune(_ ch: TVChannel) { run { try await $0.tune(ch) } }
    func enterNumber(_ digits: String) { run { try await $0.enterNumber(digits) } }

    private func run(quiet: Bool = false, _ op: @escaping (TVClient) async throws -> Void) {
        Task {
            if client == nil, let d = device { await connect(d) }
            guard let client else { return }
            do { try await op(client) } catch {
                if quiet { return }
                // One retry after reconnecting, since TVs drop idle sockets.
                await reconnect()
                if let retry = self.client {
                    do { try await op(retry) } catch { toast = error.localizedDescription }
                } else {
                    toast = error.localizedDescription
                }
            }
        }
    }
}

/// Fire-and-forget sender for Siri Shortcuts and widget buttons (no UI session).
enum QuickSend {
    static func press(_ key: RemoteKey, device: TVDevice? = DeviceStore.loadSelected()) async throws {
        guard let device else { throw TVError.unreachable("no TV selected in the app") }
        let client = TVClientFactory.make(for: device)
        do {
            try await client.connect()
        } catch {
            // A TV in standby can't be reached; Wake-on-LAN switches it on.
            if key == .power, let mac = device.mac {
                WakeOnLAN.send(mac: mac, host: device.host)
                return
            }
            throw error
        }
        defer { client.disconnect() }
        try await client.send(key)
        // Give the socket a moment to flush before closing.
        try await Task.sleep(nanoseconds: 200_000_000)
    }

    static func launch(appNamed name: String, device: TVDevice? = DeviceStore.loadSelected()) async throws {
        guard let device else { throw TVError.unreachable("no TV selected in the app") }
        let client = TVClientFactory.make(for: device)
        try await client.connect()
        defer { client.disconnect() }
        let apps = try await client.apps()
        guard let app = apps.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) else {
            throw TVError.badResponse("No app named \(name)")
        }
        try await client.launch(app)
        try await Task.sleep(nanoseconds: 200_000_000)
    }
}
