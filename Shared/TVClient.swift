import Foundation
import Combine

/// One connection to one TV. Every brand implements this.
protocol TVClient: AnyObject {
    var device: TVDevice { get }
    /// True if the TV has a real pointer (touchpad moves a cursor). Otherwise swipes become arrow keys.
    var supportsPointer: Bool { get }
    func togglePlayback() async throws
    func search() async throws
    func replay() async throws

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
    func togglePlayback() async throws { try await send(.play) }
    func search() async throws { throw TVError.unsupported("TV search") }
    func replay() async throws { try await send(.rewind) }
    func moveCursor(dx: Int, dy: Int) async throws { throw TVError.unsupported("Pointer") }
    func click() async throws { try await send(.ok) }
    func apps() async throws -> [TVApp] { [] }
    func launch(_ app: TVApp) async throws { throw TVError.unsupported("Launching apps") }
    func channels() async throws -> [TVChannel] { [] }
    func tune(_ channel: TVChannel) async throws { throw TVError.unsupported("Channel list") }
    func backspace() async throws { throw TVError.unsupported("Backspace") }
    func sendText(_ text: String) async throws { throw TVError.unsupported("Typing") }

    /// Presses a numeric channel number then OK, for TVs without a channel list API.
    func enterNumber(_ digits: String) async throws {
        guard (1...6).contains(digits.count), digits.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw TVError.badResponse("enter 1–6 digits")
        }
        for ch in digits {
            try Task.checkCancellation()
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
        case .fireTV, .vizio, .sony, .philips, .assistant: return NetworkClient(device: device)
        case .renderer: return RendererClient(device: device)
        case .vidaa: return VidaaClient(device: device)
        case .panasonic: return PanasonicClient(device: device)
        case .kodi: return KodiClient(device: device)
        case .roku: return RokuClient(device: device)
        case .samsung: return SamsungClient(device: device)
        case .lg: return LGClient(device: device)
        case .androidTV: return AndroidTVClient(device: device)
        }
    }
}

/// Only the current generation may update the remote. Commands are sent serially
/// and a failed write is never replayed (the TV may have received it).
@MainActor
final class TVController: ObservableObject {
    enum State: Equatable { case idle, connecting, connected, failed(String) }
    @Published private(set) var state: State = .idle
    @Published private(set) var apps: [TVApp] = []
    @Published private(set) var channels: [TVChannel] = []
    @Published private(set) var device: TVDevice?
    @Published private(set) var listError: String?
    @Published private(set) var loading = false
    @Published var toast: String?
    @Published private(set) var paused = false

    private let factory: (TVDevice) -> TVClient
    private var client: TVClient?
    private var revision = 0
    private var connection: Task<Void, Never>?
    private var lists: Task<Void, Never>?
    private var sender: Task<Void, Never>?
    private var wake: Task<Void, Never>?
    private typealias Operation = (TVClient) async throws -> Void
    private var queue: [Operation] = []
    private var pendingMovement = (x:0, y:0)
    private var hasMovement = false

    init(factory: @escaping (TVDevice) -> TVClient = TVClientFactory.make) { self.factory = factory }
    var supportsPointer: Bool { client?.supportsPointer ?? false }

    private func clearSession() {
        revision += 1
        connection?.cancel()
        connection = nil
        lists?.cancel()
        lists = nil
        sender?.cancel()
        sender = nil
        wake?.cancel()
        wake = nil
        client?.disconnect()
        client = nil
        queue.removeAll()
        hasMovement = false
        pendingMovement = (0,0)
        loading = false
        state = .idle
    }
    func suspend() { clearSession() }
    func select(_ new: TVDevice?) {
        clearSession()
        apps = []
        channels = []
        listError = nil
        toast = nil
        paused = false
        device = new
        if new != nil { start() }
    }
    func use(_ new: TVDevice?) async {
        if new?.id != device?.id || (state != .connected && state != .connecting) { select(new) }
        await connection?.value
    }
    func reconnect() async {
        guard let device else { return }
        select(DeviceStore.loadDevices().first { $0.id == device.id } ?? device)
        await connection?.value
    }

    private func start() {
        guard let device, connection == nil else { return }
        guard LocalAddress.valid(device.host) else { state = .failed("Choose a local Wi-Fi address."); return }
        guard !device.brand.needsPIN || device.authorised else { state = .failed("Pair with this TV first."); return }
        let current = revision
        state = .connecting
        let next = factory(device)
        client = next
        connection = Task {
            do {
                try Task.checkCancellation()
                try await next.connect()
                guard revision == current, !Task.isCancelled else { next.disconnect(); return }
                state = .connected
                connection = nil
                refresh()
                drain()
            } catch {
                next.disconnect()
                guard revision == current else { return }
                client = nil
                connection = nil
                queue.removeAll()
                state = .failed(error.localizedDescription)
            }
        }
    }
    func refresh() {
        guard let client, state == .connected, !loading else { return }
        let current = revision
        loading = true
        listError = nil
        lists = Task {
            do {
                let result = try await client.apps()
                guard revision == current else { return }
                var ids = Set<String>()
                apps = result.filter { ids.insert($0.id).inserted }
            } catch {
                guard revision == current else { return }
                listError = error.localizedDescription
            }
            let result = (try? await client.channels()) ?? []
            guard revision == current else { return }
            var ids = Set<String>()
            channels = result.filter { ids.insert($0.id).inserted }
            loading = false
        }
    }

