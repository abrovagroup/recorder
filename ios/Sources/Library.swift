import CryptoKit
import Foundation
import Observation

/// Značka nahrávky. Pořadí tady je pořadí v aplikaci.
enum Mark: String, Codable, CaseIterable, Identifiable, Sendable {
    case star, dollar, idea, computer, robot, red, yellow, green, blue, purple

    var id: String { rawValue }

    var name: String {
        switch self {
        case .star: return "Hvězdička"
        case .dollar: return "Peníze"
        case .idea: return "Nápad"
        case .computer: return "Počítač"
        case .robot: return "Robot"
        case .red: return "Červená"
        case .yellow: return "Žlutá"
        case .green: return "Zelená"
        case .blue: return "Modrá"
        case .purple: return "Fialová"
        }
    }

    /// Značky v pořadí aplikace, bez opakování a neznámých (z novější verze).
    static func ordered(_ raw: [String]) -> [Mark] {
        let set = Set(raw)
        return allCases.filter { set.contains($0.rawValue) }
    }
}

/// Co o nahrávce ví Mac kromě zvuku: název, poznámky a značky.
struct RecordingMeta: Codable, Hashable, Sendable {
    var title: String?
    var notes: String
    var marks: [String]
}

/// Jedna uložená nahrávka. Zvuk je `<id>.m4a`, popis `<id>.json` vedle něj.
struct Recording: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let created: Date
    var duration: TimeInterval
    var size: Int64
    var sha256: String
    var title: String?
    var marks: [Mark]
    var notes: String
    /// Kontrolní součet verze, kterou má Mac. Jiný než `sha256` = tahle verze na Mac ještě nedorazila
    /// (nová nahrávka, nebo donahraná).
    var uploadedSHA: String?
    /// Název, poznámky a značky, jak je má Mac. Nil = neví se (po donahrání), pošlou se znovu.
    var remoteMeta: RecordingMeta?
    /// Jméno souboru na Macu.
    var remoteName: String?
    var uploadedAt: Date?

    init(id: UUID, created: Date, duration: TimeInterval, size: Int64, sha256: String, title: String? = nil,
         marks: [Mark] = [], notes: String = "", uploadedSHA: String? = nil, remoteMeta: RecordingMeta? = nil,
         remoteName: String? = nil, uploadedAt: Date? = nil) {
        self.id = id
        self.created = created
        self.duration = duration
        self.size = size
        self.sha256 = sha256
        self.title = title
        self.marks = marks
        self.notes = notes
        self.uploadedSHA = uploadedSHA
        self.remoteMeta = remoteMeta
        self.remoteName = remoteName
        self.uploadedAt = uploadedAt
    }

    /// Klíče ze starších verzí aplikace.
    private enum LegacyKeys: String, CodingKey {
        case starred, remoteTitle
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        created = try c.decode(Date.self, forKey: .created)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        size = try c.decode(Int64.self, forKey: .size)
        sha256 = try c.decode(String.self, forKey: .sha256)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        if let raw = try? c.decodeIfPresent([String].self, forKey: .marks) {
            marks = Mark.ordered(raw)
        } else {
            marks = (try? legacy.decodeIfPresent(Bool.self, forKey: .starred)) == true ? [.star] : []
        }
        notes = (try? c.decodeIfPresent(String.self, forKey: .notes)) ?? ""
        remoteName = try c.decodeIfPresent(String.self, forKey: .remoteName)
        uploadedAt = try c.decodeIfPresent(Date.self, forKey: .uploadedAt)
        // Nahrávky z první verze aplikace znaly jen čas nahrání.
        uploadedSHA = try c.decodeIfPresent(String.self, forKey: .uploadedSHA) ?? (uploadedAt != nil ? sha256 : nil)
        if let meta = try? c.decodeIfPresent(RecordingMeta.self, forKey: .remoteMeta) {
            remoteMeta = meta
        } else if uploadedSHA != nil {
            // Dřívější verze posílaly na Mac jen název.
            remoteMeta = RecordingMeta(title: try? legacy.decodeIfPresent(String.self, forKey: .remoteTitle), notes: "", marks: [])
        } else {
            remoteMeta = nil
        }
    }

    var meta: RecordingMeta { RecordingMeta(title: title, notes: notes, marks: marks.map(\.rawValue)) }

    /// Tahle verze zvuku ještě není na Macu.
    var needsUpload: Bool { uploadedSHA != sha256 }
    /// Zvuk na Macu je, ale název, poznámky nebo značky jsou jiné.
    var needsMetaSync: Bool { !needsUpload && remoteMeta != meta }
    var needsSync: Bool { needsUpload || needsMetaSync }
    var isOnMac: Bool { !needsUpload }
}

