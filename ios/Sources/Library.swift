import CryptoKit
import Foundation
import Observation

/// Jedna uložená nahrávka. Zvuk je `<id>.m4a`, popis `<id>.json` vedle něj.
struct Recording: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let created: Date
    var duration: TimeInterval
    var size: Int64
    var sha256: String
    var title: String?
    var starred: Bool
    /// Kontrolní součet verze, kterou má Mac. Jiný než `sha256` = tahle verze na Mac ještě nedorazila
    /// (nová nahrávka, nebo donahraná).
    var uploadedSHA: String?
    /// Název, pod kterým ji má Mac.
    var remoteTitle: String?
    /// Jméno souboru na Macu.
    var remoteName: String?
    var uploadedAt: Date?

    init(id: UUID, created: Date, duration: TimeInterval, size: Int64, sha256: String, title: String? = nil,
         starred: Bool = false, uploadedSHA: String? = nil, remoteTitle: String? = nil, remoteName: String? = nil,
         uploadedAt: Date? = nil) {
        self.id = id
        self.created = created
        self.duration = duration
        self.size = size
        self.sha256 = sha256
        self.title = title
        self.starred = starred
        self.uploadedSHA = uploadedSHA
        self.remoteTitle = remoteTitle
        self.remoteName = remoteName
        self.uploadedAt = uploadedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        created = try c.decode(Date.self, forKey: .created)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        size = try c.decode(Int64.self, forKey: .size)
        sha256 = try c.decode(String.self, forKey: .sha256)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        starred = try c.decodeIfPresent(Bool.self, forKey: .starred) ?? false
        remoteTitle = try c.decodeIfPresent(String.self, forKey: .remoteTitle)
        remoteName = try c.decodeIfPresent(String.self, forKey: .remoteName)
        uploadedAt = try c.decodeIfPresent(Date.self, forKey: .uploadedAt)
        // Nahrávky z první verze aplikace znaly jen čas nahrání.
        uploadedSHA = try c.decodeIfPresent(String.self, forKey: .uploadedSHA) ?? (uploadedAt != nil ? sha256 : nil)
    }

    /// Tahle verze zvuku ještě není na Macu.
    var needsUpload: Bool { uploadedSHA != sha256 }
    /// Zvuk na Macu je, ale pod starým názvem.
    var needsRename: Bool { !needsUpload && (remoteTitle ?? "") != (title ?? "") }
    var needsSync: Bool { needsUpload || needsRename }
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

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        reload()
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

    func toggleStar(_ id: UUID) {
        update(id) { $0.starred.toggle() }
    }

    /// Mac potvrdil verzi `sha256` pod názvem `title`. Když se mezitím nahrávka změnila, zůstane čekat dál.
    func markUploaded(_ id: UUID, sha256: String, title: String?, remoteName: String?) {
        update(id) {
            $0.uploadedSHA = sha256
            $0.remoteTitle = title
            $0.remoteName = remoteName
            $0.uploadedAt = Date()
        }
    }

    func markRenamed(_ id: UUID, title: String?, remoteName: String?) {
        update(id) {
            $0.remoteTitle = title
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

    func delete(_ id: UUID) {
        let fm = FileManager.default
        try? fm.removeItem(at: metaURL(for: id))
        try? fm.removeItem(at: audioURL(for: id))
        recordings.removeAll { $0.id == id }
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
