import Foundation
import Combine

/// Saved TVs, shared between the app, the widget and Siri Shortcuts through an App Group.
final class DeviceStore: ObservableObject {
    static let groupID = "group.com.reuben.remotely"
    static let shared = DeviceStore()

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: groupID) ?? .standard
    }

    @Published private(set) var devices: [TVDevice]
    @Published var selectedID: String? {
        didSet { Self.defaults.set(selectedID, forKey: "selectedID") }
    }

    init() {
        devices = Self.loadDevices()
        selectedID = Self.defaults.string(forKey: "selectedID") ?? devices.first?.id
    }

    var selected: TVDevice? {
        devices.first { $0.id == selectedID } ?? devices.first
    }

    static func loadDevices() -> [TVDevice] {
        guard let data = defaults.data(forKey: "devices"),
              let list = try? JSONDecoder().decode([TVDevice].self, from: data) else { return [] }
        return list
    }

    /// Used by the widget / intents (no UI object needed).
    static func loadSelected() -> TVDevice? {
        let list = loadDevices()
        let id = defaults.string(forKey: "selectedID")
        return list.first { $0.id == id } ?? list.first
    }

    static func persist(_ list: [TVDevice]) {
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: "devices")
        }
    }

    /// Insert or replace a device (matched by id).
    func upsert(_ device: TVDevice) {
        devices = Self.loadDevices()
        if let i = devices.firstIndex(where: { $0.id == device.id }) {
            // Keep a saved token/mac if the new record doesn't have one.
            var merged = device
            if merged.token == nil { merged.token = devices[i].token }
            if merged.mac == nil { merged.mac = devices[i].mac }
            devices[i] = merged
        } else {
            devices.append(device)
        }
        Self.persist(devices)
        if selectedID == nil { selectedID = device.id }
    }

    func reload() { devices = Self.loadDevices() }

    func remove(_ device: TVDevice) {
        devices = Self.loadDevices()
        devices.removeAll { $0.id == device.id }
        Self.persist(devices)
        if selectedID == device.id { selectedID = devices.first?.id }
    }

    /// Called by clients when the TV hands out a pairing token.
    static func saveToken(_ token: String, for device: TVDevice) {
        var list = loadDevices()
        if let i = list.firstIndex(where: { $0.id == device.id }) {
            list[i].token = token
            persist(list)
        }
    }
}
