import SwiftUI
#if os(iOS)
import UIKit
#endif

enum Palette {
    static let canvas = Color(white:0.068)
    static let tile = Color(white:0.20)
    static let violet = Color(red:0.42,green:0.18,blue:0.59)
    static let highlight = Color(red:0.77,green:0.56,blue:1)
    static let plum = Color(red:0.29,green:0.10,blue:0.43)
    static let panel = LinearGradient(colors:[Color(white:0.23),Color(white:0.18)],startPoint:.top,endPoint:.bottom)
    static let cross = LinearGradient(colors:[Color(red:0.48,green:0.22,blue:0.66),violet],startPoint:.topLeading,endPoint:.bottomTrailing)
}

enum Panel: String, Identifiable { case devices, keyboard, more, cast, pairing, number, preferences
    var id: String { rawValue }
}
enum RemoteTab: String, CaseIterable, Identifiable {
    case remote = "Remote", apps = "Apps", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self { case .remote: return "av.remote.fill"; case .apps: return "square.grid.3x3.fill"; case .settings: return "gearshape.fill" }
    }
}

struct RemoteHeader: View {
    var tab: RemoteTab
    var status: TVController.State
    var title: String?
    var power: () -> Void
    var connect: () -> Void
    var settings: () -> Void
    var body: some View {
        ZStack {
            Button(action:connect) {
                VStack(spacing:2) {
                    Text(tab.rawValue).font(.system(size:17,weight:.semibold))
                    if let title {
                        HStack(spacing:5) {
                            Circle().fill(indicator).frame(width:6,height:6)
                            Text(title).lineLimit(1).font(.system(size:11,weight:.medium))
                        }.foregroundStyle(.white.opacity(0.9))
                    }
                }.frame(maxWidth:210)
            }.accessibilityLabel(title.map { "TV \($0), change TV" } ?? "Connect to TV")
            HStack {
                if tab == .remote {
                    Button(action:power) { Image(systemName:"power").frame(width:52,height:50) }.accessibilityLabel("Power")
                } else if tab == .settings {
                    Button(action:settings) { Image(systemName:"slider.horizontal.3").frame(width:52,height:50) }.accessibilityLabel("Preferences")
                }
                Spacer()
                Button(action:connect) {
                    Image(systemName:"airplayvideo").frame(width:52,height:50)
                }.accessibilityLabel("Choose TV")
            }.font(.system(size:21,weight:.medium)).padding(.horizontal,6)
        }
        .buttonStyle(.plain).foregroundStyle(.white).frame(height:54)
        .background(Palette.violet.ignoresSafeArea(edges:.top))
    }
    var indicator: Color {
        switch status { case .connected:return .mint; case .connecting:return .yellow; case .failed:return .orange; case .idle:return .gray }
    }
}

