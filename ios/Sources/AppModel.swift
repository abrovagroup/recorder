import Foundation
import Observation
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

/// Všechno, co aplikace drží: nahrávky v telefonu, nahrávání, přehrávání a odesílání na Mac.
@MainActor
@Observable
final class AppModel {
    static let refreshTaskID = "com.abrovagroup.recorder.sync"
    /// Jedna instance pro okno aplikace i pro zkratky (Akční tlačítko, Siri).
    static let shared = AppModel()

    let library: Library
    let recorder: Recorder
    let player: Player
    let sync: Sync

    private init() {
        let library = Library(directory: Library.defaultDirectory())
        self.library = library
        recorder = Recorder(library: library)
        player = Player()
        sync = Sync(library: library, config: AppConfig.load())
        recorder.onSaved = { [weak self] _ in self?.sync.kick() }
        sync.isBusy = { [weak recorder] id in recorder?.appendingTo == id }
        sync.startMonitoring()
    }

    private var polling: Task<Void, Never>?

    /// V popředí se každou minutu podívá na Mac, jestli druhý telefon nepřidal něco nového.
    func becameActive() {
        sync.resume()
        polling?.cancel()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.sync.kick()
            }
        }
    }

    func enteredBackground() {
        polling?.cancel()
        polling = nil
        scheduleRefresh()
    }

    /// Velké tlačítko. Před nahráváním se zastaví přehrávání (mikrofon a reproduktor si jinak překáží).
    func toggleRecording() {
        if recorder.state != .recording { player.stop() }
        recorder.toggle()
    }

    /// Zkratka „Nahrát nápad“: začne nahrávat, nebo pokračuje v pozastavené nahrávce.
    func recordFromShortcut() async {
        player.stop()
        switch recorder.state {
        case .idle: await recorder.start()
        case .paused: await recorder.resume()
        case .recording, .saving: break
        }
    }

    func append(to recording: Recording) {
        guard recorder.state == .idle else { return }
        player.stop()
        Task { await recorder.startAppending(to: recording) }
    }

    func rename(_ recording: Recording, to title: String) {
        library.rename(recording.id, to: title)
        sync.kick()
    }

    func toggleMark(_ recording: Recording, _ mark: Mark) {
        library.toggleMark(recording.id, mark)
        sync.kick()
    }

    /// Poznámky se ukládají průběžně při psaní; na Mac se pošlou, až psaní skončí (`send`).
    func setNotes(_ id: UUID, _ notes: String, send: Bool) {
        library.setNotes(id, notes)
        if send { sync.kick() }
    }

    func delete(_ recording: Recording) {
        if player.currentID == recording.id { player.stop() }
        library.delete(recording.id)
        sync.kick()
    }

    /// Požádá systém, aby aplikaci časem probudil na pozadí: poslat, co čeká, a stáhnout novinky z druhého telefonu.
    func scheduleRefresh() {
        #if os(iOS)
        let request = BGAppRefreshTaskRequest(identifier: AppModel.refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    /// Probuzení na pozadí: poslat, co čeká, a případně si říct o další.
    func backgroundRefresh() async {
        await sync.run()
        scheduleRefresh()
    }
}
