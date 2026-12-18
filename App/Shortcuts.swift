import AppIntents

/// Phrases for Siri: "Hey Siri, mute the TV in Remotely".
struct RemotelyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PressButtonIntent(button: .power),
            phrases: ["Turn the TV on or off with \(.applicationName)", "Toggle TV power in \(.applicationName)"],
            shortTitle: "TV Power",
            systemImageName: "power"
        )
        AppShortcut(
            intent: PressButtonIntent(button: .mute),
            phrases: ["Mute the TV with \(.applicationName)", "Unmute the TV with \(.applicationName)"],
            shortTitle: "Mute TV",
            systemImageName: "speaker.slash"
        )
        AppShortcut(
            intent: PressButtonIntent(button: .volumeUp),
            phrases: ["Turn the TV up with \(.applicationName)"],
            shortTitle: "Volume Up",
            systemImageName: "speaker.plus"
        )
        AppShortcut(
            intent: PressButtonIntent(button: .volumeDown),
            phrases: ["Turn the TV down with \(.applicationName)"],
            shortTitle: "Volume Down",
            systemImageName: "speaker.minus"
        )
        AppShortcut(
            intent: PressButtonIntent(button: .pause),
            phrases: ["Pause the TV with \(.applicationName)"],
            shortTitle: "Pause",
            systemImageName: "pause"
        )
    }
}
