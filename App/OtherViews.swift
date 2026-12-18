import SwiftUI
import UIKit

// MARK: - Touchpad

struct TouchpadView: View {
    @EnvironmentObject var tv: TVController
    @State private var last: CGSize = .zero
    @State private var accumulated: CGSize = .zero
    @State private var lastSent = Date.distantPast
    @State private var moved = false

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.quaternary)
                VStack(spacing: 8) {
                    Image(systemName: "hand.point.up.left.fill").font(.largeTitle)
                    Text(tv.supportsPointer ? "Slide to move the cursor, tap to click"
                                            : "Swipe to move, tap to select")
                        .font(.footnote)
                }
                .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in handleDrag(value) }
                    .onEnded { value in
                        if !moved { tv.click() }
                        last = .zero
                        accumulated = .zero
                        moved = false
                    }
            )

            HStack(spacing: 24) {
                KeyButton(key: .back, symbol: "arrow.uturn.backward")
                KeyButton(key: .home, symbol: "house.fill")
                Rocker(up: .volumeUp, down: .volumeDown, title: "VOL", upSymbol: "plus", downSymbol: "minus")
                KeyButton(key: .mute, symbol: "speaker.slash.fill")
            }
        }
        .padding()
    }

    private func handleDrag(_ value: DragGesture.Value) {
        let delta = CGSize(width: value.translation.width - last.width,
                           height: value.translation.height - last.height)
        last = value.translation
        if abs(value.translation.width) + abs(value.translation.height) > 6 { moved = true }
        guard moved else { return }

        if tv.supportsPointer {
            accumulated.width += delta.width
            accumulated.height += delta.height
            let now = Date()
            guard now.timeIntervalSince(lastSent) > 0.03 else { return }
            lastSent = now
            let dx = Int((accumulated.width * 2).rounded())
            let dy = Int((accumulated.height * 2).rounded())
            accumulated = .zero
            if dx != 0 || dy != 0 { tv.move(dx: dx, dy: dy) }
        } else {
            // No pointer on this TV: turn swipes into arrow presses every ~40pt.
            accumulated.width += delta.width
            accumulated.height += delta.height
            let step: CGFloat = 40
            while abs(accumulated.width) >= step {
                tv.press(accumulated.width > 0 ? .right : .left)
                accumulated.width -= accumulated.width > 0 ? step : -step
            }
            while abs(accumulated.height) >= step {
                tv.press(accumulated.height > 0 ? .down : .up)
                accumulated.height -= accumulated.height > 0 ? step : -step
            }
        }
    }
}

// MARK: - Apps & channels

struct AppsView: View {
    @EnvironmentObject var tv: TVController
    @State private var mode = 0
    @State private var query = ""
    @State private var number = ""
    @State private var custom = ""

    private var isAndroid: Bool { tv.device?.brand == .androidTV }

