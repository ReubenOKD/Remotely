import Foundation
import Combine
#if os(iOS)
import WidgetKit
#endif

final class DeviceStore: ObservableObject {
    static let groupID = "group.com.reuben.remotely"
    static let shared = DeviceStore()
    private static let lock = NSRecursiveLock()
    static let defaults: UserDefaults = {
        #if os(iOS)
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) != nil {
            return UserDefaults(suiteName: groupID) ?? .standard
        }
        #endif
        return .standard
    }()
    @Published private(set) var devices: [TVDevice]
    @Published var selectedID: String? {
        didSet { Self.defaults.set(selectedID, forKey: "selectedID"); Self.changed() }
    }
    init() {
        devices = Self.loadDevices()
        selectedID = Self.defaults.string(forKey: "selectedID") ?? devices.first?.id
    }
    var selected: TVDevice? { devices.first { $0.id == selectedID } ?? devices.first }
    private static func changed() {
        #if os(iOS)
        WidgetCenter.shared.reloadTimelines(ofKind: "RemoteWidget")
        #endif
    }
    static func loadDevices() -> [TVDevice] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: "devices"),
              var list = try? JSONDecoder().decode([TVDevice].self, from: data) else { return [] }
        list = list.filter { LocalAddress.valid($0.host) }
        var migrated = false
        for i in list.indices {
            let key = list[i].id
            if let legacy = list[i].token {
                if Vault.put(legacy, key) { migrated = true }
            } else { list[i].token = Vault.get(key) }
        }
        if migrated { persist(list) }
        return list
    }
    static func loadSelected() -> TVDevice? {
        let list = loadDevices()
        return list.first { $0.id == defaults.string(forKey: "selectedID") } ?? list.first
    }
    private static func persist(_ list: [TVDevice]) {
        let publicInfo = list.map { d -> TVDevice in var copy = d; copy.token = nil; return copy }
        if let data = try? JSONEncoder().encode(publicInfo) { defaults.set(data, forKey: "devices") }
        changed()
    }
    @discardableResult func upsert(_ device: TVDevice) -> Bool {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard LocalAddress.valid(device.host) else { return false }
        var list = Self.loadDevices()
        var updated = device
        if let token = device.token, !Vault.put(token, device.id) { return false }
        if let i = list.firstIndex(where: { $0.id == device.id }) {
            updated.token = device.token ?? list[i].token
            list[i] = updated
        } else { list.append(updated) }
        Self.persist(list)
        devices = list
        if selectedID == nil { selectedID = device.id }
        return true
    }
    func reload() { devices = Self.loadDevices() }
    func remove(_ device: TVDevice) {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        devices = Self.loadDevices().filter { $0.id != device.id }
        Self.persist(devices)
        Vault.forget(device)
        Self.defaults.removeObject(forKey: "favourites-" + device.id)
        if selectedID == device.id { selectedID = devices.first?.id }
    }
    @discardableResult static func saveToken(_ token: String, for device: TVDevice) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard loadDevices().contains(where: { $0.id == device.id }) else { return false }
        return Vault.put(token, device.id)
    }
}
