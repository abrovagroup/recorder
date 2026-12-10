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

    let library: Library
    let recorder: Recorder
    let player: Player
    let sync: Sync

    init() {
        let library = Library(directory: Library.defaultDirectory())
        self.library = library
        recorder = Recorder(library: library)
        player = Player()
        sync = Sync(library: library, config: AppConfig.load())
        recorder.onSaved = { [weak self] _ in self?.sync.kick() }
        sync.startMonitoring()
    }

    func becameActive() {
        sync.resume()
    }

    func enteredBackground() {
        scheduleRefresh()
    }

    /// Velké tlačítko. Před nahráváním se zastaví přehrávání (mikrofon a reproduktor si jinak překáží).
    func toggleRecording() {
        if recorder.state != .recording { player.stop() }
        recorder.toggle()
    }

    func delete(_ recording: Recording) {
        if player.currentID == recording.id { player.stop() }
        library.delete(recording.id)
    }

    /// Když něco čeká na nahrání, požádá systém, aby aplikaci časem probudil na pozadí.
    func scheduleRefresh() {
        #if os(iOS)
        guard !library.pending.isEmpty else { return }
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
