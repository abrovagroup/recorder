import Foundation
import Network
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// Posílá čekající nahrávky na Mac: po uložení nahrávky, při návratu do aplikace, při změně sítě
/// a znovu po chvíli, když Mac zrovna není k zastižení.
@MainActor
@Observable
final class Sync {
    enum Link: Equatable {
        case notConfigured
        case unknown
        case searching
        case online
        case offline
        case wrongCertificate
        case unauthorized
    }

    private(set) var link: Link
    /// Průběh nahrávání (0…1) u nahrávky, která se právě posílá.
    private(set) var progress: [UUID: Double] = [:]
    /// Poslední chyba u nahrávky, kterou Mac odmítl.
    private(set) var failures: [UUID: String] = [:]
    private(set) var lastContact: Date?
    var macName: String { client?.config.name ?? "Mac" }

    private let library: Library
    private let client: MacClient?
    private var host: String?
    private var running = false
    private var again = false
    private var retryTask: Task<Void, Never>?
    private var retryDelay: TimeInterval = 5
    private let monitor = NWPathMonitor()
    private var lastPath: String?

    init(library: Library, config: AppConfig?) {
        self.library = library
        client = config.map(MacClient.init)
        link = config == nil ? .notConfigured : .unknown
    }

    /// Sleduje síť: když se objeví nebo změní, zkusí to hned znovu.
    func startMonitoring() {
        monitor.pathUpdateHandler = { [weak self] path in
            let summary = path.status == .satisfied
                ? path.availableInterfaces.map(\.name).joined(separator: ",") : "none"
            Task { @MainActor in self?.networkChanged(summary, satisfied: path.status == .satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "recorder.path"))
    }

    private func networkChanged(_ summary: String, satisfied: Bool) {
        defer { lastPath = summary }
        guard lastPath != nil, summary != lastPath else { return }
        host = nil
        if satisfied {
            retryDelay = 5
            kick()
        } else if client != nil {
            link = .offline
        }
    }

    var pendingCount: Int { library.pending.count }
    /// Chyba u některé z čekajících nahrávek (smazané se nepočítají).
    var currentFailure: String? { library.pending.lazy.compactMap { self.failures[$0.id] }.first }
    var isUploading: Bool { !progress.isEmpty }

    /// Spustí synchronizaci, pokud už neběží (jinak proběhne ještě jednou po té současné).
    func kick() {
        Task { await run() }
    }

    func run() async {
        if running {
            again = true
            return
        }
        running = true
        #if canImport(UIKit)
        let background = UIApplication.shared.beginBackgroundTask(withName: "Nahrávání na Mac")
        defer { UIApplication.shared.endBackgroundTask(background) }
        #endif
        var rounds = 0
        repeat {
            again = false
            await pass()
            rounds += 1
        } while again && rounds < 4
        running = false
    }

    private func pass() async {
        guard let client else { return }
        retryTask?.cancel()
        retryTask = nil

        if host == nil {
            if link != .online { link = .searching }
            do {
                host = try await client.findHost()
            } catch MacClientError.wrongCertificate {
                link = .wrongCertificate
                return scheduleRetry()
            } catch MacClientError.unauthorized {
                link = .unauthorized
                return scheduleRetry()
            } catch {}
            guard host != nil else {
                link = .offline
                return scheduleRetry()
            }
        } else if library.pending.isEmpty {
            // Nic nečeká, jen ověřit, že je Mac pořád k zastižení.
            do {
                try await client.ping(host: host!)
            } catch {
                host = nil
                return await pass()
            }
        }
        guard let host else { return }
        link = .online
        lastContact = Date()
        retryDelay = 5

        for recording in library.pending {
            let id = recording.id
            guard let current = library.recording(id), current.needsSync else { continue }   // mezitím smazaná nebo hotová
            do {
                if current.needsUpload {
                    try await upload(current, client: client, host: host)
                } else {
                    do {
                        let meta = current.meta
                        let name = try await client.updateMeta(id: id, meta: meta, host: host)
                        library.markMetaSynced(id, meta: meta, remoteName: name)
                    } catch MacClientError.rejected(404, _) {
                        // Mac ji nezná (nový rejstřík na Macu): pošle se celá.
                        library.forgetUpload(id)
                        if let again = library.recording(id) { try await upload(again, client: client, host: host) }
                    }
                }
                failures[id] = nil
                lastContact = Date()
            } catch let error as MacClientError {
                switch error {
                case .rejected, .badResponse:
                    failures[id] = error.localizedDescription
                    continue
                case .unauthorized:
                    link = .unauthorized
                    self.host = nil
                    return scheduleRetry()
                case .wrongCertificate:
                    link = .wrongCertificate
                    self.host = nil
                    return scheduleRetry()
                }
            } catch {
                if (error as? CocoaError)?.code == .fileReadNoSuchFile || (error as NSError).code == NSURLErrorFileDoesNotExist {
                    continue   // smazaná během nahrávání
                }
                // Síť: Mac přestal odpovídat, příště se adresa hledá znovu.
                self.host = nil
                link = .offline
                return scheduleRetry()
            }
        }
        // Během nahrávání mohlo něco přibýt (přejmenování, poznámky, donahrání).
        if library.pending.contains(where: { failures[$0.id] == nil }) { again = true }
    }

    private func upload(_ recording: Recording, client: MacClient, host: String) async throws {
        let id = recording.id
        progress[id] = 0
        defer { progress[id] = nil }
        let meta = UploadMeta(id: id, created: recording.created, duration: recording.duration,
                              sha256: recording.sha256, title: recording.title)
        let result = try await client.upload(file: library.audioURL(for: id), meta: meta, host: host) { value in
            Task { @MainActor [weak self] in
                if self?.progress[id] != nil { self?.progress[id] = value }
            }
        }
        library.markUploaded(id, sha256: meta.sha256, title: meta.title, remoteName: result.file, isNew: result.isNew)
    }

    /// Další pokus za 5 s, pak čím dál později, nejvýš po 5 minutách.
    private func scheduleRetry() {
        retryTask?.cancel()
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 300)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil   // aby ho pass() nezrušil, když v něm sám běží
            await self.run()
        }
    }

    /// Aplikace se vrátila do popředí: zkusit to hned.
    func resume() {
        retryDelay = 5
        kick()
    }
}
