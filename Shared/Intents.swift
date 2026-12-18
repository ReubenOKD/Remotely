import AppIntents
import Foundation

/// The buttons offered in Shortcuts and on the widget.
enum ShortcutButton: String, AppEnum {
    case power, volumeUp, volumeDown, mute, home, back, ok, up, down, left, right
    case play, pause, channelUp, channelDown, menu, input

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "TV Button" }

    static var caseDisplayRepresentations: [ShortcutButton: DisplayRepresentation] {
        [
            .power: "Power",
            .volumeUp: "Volume Up",
            .volumeDown: "Volume Down",
            .mute: "Mute",
            .home: "Home",
            .back: "Back",
            .ok: "OK",
            .up: "Up",
            .down: "Down",
            .left: "Left",
            .right: "Right",
            .play: "Play",
            .pause: "Pause",
            .channelUp: "Channel Up",
            .channelDown: "Channel Down",
            .menu: "Menu",
            .input: "Input"
        ]
    }

    var key: RemoteKey { RemoteKey(rawValue: rawValue) ?? .ok }
}

struct PressButtonIntent: AppIntent {
    static var title: LocalizedStringResource = "Press TV Button"
    static var description = IntentDescription("Presses a button on your selected TV remote.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Button")
    var button: ShortcutButton

    init() { button = .ok }
    init(button: ShortcutButton) { self.button = button }

    static var parameterSummary: some ParameterSummary {
        Summary("Press \(\.$button) on the TV")
    }

    func perform() async throws -> some IntentResult {
        try await QuickSend.press(button.key)
        return .result()
    }
}

struct OpenTVAppIntent: AppIntent {
    static var title: LocalizedStringResource = "Open TV App"
    static var description = IntentDescription("Opens an app on your TV by name, like Netflix or YouTube.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "App name")
    var appName: String

    init() { appName = "" }
    init(appName: String) { self.appName = appName }

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$appName) on the TV")
    }

    func perform() async throws -> some IntentResult {
        try await QuickSend.launch(appNamed: appName)
        return .result()
    }
}
