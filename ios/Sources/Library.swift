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
    /// Kdy ji Mac potvrdil; nil = ještě čeká na nahrání.
    var uploadedAt: Date?
    /// Jméno souboru na Macu.
    var remoteName: String?

    var isUploaded: Bool { uploadedAt != nil }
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

    /// Nejstarší první, tak jak se mají nahrávat.
    var pending: [Recording] {
        recordings.filter { !$0.isUploaded }.sorted { $0.created < $1.created }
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

    func markUploaded(_ id: UUID, remoteName: String?) {
        guard let index = recordings.firstIndex(where: { $0.id == id }) else { return }
        var recording = recordings[index]
        recording.uploadedAt = Date()
        recording.remoteName = remoteName
        do {
            try write(recording)
            recordings[index] = recording
        } catch {
            // Zápis se nepovedl: nahrávka zůstane mezi čekajícími a nahraje se znovu (Mac ji pozná a nezdvojí).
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
