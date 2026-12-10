import AVFoundation
import Foundation
import Observation

/// AAC, mono, 44,1 kHz: zhruba 0,7 MB za minutu.
private let recordingSettings: [String: Any] = [
    AVFormatIDKey: kAudioFormatMPEG4AAC,
    AVSampleRateKey: 44_100.0,
    AVNumberOfChannelsKey: 1,
    AVEncoderBitRateKey: 96_000,
    AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
]

/// Rozpracovaná nahrávka. Leží ve vlastní složce, dokud se nedokončí, takže přežije i zavření aplikace.
struct ActiveRecording: Codable {
    struct Part: Codable {
        let file: String
        var duration: TimeInterval
    }

    let id: UUID
    let created: Date
    var parts: [Part]
    /// Donahrávání: nahrávka v knihovně, ke které se úseky připojí, a její délka na začátku.
    var appendTo: UUID? = nil
    var baseDuration: TimeInterval? = nil

    /// Celková délka včetně původní nahrávky při donahrávání.
    var duration: TimeInterval { (baseDuration ?? 0) + parts.reduce(0) { $0 + $1.duration } }
}

/// Nahrávání s pauzami. Každý úsek mezi pauzami je samostatný soubor; pauza ho uzavře,
/// takže po pauze je všechno bezpečně uložené. Po dokončení se úseky složí do jedné nahrávky.
@MainActor
@Observable
final class Recorder {
    enum State: Equatable {
        case idle
        case recording
        case paused
        case saving
    }

    static let levelCount = 72

    private(set) var state: State = .idle
    private(set) var elapsed: TimeInterval = 0
    /// Hlasitost (0…1) po dvacetinách sekundy, nejnovější na konci.
    private(set) var levels: [Float] = []
    /// Krátká zpráva pro uživatele (přerušení, chyba).
    var notice: String?
    var microphoneDenied = false
    var onSaved: ((Recording) -> Void)?

    private let root: URL
    private let library: Library
    private var current: ActiveRecording?
    private var recorder: AVAudioRecorder?
    private var meter: Timer?
    private var observers: [NSObjectProtocol] = []
    private var restoreTask: Task<Void, Never>?

    init(library: Library, root: URL = Recorder.defaultRoot()) {
        self.library = library
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        observeAudioSession()
        restoreTask = Task { await self.restore() }
    }

