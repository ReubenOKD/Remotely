import SwiftUI
import UIKit

/// Fires on touch-down, and keeps firing while held if `repeats` is on (volume, arrows, channels).
struct PressRepeat: ViewModifier {
    let repeats: Bool
    let action: () -> Void
    @State private var pressed = false
    @State private var task: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed ? 0.92 : 1)
            .opacity(pressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.1), value: pressed)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        action()
                        if repeats {
                            task = Task {
                                try? await Task.sleep(nanoseconds: 450_000_000)
                                while !Task.isCancelled {
                                    action()
                                    try? await Task.sleep(nanoseconds: 120_000_000)
                                }
                            }
                        }
                    }
                    .onEnded { _ in
                        pressed = false
                        task?.cancel()
                        task = nil
                    }
            )
    }
}

extension View {
    func onPress(repeats: Bool = false, _ action: @escaping () -> Void) -> some View {
        modifier(PressRepeat(repeats: repeats, action: action))
    }
}

struct KeyButton: View {
    @EnvironmentObject var tv: TVController
    let key: RemoteKey
    var symbol: String? = nil
    var label: String? = nil
    var tint: Color = .primary
    var repeats = false
    var size: CGFloat = 56

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol).font(.title3.weight(.semibold))
            } else {
                Text(label ?? key.title).font(.callout.weight(.semibold))
            }
        }
        .foregroundStyle(tint)
        .frame(width: size, height: size)
        .background(.quaternary, in: Circle())
        .contentShape(Circle())
        .onPress(repeats: repeats) { tv.press(key) }
        .accessibilityLabel(key.title)
        .accessibilityAddTraits(.isButton)
    }
}

struct Rocker: View {
    @EnvironmentObject var tv: TVController
    let up: RemoteKey
    let down: RemoteKey
    let title: String
    let upSymbol: String
    let downSymbol: String

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: upSymbol).frame(width: 64, height: 60)
                .contentShape(Rectangle())
                .onPress(repeats: true) { tv.press(up) }
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Image(systemName: downSymbol).frame(width: 64, height: 60)
                .contentShape(Rectangle())
                .onPress(repeats: true) { tv.press(down) }
        }
        .font(.title3.weight(.semibold))
        .background(.quaternary, in: Capsule())
    }
}

struct DPad: View {
    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            VStack {
                KeyButton(key: .up, symbol: "chevron.up", repeats: true, size: 64).opacity(0.9)
                Spacer()
                KeyButton(key: .down, symbol: "chevron.down", repeats: true, size: 64).opacity(0.9)
            }.padding(10)
            HStack {
                KeyButton(key: .left, symbol: "chevron.left", repeats: true, size: 64).opacity(0.9)
                Spacer()
                KeyButton(key: .right, symbol: "chevron.right", repeats: true, size: 64).opacity(0.9)
            }.padding(10)
            KeyButton(key: .ok, label: "OK", tint: .white, size: 88)
                .background(Circle().fill(.tint))
        }
        .frame(width: 260, height: 260)
    }
}

struct RemoteView: View {
    @EnvironmentObject var tv: TVController
    @Binding var showKeyboard: Bool
    @Binding var showNumbers: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                HStack {
                    KeyButton(key: .power, symbol: "power", tint: .red)
                    Spacer()
                    KeyButton(key: .input, symbol: "rectangle.on.rectangle")
                    KeyButton(key: .guide, symbol: "list.bullet.rectangle")
                    Button { showKeyboard = true } label: {
                        Image(systemName: "keyboard").font(.title3.weight(.semibold))
                            .frame(width: 56, height: 56)
                            .background(.quaternary, in: Circle())
                    }
                    .buttonStyle(.plain)
                    Button { showNumbers = true } label: {
                        Image(systemName: "number").font(.title3.weight(.semibold))
                            .frame(width: 56, height: 56)
                            .background(.quaternary, in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                DPad()

                HStack(spacing: 28) {
                    KeyButton(key: .back, symbol: "arrow.uturn.backward")
                    KeyButton(key: .home, symbol: "house.fill")
                    KeyButton(key: .menu, symbol: "line.3.horizontal")
                }

                HStack(spacing: 30) {
                    Rocker(up: .volumeUp, down: .volumeDown, title: "VOL", upSymbol: "plus", downSymbol: "minus")
                    KeyButton(key: .mute, symbol: "speaker.slash.fill")
                    Rocker(up: .channelUp, down: .channelDown, title: "CH", upSymbol: "chevron.up", downSymbol: "chevron.down")
                }

                HStack(spacing: 22) {
                    KeyButton(key: .rewind, symbol: "backward.fill", size: 52)
                    KeyButton(key: .play, symbol: "play.fill", size: 52)
                    KeyButton(key: .pause, symbol: "pause.fill", size: 52)
                    KeyButton(key: .fastForward, symbol: "forward.fill", size: 52)
                }
            }
            .padding()
        }
    }
}

struct NumberPadView: View {
    @EnvironmentObject var tv: TVController
    private let rows: [[RemoteKey]] = [[.n1, .n2, .n3], [.n4, .n5, .n6], [.n7, .n8, .n9]]

    var body: some View {
        VStack(spacing: 14) {
            ForEach(rows, id: \.first) { row in
                HStack(spacing: 14) {
                    ForEach(row) { key in
                        KeyButton(key: key, label: String(key.digit ?? "0"), size: 60)
                    }
                }
            }
            HStack(spacing: 14) {
                KeyButton(key: .exit, label: "Exit", size: 60)
                KeyButton(key: .n0, label: "0", size: 60)
                KeyButton(key: .info, label: "Info", size: 60)
            }
            HStack(spacing: 14) {
                KeyButton(key: .red, label: "", tint: .red, size: 44).overlay(Circle().fill(.red).padding(14))
                KeyButton(key: .green, label: "", size: 44).overlay(Circle().fill(.green).padding(14))
                KeyButton(key: .yellow, label: "", size: 44).overlay(Circle().fill(.yellow).padding(14))
                KeyButton(key: .blue, label: "", size: 44).overlay(Circle().fill(.blue).padding(14))
            }
        }
        .padding()
    }
}

struct TypingView: View {
    @EnvironmentObject var tv: TVController
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 16) {
            Text("Select a search box on your TV, then type here.")
                .font(.footnote).foregroundStyle(.secondary)
            TextField("Type to your TV", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onChange(of: text) { old, new in
                    if new.hasPrefix(old) {
                        let added = String(new.dropFirst(old.count))
                        if !added.isEmpty { tv.type(added) }
                    } else if old.hasPrefix(new) {
                        tv.backspace(old.count - new.count)
                    } else {
                        tv.backspace(old.count)
                        tv.type(new)
                    }
                }
            HStack {
                Button("Backspace") { tv.backspace() }
                Spacer()
                Button("Enter / Search") { tv.press(.ok) }.buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .onAppear { focused = true }
    }
}
