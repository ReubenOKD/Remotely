import SwiftUI
import UniformTypeIdentifiers

struct DevicesView: View {
    @EnvironmentObject var store: DeviceStore
    @EnvironmentObject var tv: TVController
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scanner = TVScanner()
    @ViewState private var manual = false
    @ViewState private var draft: TVDevice?
    @ViewState private var code: TVDevice?
    @ViewState private var pending: TVDevice?
    @ViewState private var issue: String?
    @ViewState private var scanID = 0
    let preset: TVBrand?
    var onConnect: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if let preset {
                    Section(preset.title) { Text(preset.guide).font(.subheadline) }
                }
                if let issue { Text(issue).font(.footnote).foregroundStyle(.orange) }
                if !store.devices.isEmpty {
                    Section("My TVs") {
                        ForEach(store.devices) { d in
                            HStack {
                                Button { select(d) } label: { row(d) }.buttonStyle(.plain)
                                Menu {
                                    Button("Edit details") { draft = d; manual = true }
                                    if d.brand.needsPIN { Button("Pair again") { tv.suspend(); code = d } }
                                    Button("Forget TV",role:.destructive) { if tv.device?.id == d.id { tv.suspend() }; store.remove(d) }
                                } label: { Image(systemName:"ellipsis.circle").frame(width:44,height:44) }
                            }
                        }
                    }
                }
                Section("On this Wi-Fi") {
                    HStack {
                        if scanner.scanning {
                            ProgressView()
                            Text("Looking for TVs…").font(.subheadline)
                        } else {
                            Button("Search again") { scanID += 1 }
                        }
                    }
                    ForEach(scanner.found.filter { d in
                        !store.devices.contains(where:{ $0.id == d.id }) && (preset == nil || preset == d.brand)
                    }) { d in
                        Button { select(d) } label: { row(d) }.buttonStyle(.plain)
                    }
                    if let note = scanner.message {
                        Text(note).foregroundStyle(.secondary).font(.footnote)
                    }
                    if !scanner.scanning && !scanner.details.isEmpty {
                        DisclosureGroup("Scan details") {
                            ForEach(Array(scanner.details.enumerated()),id:\.offset) { _,line in
                                Text(line).font(.caption.monospaced()).textSelection(.enabled)
                            }
                        }.font(.footnote)
                    }
                }
                Section {
                    Button { draft = nil; manual = true } label: { Label("Add by IP address",systemImage:"plus.circle") }
                    Button("Open local network settings") {
                        if let url = URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                } footer: {
                    Text("Turn on your TV and connect both devices to the same Wi-Fi. Some TVs need a manual IP address. Find it in the TV’s network settings.")
                }
            }
            .navigationTitle("Choose TV").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .task(id:scanID) { await scanner.scan() }
            .onDisappear { scanner.stop() }
            .sheet(isPresented:$manual,onDismiss:{
                if let pending { self.pending = nil; select(pending) }
            }) {
                ManualAddView(preset:preset,original:draft) { pending = $0 }
            }
            .sheet(item:$code) { d in PairView(device:d) { paired in storeAndConnect(paired) } }
        }
    }
    private func row(_ d: TVDevice) -> some View {
        HStack {
            Image(systemName:"tv").foregroundStyle(Palette.highlight)
            VStack(alignment:.leading,spacing:4) {
                Text(d.name).font(.headline)
                Text("\(d.brand.title) · \(d.host)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if store.selected?.id == d.id { Image(systemName:"checkmark").foregroundStyle(Palette.highlight) }
        }.frame(minHeight:46).contentShape(Rectangle())
    }
    private func select(_ d: TVDevice) {
        if d.brand.needsPIN && !d.authorised { tv.suspend(); code = d; return }
        if d.brand == .sony && !d.authorised { draft = d; manual = true; return }
        storeAndConnect(d)
    }
    private func storeAndConnect(_ d: TVDevice) {
        guard store.upsert(d) else { issue = "Could not save this TV. Check its address and Keychain access."; return }
        let saved = store.devices.first { $0.id == d.id } ?? d
        store.selectedID = saved.id
        tv.select(saved)
        if [.samsung,.lg].contains(d.brand), !saved.authorised { tv.toast = "Approve Remotely on your TV." }
        onConnect()
        dismiss()
    }
}

struct ManualAddView: View {
    @Environment(\.dismiss) private var dismiss
    let preset: TVBrand?
    let original: TVDevice?
    let add: (TVDevice) -> Void
    @ViewState private var brand: TVBrand = .androidTV
    @ViewState private var name = ""
    @ViewState private var host = ""
    @ViewState private var mac = ""
    @ViewState private var secret = ""
    @ViewState private var entity = ""
    @ViewState private var port = "8123"
    @ViewState private var secure = true
    @ViewState private var legacy = false

    private var clean: String { host.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var validation: String? {
        if !LocalAddress.valid(clean) { return "Enter a private IPv4 address, such as 192.168.1.50." }
        if !mac.isEmpty && LocalAddress.mac(mac) == nil { return "Enter a six-byte MAC, such as 70:11:22:33:44:55." }
        if brand == .assistant {
            if !LocalAddress.entity(entity) { return "Enter the entity ID starting with remote." }
            if !(1...65535).contains(Int(port) ?? 0) { return "Enter a valid server port." }
        }
        if [.assistant,.sony].contains(brand) && secret.isEmpty && original?.authorised != true { return "Enter the credential for this connection." }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("TV system",selection:$brand) {
                        ForEach(TVBrand.allCases) { Text($0.title).tag($0) }
                    }.disabled(original != nil)
                    Text(brand.guide).foregroundStyle(.secondary).font(.footnote)
                    TextField("Name (optional)",text:$name)
                    TextField(brand == .assistant ? "Server IP" : "TV IP address",text:$host)
                        .keyboardType(.decimalPad).disabled(original?.authorised == true)
                    if brand != .assistant { TextField("MAC for wake (optional)",text:$mac).textInputAutocapitalization(.characters) }
                }
                if brand == .vizio || brand == .samsung {
                    Toggle(brand == .vizio ? "Older firmware (port 9000)" : "Legacy connection (unencrypted)",isOn:$legacy)
                        .disabled(brand == .samsung && original?.authorised == true)
                }
                if brand == .assistant {
                    Section {
                        TextField("Remote entity",text:$entity).textInputAutocapitalization(.never).disabled(original != nil)
                        TextField("Port",text:$port).keyboardType(.numberPad).disabled(original?.authorised == true)
                        Toggle("HTTPS",isOn:$secure).disabled(original?.authorised == true)
                        if !secure { Text("HTTP sends the access token unencrypted. Only use it on a trusted local network.").foregroundStyle(.orange).font(.footnote) }
                    }
                }
                if [.assistant,.sony].contains(brand) {
                    SecureField(original?.authorised == true ? "Leave blank to keep existing key" :
                                    (brand == .sony ? "TV pre-shared key" : "Home Assistant access token"), text:$secret)
                        .textInputAutocapitalization(.never)
                }
                if let validation { Text(validation).font(.footnote).foregroundStyle(.secondary) }
            }
            .autocorrectionDisabled()
            .navigationTitle(original == nil ? "Add TV" : "TV details").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) { Button("Connect",action:save).disabled(validation != nil) }
            }
            .onAppear {
                brand = original?.brand ?? preset ?? .androidTV
                name = original?.name ?? ""
                host = original?.host ?? ""
                mac = original?.mac ?? ""
                entity = original?.entity ?? ""
                legacy = [8001,9000].contains(original?.port ?? 0)
                secure = original?.secure ?? true
                if brand == .assistant { port = String(original?.port ?? 8123) }
            }.onChange(of:brand) { _,_ in secret = ""; if original == nil { legacy = false } }
        }
    }
    private func save() {
        let title = name.trimmingCharacters(in:.whitespacesAndNewlines)
        var device = TVDevice(name:title.isEmpty ? brand.title : title,brand:brand,host:clean,mac:LocalAddress.mac(mac))
        if [.sony,.assistant].contains(brand) { device.token = secret.isEmpty ? original?.token : secret }
        if original?.id == device.id && brand.needsPIN { device.token = original?.token }
        if brand == .assistant { device.entity = entity; device.secure = secure; device.port = Int(port) }
        if legacy && [.samsung,.vizio].contains(brand) { device.port = brand == .vizio ? 9000 : 8001 }
        add(device)
        dismiss()
    }
}