    nonisolated static func defaultRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Active", isDirectory: true)
    }

    private func folder(for recording: ActiveRecording) -> URL {
        root.appendingPathComponent(recording.id.uuidString, isDirectory: true)
    }

    var isActive: Bool { state != .idle }
    /// Nahrávka, ke které se právě donahrává.
    var appendingTo: UUID? { current?.appendTo }

    // MARK: - Ovládání

    /// Velké tlačítko: začít, pozastavit, pokračovat.
    func toggle() {
        switch state {
        case .idle: Task { await start() }
        case .recording: pause()
        case .paused: Task { await resume() }
        case .saving: break
        }
    }

    func start() async {
        await begin(ActiveRecording(id: UUID(), created: Date(), parts: []))
    }

    /// Donahrát k uložené nahrávce: nové úseky se po uložení připojí na její konec.
    func startAppending(to saved: Recording) async {
        await begin(ActiveRecording(id: UUID(), created: Date(), parts: [], appendTo: saved.id, baseDuration: saved.duration))
    }

    private func begin(_ recording: ActiveRecording) async {
        await restoreTask?.value
        guard state == .idle else { return }
        guard await microphoneAllowed() else {
            microphoneDenied = true
            return
        }
        do {
            try FileManager.default.createDirectory(at: folder(for: recording), withIntermediateDirectories: true)
        } catch {
            notice = "Nahrávku nejde založit: \(error.localizedDescription)"
            return
        }
        current = recording
        levels = []
        elapsed = recording.duration
        saveState()
        if !beginPart() {
            removeFiles()
            current = nil
            state = .idle
        }
    }

    func resume() async {
        guard state == .paused else { return }
        guard await microphoneAllowed() else {
            microphoneDenied = true
            return
        }
        _ = beginPart()
    }

    func pause() {
        guard state == .recording else { return }
        endPart()
        state = .paused
    }

    /// Ukončí nahrávání a uloží nahrávku do knihovny.
    func finish() async {
        guard state == .recording || state == .paused, let recording = current else { return }
        endPart()
        state = .saving
        notice = nil
        do {
            let saved = try await save(recording)
            current = nil
            reset()
            onSaved?(saved)
        } catch AudioMergeError.nothingToSave {
            removeFiles()
            current = nil
            reset()
            notice = "Nahrávka byla prázdná, nic se neuložilo."
        } catch {
            state = .paused
            notice = "Nahrávku se nepodařilo uložit (\(error.localizedDescription)). Zůstala v telefonu, zkus Uložit znovu."
        }
    }

    /// Zahodí rozpracovanou nahrávku.
    func discard() {
        guard state == .recording || state == .paused else { return }
        recorder?.stop()
        recorder = nil
        stopMeter()
        removeFiles()
        current = nil
        notice = nil
        reset()
    }

    private func reset() {
        state = .idle
        elapsed = 0
        levels = []
        deactivateAudioSession()
    }

    // MARK: - Úseky

    private func beginPart() -> Bool {
        guard var recording = current else { return false }
        do {
            try activateAudioSession()
        } catch {
            notice = "Mikrofon nejde zapnout: \(error.localizedDescription)"
            return false
        }
        // Jméno podle času, aby se nikdy nepotkalo s úsekem, který zbyl po pádu.
        let name = "\(Int64(Date().timeIntervalSince1970 * 1000)).m4a"
        let url = folder(for: recording).appendingPathComponent(name)
        do {
            let recorder = try AVAudioRecorder(url: url, settings: recordingSettings)
            recorder.isMeteringEnabled = true
            guard recorder.prepareToRecord(), recorder.record() else {
                try? FileManager.default.removeItem(at: url)
                notice = "Nahrávání nejde spustit. Nepoužívá mikrofon jiná aplikace?"
                return false
            }
            self.recorder = recorder
        } catch {
            notice = "Nahrávání nejde spustit: \(error.localizedDescription)"
            return false
        }
        recording.parts.append(.init(file: name, duration: 0))
        current = recording
        saveState()
        notice = nil
        state = .recording
        startMeter()
        return true
    }

    /// Zastaví a uzavře právě nahrávaný úsek.
    private func endPart() {
        guard let recorder else { return }
        let duration = recorder.currentTime
        recorder.stop()
        self.recorder = nil
        stopMeter()
        if var recording = current, !recording.parts.isEmpty {
            recording.parts[recording.parts.count - 1].duration = duration
            current = recording
            saveState()
        }
        elapsed = current?.duration ?? 0
    }

    private func save(_ recording: ActiveRecording) async throws -> Recording {
        if let target = recording.appendTo, library.recording(target) != nil {
            return try await append(recording, to: target)
        }
        let dir = folder(for: recording)
        let parts = recording.parts.map { dir.appendingPathComponent($0.file) }
        let output = library.audioURL(for: recording.id)
        try? FileManager.default.removeItem(at: output)
        do {
            let duration = try await AudioMerge.merge(parts, into: output)
            let hash = try await Task.detached(priority: .userInitiated) { try FileHash.sha256(of: output) }.value
            let saved = Recording(id: recording.id, created: recording.created, duration: duration,
                                  size: hash.size, sha256: hash.hex)
            try library.add(saved)
            try? FileManager.default.removeItem(at: dir)
            return saved
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    /// Složí původní nahrávku s novými úseky vedle ní a teprve pak ji nahradí. Když se cokoli pokazí,
    /// původní nahrávka zůstane, jak byla.
    private func append(_ recording: ActiveRecording, to target: UUID) async throws -> Recording {
        let dir = folder(for: recording)
        let parts = recording.parts.map { dir.appendingPathComponent($0.file) }
        guard !parts.isEmpty else { throw AudioMergeError.nothingToSave }
        let output = dir.appendingPathComponent("merged.m4a")
        try? FileManager.default.removeItem(at: output)
        let duration = try await AudioMerge.merge([library.audioURL(for: target)] + parts, into: output)
        let hash = try await Task.detached(priority: .userInitiated) { try FileHash.sha256(of: output) }.value
        try library.replaceAudio(target, with: output, duration: duration, size: hash.size, sha256: hash.hex)
        try? FileManager.default.removeItem(at: dir)
        guard let saved = library.recording(target) else { throw CocoaError(.fileNoSuchFile) }
        return saved
    }

    private func removeFiles() {
        guard let recording = current else { return }
        try? FileManager.default.removeItem(at: folder(for: recording))
    }

    private func saveState() {
        guard let recording = current else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(recording).write(to: folder(for: recording).appendingPathComponent("state.json"), options: .atomic)
    }

    // MARK: - Obnova po zavření aplikace

    /// Rozpracovanou nahrávku z minula vrátí jako pozastavenou. Úseky rozepsané při pádu
    /// se přeměří, nečitelné se zahodí. Kdyby jich bylo víc, starší se rovnou uloží.
    private func restore() async {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var found: [ActiveRecording] = []
        for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("state.json")),
                  var recording = try? decoder.decode(ActiveRecording.self, from: data)
            else {
                try? fm.removeItem(at: dir)
                continue
            }
            var parts: [ActiveRecording.Part] = []
            for part in recording.parts {
                let url = dir.appendingPathComponent(part.file)
                guard fm.fileExists(atPath: url.path) else { continue }
                if let duration = await AudioMerge.duration(of: url) {
                    parts.append(.init(file: part.file, duration: duration))
                } else {
                    try? fm.removeItem(at: url)
                }
            }
            recording.parts = parts
            if parts.isEmpty {
                try? fm.removeItem(at: dir)
            } else {
                found.append(recording)
            }
        }
        found.sort { $0.created < $1.created }
        guard let newest = found.popLast() else { return }
        for older in found {
            if let saved = try? await save(older) { onSaved?(saved) }
        }
        guard state == .idle else { return }
        current = newest
        saveState()
        elapsed = newest.duration
        state = .paused
        if let target = newest.appendTo, library.recording(target) == nil {
            // Nahrávka, ke které se donahrávalo, mezitím zmizela: z úseků bude nová.
            current?.appendTo = nil
            current?.baseDuration = nil
            elapsed = current?.duration ?? 0
            saveState()
        }
        notice = "Nahrávka z minula je pozastavená. Můžeš pokračovat, nebo ji uložit."
    }

    // MARK: - Hlasitost a čas

    private func startMeter() {
        meter?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meter = timer
    }

    private func stopMeter() {
        meter?.invalidate()
        meter = nil
    }

    private func tick() {
        guard let recorder else { return }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)
        let level = max(0, min(1, (power + 50) / 50))
        levels.append(level)
        if levels.count > Recorder.levelCount { levels.removeFirst(levels.count - Recorder.levelCount) }
        elapsed = (current?.duration ?? 0) + recorder.currentTime
    }

    // MARK: - Zvuk v systému

    private func microphoneAllowed() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    private func activateAudioSession() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true)
        #endif
    }

    private func deactivateAudioSession() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    /// Hovor, budík nebo jiná aplikace vezme mikrofon: úsek se uzavře a nahrávka zůstane pozastavená.
    private func observeAudioSession() {
        #if os(iOS)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began
            else { return }
            MainActor.assumeIsolated { self?.interrupted() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.interrupted() }
        })
        #endif
    }

    private func interrupted() {
        guard state == .recording else { return }
        endPart()
        state = .paused
        notice = "Nahrávání přerušil hovor nebo jiná aplikace. Klepni a pokračuj."
    }
}
