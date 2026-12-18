import SwiftUI

struct AppsView: View {
    @EnvironmentObject var tv: TVController
    @Binding var query: String
    @ViewState private var mode = 0
    @ViewState private var number = ""
    @ViewState private var custom = ""
    @ViewState private var favourites = Set<String>()
    private var savedKey: String { "favourites-" + (tv.device?.id ?? "") }
    private func score(_ id: String) -> Int { favourites.contains(id) ? 0 : 1 }
    private func toggle(_ id: String) {
        if favourites.contains(id) { favourites.remove(id) } else { favourites.insert(id) }
        DeviceStore.defaults.set(Array(favourites),forKey:savedKey)
    }
    var body: some View {
        ScrollView {
            VStack(spacing:14) {
                Picker("Show",selection:$mode) {
                    Text("Apps").tag(0)
                    Text("Channels").tag(1)
                }.pickerStyle(.segmented)
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search",text:$query).autocorrectionDisabled()
                    if !query.isEmpty { Button { query = "" } label:{ Image(systemName:"xmark.circle.fill") } }
                    Button { tv.refresh() } label:{ Image(systemName:"arrow.clockwise") }.accessibilityLabel("Refresh")
                }.padding(.horizontal,12).frame(height:44).background(Color(white:0.13),in:RoundedRectangle(cornerRadius:13))
                if tv.loading { ProgressView() }
                if mode == 0 { apps } else { channels }
            }.padding(16).frame(maxWidth:720).frame(maxWidth:.infinity)
        }.scrollDismissesKeyboard(.interactively)
        .onAppear { favourites = Set(DeviceStore.defaults.stringArray(forKey:savedKey) ?? []) }
        .refreshable { tv.refresh() }
    }
    @ViewBuilder private var apps: some View {
        let items = tv.apps.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            .sorted { score($0.id) < score($1.id) }
        if items.isEmpty && !tv.loading {
            Text(tv.listError ?? (query.isEmpty ? "No app list available for this TV. Open Home on the remote to browse your TV’s apps." : "No matching apps."))
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.vertical,25)
        }
        LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12) {
            ForEach(items) { item in
                AppTile(app:item,favourite:favourites.contains(item.id),launch:{ tv.launch(item) },toggle:{ toggle(item.id) })
            }
        }
        if let brand = tv.device?.brand, [.androidTV,.fireTV].contains(brand) {
            Text("Suggested apps must be installed on the TV.").font(.footnote).foregroundStyle(.secondary)
            HStack {
                TextField(brand == .fireTV ? "App package" : "Package name or link",text:$custom)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                Button("Open") {
                    let path = custom.trimmingCharacters(in:.whitespaces)
                    let id = brand == .androidTV && !path.contains("://") ? "market://launch?id=\(path)" : path
                    tv.launch(TVApp(id:id,name:path))
                }.disabled(custom.isEmpty)
            }
        }
    }
    @ViewBuilder private var channels: some View {
        let items = tv.channels.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.number.contains(query) }
            .sorted { score("ch-" + $0.id) < score("ch-" + $1.id) }
        if tv.device?.brand.supports(.n1) == true {
            HStack {
                TextField("Channel number",text:$number).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                    .onChange(of:number) { _,v in number = String(v.filter { $0.isASCII && $0.isNumber }.prefix(6)) }
                Button("Tune") { tv.enterNumber(number); number = "" }.disabled(number.isEmpty)
            }
        }
        if items.isEmpty && !tv.loading { Text("No matching TV channels.").foregroundStyle(.secondary) }
        ForEach(items) { channel in
            let key = "ch-" + channel.id
            HStack {
                Button { tv.tune(channel) } label: {
                    HStack { Text(channel.number).monospacedDigit().foregroundStyle(.secondary); Text(channel.name); Spacer() }
                }.buttonStyle(.plain)
                Button { toggle(key) } label:{ Image(systemName:favourites.contains(key) ? "star.fill" : "star").frame(width:40,height:44) }
                    .accessibilityLabel("Toggle favourite channel")
            }
        }
    }
}

struct TypingView: View {
    @EnvironmentObject var tv: TVController
    @Environment(\.dismiss) private var dismiss
    @ViewState private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            VStack(spacing:16) {
                Text("Select a text field on the TV first.").font(.subheadline).foregroundStyle(.secondary)
                TextField("Type or paste here",text:$text).focused($focused).autocorrectionDisabled()
                    .textInputAutocapitalization(.never).textFieldStyle(.roundedBorder)
                    .onSubmit(send)
                HStack {
                    if tv.device?.brand != .fireTV {
                        Button("Delete on TV") { tv.backspace() }.disabled(!text.isEmpty)
                    }
                    Spacer()
                    Button("Send",action:send).buttonStyle(.borderedProminent).disabled(text.isEmpty)
                    Button("Enter") { if !text.isEmpty { send() }; tv.press(.ok) }.buttonStyle(.bordered)
                }
                if let message = tv.toast { Text(message).font(.caption).foregroundStyle(.secondary) }
                Spacer()
            }.padding().navigationTitle("Keyboard").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
        }.onAppear { focused = true }
    }
    private func send() {
        guard !text.isEmpty, tv.state == .connected else { return }
        tv.type(text)
        text = ""
    }
}

struct MoreControls: View {
    @EnvironmentObject var tv: TVController
    @Environment(\.dismiss) private var dismiss
    var numbers: Bool
    private let digits: [RemoteKey] = [.n1,.n2,.n3,.n4,.n5,.n6,.n7,.n8,.n9,.exit,.n0,.info]
    private let options: [RemoteKey] = [.input,.guide,.menu,.channelDown,.mute,.channelUp,.play,.pause,.ok]
    private let colours: [RemoteKey] = [.red,.green,.yellow,.blue]
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:22) {
                    if numbers { grid(digits); grid(options) } else { grid(options); grid(digits) }
                    if tv.device?.brand.supports(.red) == true {
                        HStack(spacing:12) {
                            ForEach(colours) { key in
                                Button { tv.press(key) } label:{
                                    Capsule().fill(colour(key)).frame(height:14).padding(10).frame(minHeight:44)
                                }.accessibilityLabel(key.title)
                            }
                        }
                    }
                    if let message = tv.toast { Text(message).font(.caption) }
                }.frame(maxWidth:440).padding(18)
            }.navigationTitle(numbers ? "Keypad" : "More controls").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
        }
    }
    private func colour(_ key: RemoteKey) -> Color {
        switch key { case .red:return .red;case .green:return .green;case .yellow:return .yellow;default:return .blue }
    }
    private func grid(_ keys: [RemoteKey]) -> some View {
        LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:3),spacing:10) {
            ForEach(keys) { key in
                let text = key.digit.map(String.init) ?? (key == .channelDown ? "CH −" : key == .channelUp ? "CH +" : key.title)
                Button { tv.press(key) } label: {
                    Text(text).font(.headline).frame(maxWidth:.infinity,minHeight:54).background(Palette.panel,in:RoundedRectangle(cornerRadius:14))
                }.buttonStyle(.plain).disabled(tv.device?.brand.supports(key) == false).accessibilityLabel(key.title)
            }
        }
    }
}
