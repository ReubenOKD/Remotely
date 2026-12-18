import SwiftUI

@main
struct RemotelyApp: App {
    @StateObject private var store = DeviceStore.shared
    @StateObject private var tv = TVController()
    @StateObject private var cast = CastModel()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(tv)
                .environmentObject(cast)
                .preferredColorScheme(.dark)
                .tint(Palette.highlight)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: DeviceStore
    @EnvironmentObject var tv: TVController
    @EnvironmentObject var cast: CastModel
    @Environment(\.scenePhase) private var phase
    @ViewState private var tab: RemoteTab = .remote
    @ViewState private var panel: Panel?
    @ViewState private var preset: TVBrand?
    @ViewState private var touch = false
    @ViewState private var query = ""
    @ViewState private var showFailure = false
    @AppStorage("keepAwake") private var keepAwake = false

    private var layout: some View {
        VStack(spacing:0) {
            RemoteHeader(tab:tab,status:tv.state,title:store.selected?.name,
                         power:{ if store.selected == nil { choose() } else { tv.press(.power) } },
                         connect:{ choose() },settings:{ panel = .preferences })
            ZStack {
                Palette.canvas
                if tab == .settings {
                    SettingsView(choose:choose,preferences:{ panel = .preferences })
                } else if store.selected == nil {
                    notConnected
                } else if tab == .remote {
                    ViewThatFits(in:.vertical) {
                        remote.frame(minHeight:456)
                        ScrollView { remote.frame(height:492) }
                    }
                } else {
                    AppsView(query:$query).id(store.selectedID)
                }
            }
            .overlay(alignment:.top) {
                if let notice = tv.toast {
                    Text(notice).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                        .padding(12).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:15))
                        .padding(8).allowsHitTesting(false)
                }
            }
            if tab != .settings {
                if case .failed = tv.state {
                    Button { showFailure = true } label: {
                        Label("Connection failed · Tap for help",systemImage:"exclamationmark.triangle.fill")
                            .font(.footnote.weight(.semibold)).frame(maxWidth:.infinity,minHeight:42)
                    }.foregroundStyle(.orange)
                } else if tv.state == .connecting {
                    HStack { ProgressView().controlSize(.small); Text("Connecting…").font(.caption) }.frame(height:34)
                }
            }
            RemoteBar(tab:$tab)
        }
        .background(Palette.canvas.ignoresSafeArea())
    }
    private var overlays: some View {
        layout.sheet(item:$panel) { item in
            switch item {
            case .devices: DevicesView(preset:preset) { tab = .remote }
            case .keyboard: TypingView().presentationDetents([.medium,.large])
            case .number,.more: MoreControls(numbers:item == .number).presentationDetents([.large])
            case .cast: CastView().presentationDetents([.medium,.large])
            case .preferences: PreferencesView().presentationDetents([.medium,.large])
            case .pairing:
                if let d = store.selected { PairView(device:d) { device in
                    save(device)
                } }
            }
        }
        .alert("TV connection",isPresented:$showFailure) {
            if store.selected?.brand.needsPIN == true { Button("Pair again") { tv.suspend(); panel = .pairing } }
            Button("Reconnect") { Task { await tv.reconnect() } }
            Button("Choose TV") { choose() }
            Button("Cancel",role:.cancel) {}
        } message: {
            if case .failed(let error) = tv.state { Text(error + "\n\n" + (store.selected?.brand.guide ?? "")) }
        }
    }
    var body: some View {
        overlays.task(id:tv.toast) {
            guard tv.toast != nil else { return }
            do { try await Task.sleep(nanoseconds:3_000_000_000); tv.toast = nil } catch {}
        }
        .onAppear {
            if tv.state == .idle { tv.select(store.selected) }
            UIApplication.shared.isIdleTimerDisabled = keepAwake
        }
        .onChange(of:store.selected?.id) { _,_ in
            query = ""
            touch = false
            cast.reset()
            if tv.device?.id != store.selected?.id { tv.select(store.selected) }
        }
        .onChange(of:tv.state) { _,new in if new == TVController.State.connected { store.reload() } }
        .onChange(of:keepAwake) { _,new in UIApplication.shared.isIdleTimerDisabled = new }
        .onChange(of:phase) { _,next in
            UIApplication.shared.isIdleTimerDisabled = next == .active && keepAwake
            if next == .background { tv.suspend() }
            if next == .active && tv.state == .idle && panel == nil { tv.select(store.selected) }
        }
        .onChange(of:panel) { _,value in
            if value == nil, tv.state == .idle, phase == .active { tv.select(store.selected) }
        }
    }

    private var remote: some View {
        RemoteView(panel:$panel,touch:$touch) {
            if let brand = store.selected?.brand, [.samsung,.lg,.roku,.androidTV].contains(brand) {
                tv.search()
            } else { tab = .apps }
        }.id(store.selectedID)
    }

    private var notConnected: some View {
        VStack(spacing:14) {
            Image(systemName:"tv.slash").font(.system(size:37,weight:.medium))
                .frame(width:108,height:108).background(Palette.panel,in:Circle()).padding(.bottom,15)
            Text("Not connected").font(.title2.weight(.medium))
            Text("Choose a TV on your Wi-Fi network.").font(.subheadline).foregroundStyle(.secondary)
            Button { choose() } label: {
                Label("Connect",systemImage:"airplayvideo").font(.headline)
                    .padding(.horizontal,25).frame(height:46).background(Palette.cross,in:Capsule())
            }.buttonStyle(.plain).padding(.top,14)
        }
    }
    private func choose(_ brand: TVBrand? = nil) { preset = brand; panel = .devices }
    private func save(_ device: TVDevice) {
        if store.upsert(device) { store.selectedID = device.id; tv.select(device) }
        else { tv.toast = "Could not save the pairing in Keychain." }
    }
}

struct PreferencesView: View {
    @AppStorage("feedback") private var feedback = true
    @AppStorage("keepAwake") private var keepAwake = false
    @AppStorage("sensitivity") private var sensitivity = 1.0
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Toggle("Button haptics",isOn:$feedback)
                Toggle("Keep the screen awake",isOn:$keepAwake)
                Section("Touchpad speed") {
                    Slider(value:$sensitivity,in:0.5...2,step:0.1) { Text("Sensitivity") }
                    Button("Reset to normal") { sensitivity = 1 }
                }
                Section("Access") {
                    Button("Open iOS settings") { if let url = URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                    Text("Allow Local Network to find and control TVs. Pairing details stay in the device Keychain.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Preferences").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