struct PairView: View {
    let device: TVDevice
    let finish: (TVDevice) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var entry = ""
    @ViewState private var pairing: PINSession?
    @ViewState private var working = true
    @ViewState private var failure: String?
    @ViewState private var generation = 0
    @ViewState private var ended = false
    @ViewState private var importing = false
    @FocusState private var focused: Bool
    private var android: Bool { device.brand == .androidTV }
    var body: some View {
        NavigationStack {
            VStack(spacing:22) {
                Image(systemName:"tv.badge.wifi").font(.system(size:50)).foregroundStyle(Palette.highlight)
                Text(device.name).font(.title2.bold())
                if let failure {
                    Text(failure)
                    if device.brand == .vidaa && !VidaaIdentity.installed {
                        Button("Import certificate") { importing = true }.buttonStyle(.borderedProminent)
                    }
                    Button("Get another code") { generation += 1 }
                } else if working {
                    ProgressView("Waiting for the TV…")
                } else {
                    Text(android ? "Enter the six characters on your TV." : "Enter the four digits on your TV.")
                    TextField("TV code",text:$entry)
                        .textInputAutocapitalization(.characters).keyboardType(android ? .asciiCapable : .numberPad)
                        .autocorrectionDisabled().font(.system(.title,design:.monospaced)).focused($focused)
                        .textFieldStyle(.roundedBorder).frame(maxWidth:260)
                        .onChange(of:entry) { _,v in entry = String(v.uppercased().filter { $0.isASCII && (android ? $0.isHexDigit : $0.isNumber) }.prefix(android ? 6 : 4)) }
                    Button("Pair") { Task { await submit() } }.buttonStyle(.borderedProminent)
                        .disabled(entry.count != (android ? 6 : 4)).controlSize(.large)
                }
                Text(device.brand.guide).font(.footnote).foregroundStyle(.secondary)
                Spacer()
            }.padding(24).multilineTextAlignment(.center)
                .navigationTitle("Pair TV").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Cancel") { ended = true; pairing?.cancel(); dismiss() } }
                .task(id:generation) { await start() }
                .onDisappear { ended = true; pairing?.cancel() }
                .fileImporter(isPresented:$importing,allowedContentTypes:[.item],allowsMultipleSelection:true) { result in
                    importCertificate(result)
                }
        }
    }
    private func start() async {
        pairing?.cancel()
        entry = ""; failure = nil; working = true
        let client: PINSession
        if android { client = AndroidTVPairing(host:device.host) }
        else if device.brand == .vidaa { client = VidaaPairing(device) }
        else { client = CodePairing(device) }
        pairing = client
        do { try await client.start(); working = false; focused = true }
        catch { failure = error.localizedDescription }
    }
    /// VIDAA client certificate: one combined PEM, or the .pem and .key files together.
    private func importCertificate(_ result: Result<[URL], Error>) {
        do {
            let text = try result.get().map { url -> String in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try String(contentsOf:url,encoding:.utf8)
            }.joined(separator:"\n")
            try VidaaIdentity.install(pem:text)
            generation += 1
        } catch { failure = error.localizedDescription }
    }
    private func submit() async {
        guard !working, let pairing else { return }
        working = true
        do {
            var result = device
            result.token = try await pairing.confirm(entry)
            guard !ended else { return }
            ended = true
            dismiss()
            finish(result)
        } catch { failure = error.localizedDescription }
    }
}