struct RemoteBar: View {
    @Binding var tab: RemoteTab
    var body: some View {
        HStack(spacing:0) {
            ForEach(RemoteTab.allCases) { item in
                Button { tab = item } label: {
                    VStack(spacing:5) {
                        Image(systemName:item.icon).font(.system(size:21,weight:.medium)).frame(height:23)
                        Text(item.rawValue).font(.system(size:11,weight:.medium))
                    }
                    .foregroundStyle(tab == item ? .white : Color(white:0.53))
                    .frame(maxWidth:.infinity).frame(height:58).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
        .background(Color.black.ignoresSafeArea(edges:.bottom))
    }
}

/// Buttons activate once on tap. Only a held repeatable control starts a timer.
/// Cancellation, backgrounding, and view removal always release a held key.
struct RemoteButton: View {
    var name: String
    var icon: String?
    var repeats = false
    var face = true
    var enabled = true
    var action: () -> Void
    @GestureState private var touching = false
    @ViewState private var repeating: Task<Void,Never>?
    @ViewState private var held = false
    @Environment(\.scenePhase) private var phase
    @AppStorage("feedback") private var feedback = true

    private func fire() {
        guard enabled else { return }
        #if os(iOS)
        if feedback { UIImpactFeedbackGenerator(style:.light).impactOccurred() }
        #endif
        action()
    }
    private func end() { repeating?.cancel(); repeating = nil; held = false }
    var body: some View {
        Group {
            if let icon { Image(systemName:icon).font(.system(size:20,weight:.semibold)) }
            else { Text(name).font(.system(size:16,weight:.semibold)).minimumScaleFactor(0.68).lineLimit(1) }
        }
        .foregroundStyle(.white)
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background {
            if face {
                RoundedRectangle(cornerRadius:15,style:.continuous)
                    .fill(Palette.panel)
                    .overlay(RoundedRectangle(cornerRadius:15,style:.continuous).strokeBorder(.white.opacity(0.045)))
                    .shadow(color:.black.opacity(0.2),radius:1,y:2)
            }
        }
        .opacity(enabled ? 1 : 0.29)
        .contentShape(Rectangle())
        .scaleEffect(touching ? 0.93 : 1)
        .brightness(touching ? 0.13 : 0)
        .animation(.easeOut(duration:0.09),value:touching)
        .gesture(DragGesture(minimumDistance:0).updating($touching) { _, state, _ in state = true }
            .onChanged { value in
                guard !held, enabled else { return }
                held = true
                if repeats {
                    fire()
                    repeating = Task { @MainActor in
                        do {
                            try await Task.sleep(nanoseconds:420_000_000)
                            while !Task.isCancelled && held {
                                action()
                                try await Task.sleep(nanoseconds:145_000_000)
                            }
                        } catch {}
                    }
                }
            }
            .onEnded { value in
                if !repeats && abs(value.translation.width) < 26 && abs(value.translation.height) < 26 { fire() }
                end()
            })
        .onChange(of:touching) { _, active in if !active { end() } }
        .onChange(of:phase) { _, state in if state != .active { end() } }
        .onDisappear { end() }
        .allowsHitTesting(enabled)
        .accessibilityElement(children:.ignore).accessibilityLabel(name)
        .accessibilityAddTraits(.isButton).accessibilityAction { fire() }.accessibilityHidden(!enabled)
    }
}

struct DirectionPad: View {
    @EnvironmentObject var tv: TVController
    let side: CGFloat
    var body: some View {
        let u = side / 3
        let box = RoundedRectangle(cornerRadius:u * 0.21,style:.continuous)
        ZStack {
            Palette.cross.mask {
                ZStack { box.frame(width:u); box.frame(height:u) }
            }.shadow(color:.black.opacity(0.32),radius:3,y:3)
            direction(.up,"chevron.up",0,-u,u)
            direction(.left,"chevron.left",-u,0,u)
            direction(.right,"chevron.right",u,0,u)
            direction(.down,"chevron.down",0,u,u)
            RemoteButton(name:"OK",face:false) { tv.press(.ok) }
                .frame(width:u-2,height:u-2)
                .background(Circle().fill(Palette.violet
                    .shadow(.inner(color:.black.opacity(0.27),radius:3,y:2))))
                .overlay(Circle().stroke(Palette.plum,lineWidth:2).allowsHitTesting(false))
        }.frame(width:side,height:side)
    }
    private func direction(_ key: RemoteKey, _ icon: String, _ x: CGFloat, _ y: CGFloat, _ unit: CGFloat) -> some View {
        RemoteButton(name:key.title,icon:icon,repeats:true,face:false) { tv.press(key) }
            .frame(width:unit,height:unit).offset(x:x,y:y)
    }
}

struct RemoteView: View {
    @EnvironmentObject var tv: TVController
    @Binding var panel: Panel?
    @Binding var touch: Bool
    var search: () -> Void
    private func available(_ key: RemoteKey) -> Bool { tv.device?.brand.supports(key) ?? true }
    private func key(_ key: RemoteKey, _ icon: String, hold: Bool = false) -> some View {
        RemoteButton(name:key.title,icon:icon,repeats:hold,enabled:available(key)) { tv.press(key) }
    }
    var body: some View {
        GeometryReader { proxy in
            let w = min(395,proxy.size.width * 0.81)
            let h = max(456,proxy.size.height)
            let button = min(56,max(44,h * 0.085))
            let gap = max(8,min(16,h * 0.023))
            let side = min(min(w * 0.755,276),max(148,h - 4 * button - 2 * gap - 110))
            VStack(spacing:0) {
                Spacer(minLength:8)
                HStack(spacing:gap) {
                    key(.back,"arrow.left")
                    key(.menu,"asterisk")
                    key(.home,"house.fill")
                }.frame(height:button)
                Spacer(minLength:12)
                if tv.device?.brand == .renderer {
                    VStack(spacing:12) {
                        Image(systemName:"tv.and.mediabox").font(.system(size:46)).foregroundStyle(Palette.highlight)
                        Text("Media controls").font(.headline)
                        Button("Choose photo or video") { panel = .cast }.buttonStyle(.borderedProminent)
                    }.frame(height:side)
                } else if touch {
                    TouchpadView().frame(width:w,height:side)
                } else { DirectionPad(side:side) }
                Spacer(minLength:12)
                VStack(spacing:gap) {
                    HStack(spacing:gap) {
                        RemoteButton(name:"Instant replay or rewind",icon:"gobackward",enabled:available(.rewind)) { tv.replay() }
                        RemoteButton(name:"Keyboard",icon:"keyboard.fill",enabled:tv.device?.brand.keyboard ?? true) { panel = .keyboard }
                        RemoteButton(name:"Search",icon:"magnifyingglass",action:search)
                    }.frame(height:button)
                    HStack(spacing:gap) {
                        key(.rewind,"backward.fill")
                        RemoteButton(name:"Play or pause",icon:"playpause.fill") { tv.togglePlayback() }
                        key(.fastForward,"forward.fill")
                    }.frame(height:button)
                    HStack(spacing:gap) {
                        key(.mute,"speaker.slash.fill")
                        key(.volumeDown,"speaker.wave.1.fill",hold:true)
                        key(.volumeUp,"speaker.wave.3.fill",hold:true)
                    }.frame(height:button)
                }
                Spacer(minLength:5)
                HStack {
                    utility(touch ? "D-pad" : "Touchpad",touch ? "dpad" : "hand.point.up.left") { touch.toggle() }
                    utility("Numbers","number") { panel = .number }
                    utility("Cast","photo.on.rectangle") { panel = .cast }
                    utility("More controls","ellipsis.circle") { panel = .more }
                }.padding(.top,2)
                Spacer(minLength:2)
            }
            .frame(width:w,height:h)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
    private func utility(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action:action) { Image(systemName:icon).font(.system(size:18,weight:.medium))
            .frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(Color(white:0.7)).accessibilityLabel(title)
    }
}

struct TouchpadView: View {
    @EnvironmentObject var tv: TVController
    @ViewState private var last: CGSize = .zero
    @ViewState private var moved = false
    @AppStorage("sensitivity") private var sensitivity = 1.0
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius:26).fill(Palette.cross)
            VStack(spacing:12) {
                Image(systemName:"hand.point.up.left.fill").font(.largeTitle)
                Text(tv.supportsPointer ? "Slide to move · Tap to click" : "Swipe to move · Tap for OK").font(.footnote)
            }.foregroundStyle(.white.opacity(0.84)).allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:0).onChanged { value in
            let dx = value.translation.width - last.width, dy = value.translation.height - last.height
            if tv.supportsPointer {
                guard moved || abs(dx) + abs(dy) > 5 else { return }
                moved = true
                last = value.translation
                tv.move(dx:Int(dx * sensitivity * 2),dy:Int(dy * sensitivity * 2))
            } else if max(abs(dx),abs(dy)) > 32 / sensitivity {
                moved = true
                tv.press(abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up))
                last = value.translation
            }
        }.onEnded { value in
            if !moved && abs(value.translation.width) + abs(value.translation.height) < 12 { tv.click() }
            last = .zero
            moved = false
        })
        .accessibilityLabel("TV touchpad").accessibilityAction { tv.click() }
    }
}
