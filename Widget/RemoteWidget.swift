import WidgetKit
import SwiftUI
import AppIntents

struct RemoteEntry: TimelineEntry {
    let date: Date
    let tvName: String?
}

struct RemoteProvider: TimelineProvider {
    func placeholder(in context: Context) -> RemoteEntry { RemoteEntry(date: .now, tvName: "Living Room TV") }

    func getSnapshot(in context: Context, completion: @escaping (RemoteEntry) -> Void) {
        completion(RemoteEntry(date: .now, tvName: DeviceStore.loadSelected()?.name ?? "Living Room TV"))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RemoteEntry>) -> Void) {
        let entry = RemoteEntry(date: .now, tvName: DeviceStore.loadSelected()?.name)
        completion(Timeline(entries: [entry], policy: .never))
    }
}

struct WidgetButton: View {
    let symbol: String
    let button: ShortcutButton
    var tint: Color = .primary

    var body: some View {
        Button(intent: PressButtonIntent(button: button)) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(tint)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct RemoteWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: RemoteEntry

    var body: some View {
        if entry.tvName == nil {
            VStack(spacing: 6) {
                Image(systemName: "tv").font(.title)
                Text("Open Remotely and add a TV").font(.caption).multilineTextAlignment(.center)
            }
        } else if family == .systemSmall {
            small
        } else {
            medium
        }
    }

    private var small: some View {
        VStack(spacing: 6) {
            Text(entry.tvName ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 6) {
                WidgetButton(symbol: "power", button: .power, tint: .red)
                WidgetButton(symbol: "speaker.slash.fill", button: .mute)
            }
            HStack(spacing: 6) {
                WidgetButton(symbol: "speaker.minus.fill", button: .volumeDown)
                WidgetButton(symbol: "speaker.plus.fill", button: .volumeUp)
            }
        }
    }

    private var medium: some View {
        VStack(spacing: 6) {
            Text(entry.tvName ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 6) {
                WidgetButton(symbol: "power", button: .power, tint: .red)
                WidgetButton(symbol: "arrow.uturn.backward", button: .back)
                WidgetButton(symbol: "chevron.up", button: .up)
                WidgetButton(symbol: "house.fill", button: .home)
                WidgetButton(symbol: "speaker.plus.fill", button: .volumeUp)
            }
            HStack(spacing: 6) {
                WidgetButton(symbol: "speaker.slash.fill", button: .mute)
                WidgetButton(symbol: "chevron.left", button: .left)
                WidgetButton(symbol: "circle.fill", button: .ok)
                WidgetButton(symbol: "chevron.right", button: .right)
                WidgetButton(symbol: "speaker.minus.fill", button: .volumeDown)
            }
            HStack(spacing: 6) {
                WidgetButton(symbol: "playpause.fill", button: .play)
                WidgetButton(symbol: "arrow.down.to.line", button: .channelDown)
                WidgetButton(symbol: "chevron.down", button: .down)
                WidgetButton(symbol: "list.bullet", button: .menu)
                WidgetButton(symbol: "arrow.up.to.line", button: .channelUp)
            }
        }
    }
}

struct RemoteWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RemoteWidget", provider: RemoteProvider()) { entry in
            RemoteWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("TV Remote")
        .description("Power, volume and navigation buttons for your selected TV.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct RemoteWidgetBundle: WidgetBundle {
    var body: some Widget { RemoteWidget() }
}
