import SwiftUI

@main
struct RemotelyApp: App {
    @StateObject private var store = DeviceStore.shared
    @StateObject private var tv = TVController()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(tv)
                .task { await tv.use(store.selected) }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: DeviceStore
    @EnvironmentObject var tv: TVController
    @Environment(\.scenePhase) private var phase

    @State private var showDevices = false
    @State private var showKeyboard = false
    @State private var showNumbers = false
    @State private var pairing: TVDevice?

    var body: some View {
        NavigationStack {
            Group {
                if store.devices.isEmpty {
                    emptyState
                } else {
                    TabView {
                        RemoteView(showKeyboard: $showKeyboard, showNumbers: $showNumbers)
                            .tabItem { Label("Remote", systemImage: "av.remote") }
                        TouchpadView()
                            .tabItem { Label("Touchpad", systemImage: "hand.point.up.left") }
                        AppsView()
                            .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
                        CastView()
                            .tabItem { Label("Cast", systemImage: "airplayvideo") }
                    }
                }
            }
            .navigationTitle(store.selected?.name ?? "Remotely")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showDevices = true } label: { Image(systemName: "tv") }
                }
                ToolbarItem(placement: .topBarTrailing) { statusView }
            }
        }
        .sheet(isPresented: $showDevices) { DevicesView().environmentObject(store).environmentObject(tv) }
        .sheet(isPresented: $showKeyboard) { TypingView().presentationDetents([.medium]) }
        .sheet(isPresented: $showNumbers) { NumberPadView().presentationDetents([.medium]) }
        .sheet(item: $pairing) { d in AndroidPairingView(device: d) }
        .overlay(alignment: .bottom) { toastView }
        .onChange(of: store.selectedID) { _, _ in Task { await tv.use(store.selected) } }
        .onChange(of: phase) { _, new in
            if new == .active, tv.state != .connected, tv.state != .connecting, store.selected != nil {
                Task { await tv.use(store.selected) }
            }
        }
        .onChange(of: tv.state) { _, new in if new == .connected { store.reload() } }
        .onChange(of: tv.toast) { _, t in
            guard t != nil else { return }
            Task {
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                tv.toast = nil
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "tv.badge.wifi").font(.system(size: 64)).foregroundStyle(.tint)
            Text("Add your TV").font(.title2.bold())
            Text("Works with Samsung, LG, Roku and Android / Google TV on the same Wi-Fi.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Find TVs") { showDevices = true }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .padding(32)
    }

    @ViewBuilder private var statusView: some View {
        switch tv.state {
        case .connecting:
            ProgressView()
        case .connected:
            Image(systemName: "circle.fill").foregroundStyle(.green).font(.caption)
        case .failed(let message):
            Menu {
                Text(message)
                Button("Try again") { Task { await tv.reconnect() } }
                if let d = tv.device ?? store.selected, d.brand == .androidTV {
                    Button("Pair again") { pairing = d }
                }
            } label: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        case .idle:
            EmptyView()
        }
    }

    @ViewBuilder private var toastView: some View {
        if let t = tv.toast {
            Text(t)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.thinMaterial, in: Capsule())
                .padding(.bottom, 90)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
