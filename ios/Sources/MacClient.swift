import CryptoKit
import Foundation

enum MacClientError: LocalizedError, Equatable {
    case wrongCertificate
    case unauthorized
    case rejected(status: Int, message: String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .wrongCertificate: return "Certifikát Macu nesouhlasí."
        case .unauthorized: return "Mac odmítl klíč aplikace."
        case .rejected(_, let message): return message
        case .badResponse: return "Mac odpověděl nesrozumitelně."
        }
    }
}

struct UploadResult: Sendable {
    /// Jméno souboru na Macu.
    let file: String
    /// Mac ji dosud neměl (201). Jinak nahradil obsah té, kterou už má, nebo tuhle verzi už měl.
    let isNew: Bool
}

struct UploadMeta: Sendable {
    let id: UUID
    let created: Date
    let duration: TimeInterval
    let sha256: String
    var title: String? = nil
}

/// HTTPS spojení s Recorder Serverem na Macu. Přijme jen certifikát s otiskem z nastavení aplikace.
final class MacClient: NSObject, URLSessionDelegate, @unchecked Sendable {
    let config: AppConfig
    private var session: URLSession!
    private let lock = NSLock()
    private var certificateMismatch = false

    init(config: AppConfig) {
        self.config = config
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30 * 60
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func invalidate() {
        session.invalidateAndCancel()
    }

    private func url(host: String, path: String) -> URL {
        let bracketed = host.contains(":") ? "[\(host)]" : host
        return URL(string: "https://\(bracketed):\(config.port)\(path)")!
    }

    private func request(host: String, path: String, method: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url(host: host, path: path), timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Ověří, že na adrese odpovídá náš Mac a přijímá klíč.
    func ping(host: String, timeout: TimeInterval = 5) async throws {
        let (data, response) = try await session.data(for: request(host: host, path: "/v1/ping", method: "GET", timeout: timeout))
        try check(data: data, response: response)
    }

    /// Zkusí všechny adresy Macu najednou a vrátí první, která odpoví.
    /// Když žádná neodpoví, vyhodí chybu certifikátu nebo klíče, pokud k nějaké došlo, jinak vrátí nil.
    func findHost(timeout: TimeInterval = 5) async throws -> String? {
        lock.withLock { certificateMismatch = false }
        var unauthorized = false
        let winner: String? = await withTaskGroup(of: (String, Error?).self) { group in
            for host in config.hosts {
                group.addTask {
                    do {
                        try await self.ping(host: host, timeout: timeout)
                        return (host, nil)
                    } catch {
                        return (host, error)
                    }
                }
            }
            for await (host, error) in group {
                if error == nil {
                    group.cancelAll()
                    return host
                }
                if (error as? MacClientError) == .unauthorized { unauthorized = true }
            }
            return nil
        }
        if let winner { return winner }
        if lock.withLock({ certificateMismatch }) { throw MacClientError.wrongCertificate }
        if unauthorized { throw MacClientError.unauthorized }
        return nil
    }

    /// Nahraje soubor. Vrací jméno souboru, pod kterým ho Mac uložil, a jestli je pro Mac nový.
    func upload(file: URL, meta: UploadMeta, host: String,
                progress: @escaping @Sendable (Double) -> Void) async throws -> UploadResult {
        var request = request(host: host, path: "/v1/recordings/\(meta.id.uuidString)", method: "PUT", timeout: 60)
        request.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
        request.setValue(meta.sha256, forHTTPHeaderField: "X-Recorder-SHA256")
        request.setValue(MacClient.iso.string(from: meta.created), forHTTPHeaderField: "X-Recorder-Created")
        request.setValue(String(format: "%.3f", meta.duration), forHTTPHeaderField: "X-Recorder-Duration")
        if let title = meta.title { request.setValue(MacClient.encodeHeader(title), forHTTPHeaderField: "X-Recorder-Title") }
        let delegate = UploadProgress(progress)
        let (data, response) = try await session.upload(for: request, fromFile: file, delegate: delegate)
        let json = try check(data: data, response: response)
        guard let name = json["file"] as? String else { throw MacClientError.badResponse }
        return UploadResult(file: name, isNew: (response as? HTTPURLResponse)?.statusCode == 201)
    }

    /// Pošle na Mac název, poznámky a značky (Mac podle názvu přejmenuje soubor).
    /// Vrací jméno souboru; 404 = Mac nahrávku nezná.
    func updateMeta(id: UUID, meta: RecordingMeta, host: String) async throws -> String {
        var request = request(host: host, path: "/v1/recordings/\(id.uuidString)", method: "PATCH", timeout: 20)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["title": meta.title ?? "", "notes": meta.notes, "marks": meta.marks]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        let json = try check(data: data, response: response)
        guard let name = json["file"] as? String else { throw MacClientError.badResponse }
        return name
    }

    /// Hlavička smí mít jen ASCII: všechno kromě písmen bez diakritiky a číslic se zakóduje (%20, %C4%8D…).
    static func encodeHeader(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    @discardableResult
    private func check(data: Data, response: URLResponse) throws -> [String: Any] {
        guard let http = response as? HTTPURLResponse else { throw MacClientError.badResponse }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        switch http.statusCode {
        case 200, 201:
            guard json["ok"] as? Bool == true else { throw MacClientError.badResponse }
            return json
        case 401:
            throw MacClientError.unauthorized
        default:
            let message = json["error"] as? String ?? "Mac odpověděl chybou \(http.statusCode)."
            throw MacClientError.rejected(status: http.statusCode, message: message)
        }
    }

    // MARK: URLSessionDelegate

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if MacClient.leafFingerprint(trust) == config.pin {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            lock.withLock { certificateMismatch = true }
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    static func leafFingerprint(_ trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
            return nil
        }
        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

private final class UploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void

    init(_ report: @escaping @Sendable (Double) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        report(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }
}