extension String {
    /// Název bez mezer na krajích; prázdný = žádný.
    var cleanedTitle: String? {
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(120))
    }
}

/// Nahrávky uložené v telefonu.
@MainActor
@Observable
final class Library {
    let directory: URL
    private(set) var recordings: [Recording] = []
    /// Smazané v telefonu, o kterých to Mac ještě neví.
    private(set) var pendingDeletes: Set<UUID> = []
    /// Pořadové číslo poslední změny na Macu, kterou telefon zná (nil = ještě nic).
    private(set) var cursor: Int?

    private struct SyncState: Codable {
        var cursor: Int?
        var deletions: [UUID]
    }

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        reload()
        if let data = try? Data(contentsOf: stateURL), let state = try? JSONDecoder().decode(SyncState.self, from: data) {
            cursor = state.cursor
            pendingDeletes = Set(state.deletions)
        }
    }

    /// Stav synchronizace (bez přípony .json, ať se neplete s popisy nahrávek).
    private var stateURL: URL { directory.appendingPathComponent("sync-state") }

    private func saveState() {
        let state = SyncState(cursor: cursor, deletions: Array(pendingDeletes))
        try? JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
    }

    nonisolated static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Recordings", isDirectory: true)
    }

    func reload() {
        let fm = FileManager.default
        let decoder = Library.decoder
        var list: [Recording] = []
        for url in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let recording = try? decoder.decode(Recording.self, from: data),
                  fm.fileExists(atPath: audioURL(for: recording.id).path)
            else { continue }
            list.append(recording)
        }
        recordings = list.sorted { $0.created > $1.created }
    }

    func audioURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).m4a")
    }

    private func metaURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    /// Co je potřeba poslat na Mac, nejstarší první.
    var pending: [Recording] {
        recordings.filter(\.needsSync).sorted { $0.created < $1.created }
    }

    func recording(_ id: UUID) -> Recording? {
        recordings.first { $0.id == id }
    }

    /// Přidá nahrávku, jejíž zvuk už leží v `audioURL(for:)`.
    func add(_ recording: Recording) throws {
        try write(recording)
        recordings.removeAll { $0.id == recording.id }
        recordings.append(recording)
        recordings.sort { $0.created > $1.created }
    }

    /// Změní popis nahrávky a uloží ho. Vrací false, když nahrávka mezitím zmizela nebo zápis selhal.
    @discardableResult
    func update(_ id: UUID, _ change: (inout Recording) -> Void) -> Bool {
        guard let index = recordings.firstIndex(where: { $0.id == id }) else { return false }
        var recording = recordings[index]
        change(&recording)
        guard recording != recordings[index] else { return true }
        do {
            try write(recording)
            recordings[index] = recording
            return true
        } catch {
            return false
        }
    }

    func rename(_ id: UUID, to title: String) {
        update(id) { $0.title = title.cleanedTitle }
    }

    func toggleMark(_ id: UUID, _ mark: Mark) {
        update(id) { recording in
            var set = Set(recording.marks)
            if set.contains(mark) { set.remove(mark) } else { set.insert(mark) }
            recording.marks = Mark.allCases.filter(set.contains)
        }
    }

    func setNotes(_ id: UUID, _ notes: String) {
        update(id) { $0.notes = notes }
    }

    /// Mac potvrdil verzi `sha256` pod názvem `title`. Když se mezitím nahrávka změnila, zůstane čekat dál.
    /// U nové nahrávky má Mac jen název; u nahrazené si nechal dřívější poznámky a značky, ty se pošlou znovu.
    func markUploaded(_ id: UUID, sha256: String, title: String?, remoteName: String?, isNew: Bool) {
        update(id) {
            $0.uploadedSHA = sha256
            $0.remoteMeta = isNew ? RecordingMeta(title: title, notes: "", marks: []) : nil
            $0.remoteName = remoteName
            $0.uploadedAt = Date()
        }
    }

    func markMetaSynced(_ id: UUID, meta: RecordingMeta, remoteName: String?) {
        update(id) {
            $0.remoteMeta = meta
            $0.remoteName = remoteName
        }
    }

    /// Mac nahrávku nezná (třeba po přeinstalaci serveru): pošle se znovu celá.
    func forgetUpload(_ id: UUID) {
        update(id) { $0.uploadedSHA = nil }
    }

    /// Nahradí zvuk nahrávky (donahrání). `newAudio` se přesune na místo původního souboru.
    func replaceAudio(_ id: UUID, with newAudio: URL, duration: TimeInterval, size: Int64, sha256: String) throws {
        guard recording(id) != nil else { throw CocoaError(.fileNoSuchFile) }
        _ = try FileManager.default.replaceItemAt(audioURL(for: id), withItemAt: newAudio)
        update(id) {
            $0.duration = duration
            $0.size = size
            $0.sha256 = sha256
        }
    }

    /// Smazání v telefonu. Když nějakou verzi už má Mac, smaže ji i tam (do Smazané) a v druhém telefonu.
    func delete(_ id: UUID) {
        if recording(id)?.uploadedSHA != nil {
            pendingDeletes.insert(id)
            saveState()
        }
        removeLocal(id)
    }

    /// Smaže jen z tohoto telefonu (smazaná v druhém telefonu).
    func removeLocal(_ id: UUID) {
        let fm = FileManager.default
        try? fm.removeItem(at: metaURL(for: id))
        try? fm.removeItem(at: audioURL(for: id))
        recordings.removeAll { $0.id == id }
    }

    /// Mac o smazání ví.
    func confirmDeleted(_ id: UUID) {
        pendingDeletes.remove(id)
        saveState()
    }

    func setCursor(_ rev: Int) {
        guard cursor != rev else { return }
        cursor = rev
        saveState()
    }

    /// Nahrávka z druhého telefonu: zvuk `audio` se přesune do knihovny.
    func addRemote(_ remote: RemoteRecording, audio: URL) throws {
        let target = audioURL(for: remote.id)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: audio, to: target)
        try add(Recording(id: remote.id, created: remote.created, duration: remote.duration, size: remote.size,
                          sha256: remote.sha256, title: remote.meta.title, marks: Mark.ordered(remote.meta.marks),
                          notes: remote.meta.notes, uploadedSHA: remote.sha256, remoteMeta: remote.meta,
                          remoteName: remote.file, uploadedAt: Date()))
    }

    /// Donahraná verze z druhého telefonu nahradí zvuk.
    func applyRemoteAudio(_ remote: RemoteRecording, audio: URL) throws {
        try replaceAudio(remote.id, with: audio, duration: remote.duration, size: remote.size, sha256: remote.sha256)
        update(remote.id) { $0.uploadedSHA = remote.sha256 }
    }

    /// Název, poznámky a značky z Macu. Co se v tomhle telefonu od poslední synchronizace změnilo, zůstane
    /// (a pošle se na Mac); ostatní se převezme z Macu.
    func mergeRemote(_ remote: RemoteRecording) {
        update(remote.id) { r in
            let local = r.meta
            var merged = local
            if let base = r.remoteMeta {
                if local.title == base.title { merged.title = remote.meta.title }
                if local.notes == base.notes { merged.notes = remote.meta.notes }
                if local.marks == base.marks { merged.marks = remote.meta.marks }
            }
            r.title = merged.title
            r.notes = merged.notes
            r.marks = Mark.ordered(merged.marks)
            r.remoteMeta = remote.meta
            r.remoteName = remote.file
            if r.sha256 == remote.sha256 { r.uploadedSHA = remote.sha256 }
        }
    }

    private func write(_ recording: Recording) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(recording).write(to: metaURL(for: recording.id), options: .atomic)
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

enum FileHash {
    /// SHA-256 souboru (hex) a jeho velikost, čte po 1 MB.
    static func sha256(of url: URL) throws -> (hex: String, size: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (hex, size)
    }
}