    var body: some View {
        VStack(spacing: 8) {
            Picker("", selection: $mode) {
                Text("Apps").tag(0)
                Text("Channels").tag(1)
            }
            .pickerStyle(.segmented)
            .padding([.horizontal, .top])

            TextField("Search", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal)

            List {
                if mode == 0 { appsSection } else { channelsSection }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder private var appsSection: some View {
        if isAndroid {
            HStack {
                TextField("Package name or link", text: $custom)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("Open") {
                    let id = custom.contains("://") ? custom : "market://launch?id=\(custom)"
                    tv.launch(TVApp(id: id, name: custom))
                }
                .disabled(custom.isEmpty)
            }
        }
        let list = tv.apps.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        if list.isEmpty {
            Text(tv.state == .connected ? "No apps found on this TV." : "Connect to a TV to see its apps.")
                .foregroundStyle(.secondary)
        }
        ForEach(list) { app in
            Button { tv.launch(app) } label: {
                HStack {
                    Image(systemName: "app.fill").foregroundStyle(.tint)
                    Text(app.name)
                    Spacer()
                }
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var channelsSection: some View {
        HStack {
            TextField("Channel number", text: $number).keyboardType(.numberPad)
            Button("Go") { tv.enterNumber(number); number = "" }.disabled(number.isEmpty)
        }
        let list = tv.channels.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.number.contains(query) }
        if list.isEmpty {
            Text("This TV didn't share a channel list. Type a number above, or use the channel buttons.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        ForEach(list) { ch in
            Button { tv.tune(ch) } label: {
                HStack {
                    Text(ch.number).monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                    Text(ch.name)
                    Spacer()
                }
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - TV list, scanning, manual add

struct DevicesView: View {
    @EnvironmentObject var store: DeviceStore
    @EnvironmentObject var tv: TVController
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scanner = TVScanner()
    @State private var showManual = false
    @State private var pairing: TVDevice?

    var body: some View {
        NavigationStack {
            List {
                Section("My TVs") {
                    if store.devices.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                    ForEach(store.devices) { d in
                        Button {
                            store.selectedID = d.id
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(d.name)
                                    Text("\(d.brand.title) · \(d.host)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if d.id == store.selected?.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button("Delete", role: .destructive) { store.remove(d) }
                            if d.brand == .androidTV {
                                Button("Pair") { pairing = d }.tint(.blue)
                            }
                        }
                    }
                }

                Section("Find TVs") {
                    Button {
                        Task { await scanner.scan() }
                    } label: {
                        HStack {
                            Label(scanner.scanning ? "Scanning…" : "Scan my Wi-Fi", systemImage: "wifi")
                            Spacer()
                            if scanner.scanning { ProgressView(value: scanner.progress).frame(width: 60) }
                        }
                    }
                    .disabled(scanner.scanning)

                    ForEach(scanner.found.filter { f in !store.devices.contains { $0.id == f.id } }) { d in
                        Button { add(d) } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(d.name)
                                    Text("\(d.brand.title) · \(d.host)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(.tint)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    if let m = scanner.message { Text(m).font(.footnote).foregroundStyle(.secondary) }
                }

                Section {
                    Button("Add by IP address") { showManual = true }
                } footer: {
                    Text("Samsung and LG TVs show a pairing prompt on the first connect: press Allow / OK with your TV remote. Android TV shows a code to type in.")
                }
            }
            .navigationTitle("TVs")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $showManual) { ManualAddView { add($0) } }
            .sheet(item: $pairing) { d in AndroidPairingView(device: d) }
            .task { if store.devices.isEmpty { await scanner.scan() } }
        }
    }

    private func add(_ device: TVDevice) {
        store.upsert(device)
        store.selectedID = device.id
        switch device.brand {
        case .androidTV:
            let saved = DeviceStore.loadDevices().first { $0.id == device.id } ?? device
            if saved.token == nil { pairing = saved } else { dismiss() }
        case .samsung, .lg:
            tv.toast = "Accept the pairing prompt on your TV."
            dismiss()
        case .roku:
            dismiss()
        }
    }
}

struct ManualAddView: View {
    let onAdd: (TVDevice) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var brand: TVBrand = .samsung
    @State private var name = ""
    @State private var host = ""
    @State private var mac = ""

    var body: some View {
        NavigationStack {
            Form {
                Picker("Brand", selection: $brand) {
                    ForEach(TVBrand.allCases) { Text($0.title).tag($0) }
                }
                TextField("Name (optional)", text: $name)
                TextField("IP address, e.g. 192.168.1.50", text: $host)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                TextField("Wi-Fi MAC address (optional, for power on)", text: $mac)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
            .navigationTitle("Add TV")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let ip = host.trimmingCharacters(in: .whitespaces)
                        let tvName = name.isEmpty ? "\(brand.title) (\(ip))" : name
                        let m = mac.trimmingCharacters(in: .whitespaces)
                        dismiss()
                        onAdd(TVDevice(name: tvName, brand: brand, host: ip, mac: m.isEmpty ? nil : m))
                    }
                    .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - Android TV pairing

struct AndroidPairingView: View {
    let device: TVDevice
    @EnvironmentObject var store: DeviceStore
    @EnvironmentObject var tv: TVController
    @Environment(\.dismiss) private var dismiss

    enum Stage: Equatable { case starting, waitingForCode, finishing, failed(String) }
    @State private var stage: Stage = .starting
    @State private var code = ""
    @State private var pairing: AndroidTVPairing?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "tv.and.hifispeaker.fill").font(.system(size: 56)).foregroundStyle(.tint)
                switch stage {
                case .starting:
                    ProgressView("Contacting \(device.name)…")
                case .waitingForCode, .finishing:
                    Text("Type the 6-character code now showing on your TV.")
                        .multilineTextAlignment(.center)
                    TextField("Code", text: $code)
                        .font(.system(.title, design: .monospaced))
                        .multilineTextAlignment(.center)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 40)
                    Button("Pair") { Task { await finish() } }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(code.count != 6 || stage == .finishing)
                case .failed(let message):
                    Text(message).multilineTextAlignment(.center)
                    Button("Try again") { Task { await start() } }.buttonStyle(.bordered)
                }
                Spacer()
            }
            .padding()
            .navigationTitle("Pair TV")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pairing?.cancel(); dismiss() } } }
            .task { await start() }
        }
    }

    private func start() async {
        stage = .starting
        code = ""
        let p = AndroidTVPairing(host: device.host)
        pairing = p
        do {
            try await p.start()
            stage = .waitingForCode
        } catch {
            stage = .failed(error.localizedDescription)
        }
    }

    private func finish() async {
        guard let pairing else { return }
        stage = .finishing
        do {
            try await pairing.finish(code: code)
            DeviceStore.saveToken("paired", for: device)
            store.reload()
            dismiss()
            await tv.use(store.selected)
        } catch {
            stage = .failed(error.localizedDescription)
        }
    }
}