    func press(_ key: RemoteKey) {
        if key == .power, state != .connected, let d = device, let mac = d.mac {
            WakeOnLAN.send(mac:mac,host:d.host)
            toast = "Wake request sent to \(d.name)"
            wake?.cancel()
            wake = Task {
                do { try await Task.sleep(nanoseconds: 7_000_000_000) } catch { return }
                if state != .connected, state != .connecting { await reconnect() }
            }
            return
        }
        if let brand = device?.brand, !brand.supports(key) { toast = TVError.unsupported(key.title).localizedDescription; return }
        run(repeatingKey:[.volumeUp,.volumeDown,.channelUp,.channelDown,.up,.left,.right,.down].contains(key)) {
            try await $0.send(key)
        }
    }
    func type(_ text: String) { run { try await $0.sendText(text) } }
    func backspace(_ count: Int = 1) {
        run { client in
            for _ in 0..<max(0,count) { try Task.checkCancellation(); try await client.backspace() }
        }
    }
    func move(dx: Int, dy: Int) {
        guard supportsPointer, state == .connected else { return }
        pendingMovement.x += dx
        pendingMovement.y += dy
        guard !hasMovement, queue.count < 24 else { return }
        hasMovement = true
        run { [weak self] client in
            guard let self else { return }
            let delta = self.pendingMovement
            self.pendingMovement = (0,0)
            self.hasMovement = false
            try await client.moveCursor(dx:delta.x, dy:delta.y)
        }
    }
    func click() { run { try await $0.click() } }
    func launch(_ app: TVApp) { run { try await $0.launch(app) } }
    func tune(_ channel: TVChannel) { run { try await $0.tune(channel) } }
    func enterNumber(_ digits: String) { run { try await $0.enterNumber(digits) } }
    func replay() { run { try await $0.replay() } }
    func search() { run { try await $0.search() } }
    func togglePlayback() {
        let current = revision
        run { [weak self] client in
            guard let self else { return }
            switch client.device.brand {
            case .roku,.samsung,.androidTV,.fireTV: try await client.togglePlayback()
            default: try await client.send(self.paused ? .play : .pause)
            }
            if self.revision == current { self.paused.toggle() }
        }
    }
    private func run(repeatingKey: Bool = false, _ operation: @escaping Operation) {
        guard let d = device else { toast = "Select a TV first"; return }
        guard state == .connected else {
            if state == .connecting { toast = "Connecting to \(d.name)…"; return }
            toast = "Reconnecting… Tap again once connected."
            start()
            return
        }
        if repeatingKey && queue.count >= 2 { return }
        guard queue.count < 24 else { toast = "TV is busy. Wait a moment."; return }
        queue.append(operation)
        drain()
    }
    private func drain() {
        guard sender == nil, !queue.isEmpty, state == .connected, let client else { return }
        let current = revision
        sender = Task {
            defer { if revision == current { sender = nil } }
            while revision == current, !Task.isCancelled, !queue.isEmpty {
                let operation = queue.removeFirst()
                do { try await operation(client) }
                catch {
                    guard revision == current else { return }
                    toast = error.localizedDescription
                    if let problem = error as? TVError {
                        switch problem {
                        case .unsupported, .badResponse: continue
                        case .pairingDenied: clearSession(); state = .failed(problem.localizedDescription); return
                        default: break
                        }
                    }
                    clearSession()
                    state = .failed(error.localizedDescription)
                    start()
                    return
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
        defer { client.disconnect() }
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
        try await client.send(key)
        // Give the socket a moment to flush before closing.
        try await Task.sleep(nanoseconds: 200_000_000)
    }

    static func launch(appNamed name: String, device: TVDevice? = DeviceStore.loadSelected()) async throws {
        guard let device else { throw TVError.unreachable("no TV selected in the app") }
        let client = TVClientFactory.make(for: device)
        defer { client.disconnect() }
        try await client.connect()
        let apps = try await client.apps()
        guard let app = apps.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) else {
            throw TVError.badResponse("No app named \(name)")
        }
        try await client.launch(app)
        try await Task.sleep(nanoseconds: 200_000_000)
    }
}
