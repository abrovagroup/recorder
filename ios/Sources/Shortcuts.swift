import AppIntents

/// „Nahrát nápad“ pro Akční tlačítko, Zkratky a Siri: otevře Recorder a rovnou nahrává.
struct RecordIdeaIntent: AppIntent {
    static let title: LocalizedStringResource = "Nahrát nápad"
    static let description = IntentDescription("Otevře Recorder a začne nahrávat. Pozastavenou nahrávku rozjede.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        await AppModel.shared.recordFromShortcut()
        return .result()
    }
}

struct RecorderShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RecordIdeaIntent(),
            phrases: [
                "Nahraj nápad v \(.applicationName)",
                "Nový nápad v \(.applicationName)",
                "\(.applicationName) nahrávej",
            ],
            shortTitle: "Nahrát nápad",
            systemImageName: "record.circle"
        )
    }
}
