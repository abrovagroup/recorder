// Recorder Server: přijímá nahrávky z aplikace Recorder v iPhonu a ukládá je do složky na tomto Macu
// (výchozí ~/Documents/Recorder).
//
// HTTPS s vlastním certifikátem (aplikace zná jeho otisk), každý požadavek musí mít hlavičku
// Authorization: Bearer <klíč>. Jedno spojení = jeden požadavek.
//   GET /v1/ping                 → 200 {"ok":true,"name":…,"count":n}
//   PUT /v1/recordings/<uuid>    tělo: zvuk m4a; hlavičky Content-Length, X-Recorder-SHA256 (hex),
//                                X-Recorder-Created (ISO 8601), X-Recorder-Duration (s)
//                                volitelně X-Recorder-Title (název, procentové kódování UTF-8)
//                                → 201 {"ok":true,"file":"2026-12-10 21.30 Název.m4a"} nová,
//                                  200 {"replaced":true} donahraná (Mac nahradí obsah téhož souboru),
//                                  200 {"duplicate":true} tuhle verzi už má
//   PATCH /v1/recordings/<uuid>  tělo {"title":"…"} → 200 {"ok":true,"file":…} přejmenuje soubor, 404 nezná ji
//                                (totéž jako POST, HttpURLConnection v Androidu PATCH neumí)
// Chyby: 400 špatný požadavek, 401 špatný klíč, 404, 411 chybí délka, 413 příliš velké,
// 422 nesouhlasí kontrolní součet, 431 příliš dlouhá hlavička, 507 nejde zapsat.

import CryptoKit
import Darwin
import Foundation
import Network
import Security
import SystemConfiguration

let queue = DispatchQueue(label: "recorder.server")
let maxBody: Int64 = 4 * 1024 * 1024 * 1024
let maxHead = 32 * 1024
let maxClients = 64
/// Nejvýš tolik spojení najednou z jedné adresy (telefon zkouší několik adres Macu souběžně).
let maxClientsPerPeer = 8
let headTimeout: TimeInterval = 10
let bodyTimeout: TimeInterval = 60

// MARK: - Záznam

let timeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f
}()

func log(_ message: String) {
    print("[\(timeFormatter.string(from: Date()))] \(message)")
    fflush(stdout)
}

// MARK: - Nastavení

struct ServerConfig {
    let port: UInt16
    let token: [UInt8]
    let identity: SecIdentity
    let folder: URL
    let support: URL
}

func supportDirectory() -> URL {
    if let custom = ProcessInfo.processInfo.environment["RECORDER_HOME"] {
        return URL(fileURLWithPath: custom, isDirectory: true)
    }
    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Recorder", isDirectory: true)
}

func loadConfig() -> ServerConfig {
    let dir = supportDirectory()
    let configURL = dir.appendingPathComponent("config.json")
    guard let data = try? Data(contentsOf: configURL),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let token = json["token"] as? String, token.count >= 32,
          let p12Password = json["p12Password"] as? String
    else {
        log("Chybí nebo je poškozený \(configURL.path). Spusťte mac/install.sh.")
        exit(78)
    }
    let port = (json["port"] as? Int).flatMap { UInt16(exactly: $0) } ?? 7723
    let folderPath = ProcessInfo.processInfo.environment["RECORDER_FOLDER"]
        ?? (json["folder"] as? String) ?? "~/Documents/Recorder"
    let folder = URL(fileURLWithPath: (folderPath as NSString).expandingTildeInPath, isDirectory: true)

    let p12URL = dir.appendingPathComponent("identity.p12")
    guard let p12 = try? Data(contentsOf: p12URL) else {
        log("Chybí \(p12URL.path). Spusťte mac/install.sh.")
        exit(78)
    }
    var items: CFArray?
    let options: [String: Any] = [
        kSecImportExportPassphrase as String: p12Password,
        kSecImportToMemoryOnly as String: true,
    ]
    let status = SecPKCS12Import(p12 as CFData, options as CFDictionary, &items)
    guard status == errSecSuccess,
          let first = (items as? [[String: Any]])?.first,
          let identityRef = first[kSecImportItemIdentity as String]
    else {
        log("Certifikát se nepodařilo načíst (OSStatus \(status)).")
        exit(78)
    }
    let identity = identityRef as! SecIdentity
    return ServerConfig(port: port, token: Array(token.utf8), identity: identity, folder: folder, support: dir)
}

func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<a.count { diff |= a[i] ^ b[i] }
    return diff == 0
}

let computerName = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"

// MARK: - Úložiště

struct Entry: Codable {
    var file: String
    var sha256: String
    var size: Int64
    var created: Date
    var duration: Double
    var received: Date
    var title: String?
    /// Poznámky z telefonu; na Macu v souboru „<jméno nahrávky>.txt“ vedle ní.
    var notes: String?
    /// Značky z telefonu (star, dollar, idea, computer, robot, red…); na Macu jako štítky Finderu.
    var marks: [String]?
    /// Název přesně jak ho má telefon (`title` je očištěný pro jméno souboru).
    var fullTitle: String?
    /// Pořadové číslo poslední změny; telefony si podle něj stahují jen novinky.
    var rev: Int?
    /// Smazaná v telefonu: soubor je ve složce Smazané, telefony ji smažou taky.
    var deleted: Bool?
}

/// Nahrávky ve složce a rejstřík (id z telefonu → soubor), aby opakované nahrání nevytvořilo kopii.
final class Store {
    let folder: URL
    let incoming: URL
    private let indexURL: URL
    private(set) var entries: [String: Entry] = [:]
    /// Poslední pořadové číslo změny.
    private(set) var rev = 0
    /// Sem se přesunou nahrávky smazané v telefonu.
    var trash: URL { folder.appendingPathComponent("Smazané", isDirectory: true) }

    private static let nameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return f
    }()

    init(folder: URL, support: URL) {
        self.folder = folder
        incoming = support.appendingPathComponent("incoming", isDirectory: true)
        indexURL = support.appendingPathComponent("index.json")
        let fm = FileManager.default
        try? fm.createDirectory(at: incoming, withIntermediateDirectories: true)
        // Nedokončená nahrávání z minulého běhu.
        for item in (try? fm.contentsOfDirectory(at: incoming, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: item)
        }
        if let data = try? Data(contentsOf: indexURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            entries = (try? decoder.decode([String: Entry].self, from: data)) ?? [:]
        }
        rev = entries.values.compactMap(\.rev).max() ?? 0
        // Záznamy ze starší verze serveru dostanou pořadové číslo, aby je telefony uviděly.
        let unnumbered = entries.filter { $0.value.rev == nil }.sorted { $0.value.created < $1.value.created }
        for (id, var entry) in unnumbered {
            rev += 1
            entry.rev = rev
            entries[id] = entry
        }
        if !unnumbered.isEmpty { save() }
    }

    private func bump(_ entry: inout Entry) {
        rev += 1
        entry.rev = rev
    }

    /// Název z telefonu tak, jak ho telefony zobrazují.
    static func phoneTitle(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return String(text.prefix(120))
    }

    /// Soubor nahrávky na Macu (u smazané ve složce Smazané).
    func audioURL(_ entry: Entry) -> URL {
        (entry.deleted == true ? trash : folder).appendingPathComponent(entry.file)
    }

    /// Volné jméno v libovolné složce: „jméno.m4a“, případně „jméno (2).m4a“.
    private static func freeName(_ name: String, in directory: URL) -> String {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = name
        var n = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
            candidate = "\(base) (\(n)).\(ext)"
            n += 1
        }
        return candidate
    }

    /// Smazaná nahrávka, kterou telefon znovu mění nebo posílá: vrátí se ze složky Smazané.
    private func restore(_ entry: inout Entry) {
        guard entry.deleted == true else { return }
        let fm = FileManager.default
        let source = trash.appendingPathComponent(entry.file)
        if fm.fileExists(atPath: source.path) {
            let name = freeName(created: entry.created, title: entry.title)
            if (try? fm.moveItem(at: source, to: folder.appendingPathComponent(name))) != nil {
                try? fm.removeItem(at: trash.appendingPathComponent((entry.file as NSString).deletingPathExtension + ".txt"))
                entry.file = name
            }
        }
        entry.deleted = nil
    }

    /// Smazání v telefonu: nahrávka i poznámky se přesunou do Smazané, telefony ji smažou taky.
    /// False, pokud Mac nahrávku nezná.
    func delete(id: String) -> Bool {
        guard var entry = entries[id] else { return false }
        guard entry.deleted != true else { return true }
        let fm = FileManager.default
        let audio = folder.appendingPathComponent(entry.file)
        if fm.fileExists(atPath: audio.path) {
            try? fm.createDirectory(at: trash, withIntermediateDirectories: true)
            let name = Store.freeName(entry.file, in: trash)
            if (try? fm.moveItem(at: audio, to: trash.appendingPathComponent(name))) != nil {
                let notes = notesURL(for: entry.file)
                if fm.fileExists(atPath: notes.path) {
                    try? fm.moveItem(at: notes, to: trash.appendingPathComponent((name as NSString).deletingPathExtension + ".txt"))
                }
                entry.file = name
            }
        }
        entry.deleted = true
        bump(&entry)
        entries[id] = entry
        save()
        return true
    }

    /// Změny od `since` (bez něj všechno) pro telefony.
    func changes(since: Int?) -> [[String: Any]] {
        let fm = FileManager.default
        return entries.filter { ($0.value.rev ?? 0) > (since ?? -1) }
            .sorted { ($0.value.rev ?? 0) < ($1.value.rev ?? 0) }
            .map { id, entry in
                var item: [String: Any] = [
                    "id": id,
                    "created": isoParser.string(from: entry.created),
                    "duration": entry.duration,
                    "size": entry.size,
                    "sha256": entry.sha256,
                    "notes": entry.notes ?? "",
                    "marks": entry.marks ?? [],
                    "deleted": entry.deleted == true,
                    "available": entry.deleted != true && fm.fileExists(atPath: folder.appendingPathComponent(entry.file).path),
                    "file": entry.file,
                    "rev": entry.rev ?? 0,
                ]
                if let title = entry.fullTitle ?? entry.title { item["title"] = title }
                return item
            }
    }

    func entry(for id: String) -> Entry? { entries[id] }

    /// Název z telefonu očištěný pro jméno souboru: bez lomítek, dvojteček a řídicích znaků, nejvýš 80 znaků.
    static func cleanTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var text = ""
        for scalar in raw.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || "/\\:".unicodeScalars.contains(scalar) {
                text.append(" ")
            } else {
                text.unicodeScalars.append(scalar)
            }
        }
        text = text.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        while text.hasPrefix(".") { text.removeFirst() }
        text = String(text.prefix(80))
        // Jméno souboru smí mít nejvýš 255 bajtů: název nejvýš 150 bajtů UTF-8 (emoji a diakritika mají víc bajtů).
        while text.utf8.count > 150 { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    /// Volné jméno „2026-12-10 21.30 Název.m4a“ (případně „… (2).m4a“). Soubor `keeping` se nepočítá jako obsazený.
    private func freeName(created: Date, title: String?, keeping current: String? = nil) -> String {
        var base = Store.nameFormatter.string(from: created)
        if let title = Store.cleanTitle(title) { base += " \(title)" }
        var name = "\(base).m4a"
        var n = 2
        while name != current, FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            name = "\(base) (\(n)).m4a"
            n += 1
        }
        return name
    }

    /// Soubor s poznámkami: stejné jméno jako nahrávka, přípona .txt.
    private func notesURL(for file: String) -> URL {
        folder.appendingPathComponent((file as NSString).deletingPathExtension + ".txt")
    }

    /// Štítky Finderu pro značky z telefonu. Barvy se jmenují jako vestavěné štítky Finderu (podle jazyka Macu),
    /// takže je najde i boční panel Finderu.
    static func finderTags(_ marks: [String]) -> [String] {
        let czech = Locale.preferredLanguages.first?.hasPrefix("cs") == true
        let table: [(id: String, cs: String, en: String, color: Int)] = [
            ("star", "Hvězdička", "Hvězdička", 0), ("dollar", "Peníze", "Peníze", 0), ("idea", "Nápad", "Nápad", 0),
            ("computer", "Počítač", "Počítač", 0), ("robot", "Robot", "Robot", 0),
            ("red", "Červená", "Red", 6), ("yellow", "Žlutá", "Yellow", 5), ("green", "Zelená", "Green", 2),
            ("blue", "Modrá", "Blue", 4), ("purple", "Fialová", "Purple", 3),
        ]
        return table.filter { marks.contains($0.id) }.map { "\(czech ? $0.cs : $0.en)\n\($0.color)" }
    }

    static func setTags(_ tags: [String], on url: URL) {
        let key = "com.apple.metadata:_kMDItemUserTags"
        guard !tags.isEmpty,
              let data = try? PropertyListSerialization.data(fromPropertyList: tags, format: .binary, options: 0)
        else {
            removexattr(url.path, key, 0)
            return
        }
        _ = data.withUnsafeBytes { setxattr(url.path, key, $0.baseAddress, data.count, 0, 0) }
    }

    /// Po každé změně: poznámky do .txt vedle nahrávky (bez poznámek žádný soubor), značky jako štítky.
    /// `previousFile` = dřívější jméno nahrávky, jeho .txt se uklidí.
    private func applyExtras(_ entry: Entry, previousFile: String?) {
        let fm = FileManager.default
        let audio = folder.appendingPathComponent(entry.file)
        guard fm.fileExists(atPath: audio.path) else { return }   // smazaná nebo přesunutá na Macu
        if let previousFile, previousFile != entry.file { try? fm.removeItem(at: notesURL(for: previousFile)) }
        let tags = Store.finderTags(entry.marks ?? [])
        let notes = notesURL(for: entry.file)
        let text = entry.notes ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? fm.removeItem(at: notes)
        } else {
            do {
                try (text.hasSuffix("\n") ? text : text + "\n").write(to: notes, atomically: true, encoding: .utf8)
                try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: notes.path)
                Store.setTags(tags, on: notes)
            } catch {
                log("Poznámky k \(entry.file) nejde uložit: \(error.localizedDescription)")
            }
        }
        Store.setTags(tags, on: audio)
    }

    private func stamp(_ url: URL, created: Date) {
        try? FileManager.default.setAttributes([.creationDate: created, .modificationDate: created, .posixPermissions: 0o644],
                                               ofItemAtPath: url.path)
    }

    /// Uloží novou nahrávku, nebo nahradí obsah té, kterou už Mac má (donahraná v telefonu).
    func commit(temp: URL, id: String, sha256: String, size: Int64, created: Date, duration: Double,
                title: String?) throws -> (entry: Entry, replaced: Bool) {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var replaced = false
        let name: String
        var previous = entries[id]
        if previous != nil { restore(&previous!) }
        if let old = previous, fm.fileExists(atPath: folder.appendingPathComponent(old.file).path) {
            let wanted = freeName(created: created, title: title, keeping: old.file)
            let oldURL = folder.appendingPathComponent(old.file)
            _ = try fm.replaceItemAt(oldURL, withItemAt: temp)
            // Obsah už je nový: když přejmenování selže, zůstane staré jméno, ale rejstřík musí sedět s obsahem.
            if wanted != old.file, (try? fm.moveItem(at: oldURL, to: folder.appendingPathComponent(wanted))) == nil {
                log("Přejmenování \(old.file) na \(wanted) selhalo, zůstává staré jméno")
                name = old.file
            } else {
                name = wanted
            }
            replaced = true
        } else {
            // Nová, nebo ji někdo na Macu smazal či přesunul: uloží se znovu.
            name = freeName(created: created, title: title)
            try fm.moveItem(at: temp, to: folder.appendingPathComponent(name))
        }
        stamp(folder.appendingPathComponent(name), created: created)
        // Poznámky a značky zůstanou z dřívější verze, telefon je případně pošle zvlášť.
        var entry = Entry(file: name, sha256: sha256, size: size, created: created, duration: duration,
                          received: Date(), title: Store.cleanTitle(title), notes: previous?.notes, marks: previous?.marks,
                          fullTitle: Store.phoneTitle(title))
        bump(&entry)
        entries[id] = entry
        save()
        applyExtras(entry, previousFile: previous?.file)
        return (entry, replaced)
    }

    /// Nový název (přejmenuje soubor), případně poznámky a značky (nil = beze změny). Nil, pokud Mac nahrávku nezná.
    /// Když ji někdo na Macu smazal nebo přesunul, jen si všechno zapamatuje.
    func update(id: String, title: String?, notes: String? = nil, marks: [String]? = nil) throws -> Entry? {
        guard var entry = entries[id] else { return nil }
        restore(&entry)
        let previousFile = entry.file
        let fm = FileManager.default
        let current = folder.appendingPathComponent(entry.file)
        if fm.fileExists(atPath: current.path) {
            let name = freeName(created: entry.created, title: title, keeping: entry.file)
            if name != entry.file {
                try fm.moveItem(at: current, to: folder.appendingPathComponent(name))
                entry.file = name
            }
        }
        entry.title = Store.cleanTitle(title)
        entry.fullTitle = Store.phoneTitle(title)
        if let notes { entry.notes = notes.isEmpty ? nil : notes }
        if let marks { entry.marks = marks.isEmpty ? nil : Array(marks.prefix(20)) }
        bump(&entry)
        entries[id] = entry
        save()
        applyExtras(entry, previousFile: previousFile)
        return entry
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(entries).write(to: indexURL, options: .atomic)
        } catch {
            log("Rejstřík nejde uložit: \(error.localizedDescription)")
        }
    }
}

// MARK: - HTTP

struct RequestHead {
    let method: String
    let path: String
    let headers: [String: String]
}

func parseHead(_ data: Data) -> RequestHead? {
    guard let text = String(data: data, encoding: .utf8) else { return nil }
    var lines = text.components(separatedBy: "\r\n")
    guard !lines.isEmpty else { return nil }
    let parts = lines.removeFirst().split(separator: " ")
    guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
    var headers: [String: String] = [:]
    for line in lines where !line.isEmpty {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        headers[name] = value
    }
    return RequestHead(method: String(parts[0]), path: String(parts[1]), headers: headers)
}

func reason(_ status: Int) -> String {
    switch status {
    case 100: return "Continue"
    case 200: return "OK"
    case 201: return "Created"
    case 400: return "Bad Request"
    case 401: return "Unauthorized"
    case 404: return "Not Found"
    case 411: return "Length Required"
    case 413: return "Payload Too Large"
    case 422: return "Unprocessable Content"
    case 431: return "Request Header Fields Too Large"
    case 501: return "Not Implemented"
    case 503: return "Service Unavailable"
    case 507: return "Insufficient Storage"
    default: return "Error"
    }
}

let isoParser: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()

func parseDate(_ text: String?) -> Date? {
    guard let text else { return nil }
    return isoParser.date(from: text) ?? ISO8601DateFormatter().date(from: text)
}

func hex(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
}

// MARK: - Připojení

final class Registry {
    static let shared = Registry()
    private var clients: [ObjectIdentifier: Client] = [:]
    private var rejectedLogged: [String: Date] = [:]
    var count: Int { clients.count }
    func count(from peer: String) -> Int { clients.values.filter { $0.peer == peer }.count }
    func add(_ c: Client) { clients[ObjectIdentifier(c)] = c }
    func remove(_ c: Client) { clients.removeValue(forKey: ObjectIdentifier(c)) }

    /// Špatný klíč se zapíše nejvýš jednou za minutu z jedné adresy, aby záznam nešlo zahltit.
    func logRejected(_ peer: String) {
        let now = Date()
        if let last = rejectedLogged[peer], now.timeIntervalSince(last) < 60 { return }
        if rejectedLogged.count > 1000 { rejectedLogged.removeAll() }
        rejectedLogged[peer] = now
        log("\(peer): špatný klíč")
    }
}

func peerName(_ endpoint: NWEndpoint) -> String {
    switch endpoint {
    case .hostPort(let host, _): return "\(host)"
    default: return "\(endpoint)"
    }
}

final class Client {
    private let connection: NWConnection
    private let store: Store
    private let token: [UInt8]
    let peer: String
    private var buffer = Data()
    private var timer: DispatchWorkItem?
    private var closed = false

    private struct Upload {
        let id: String
        let sha256: String
        let created: Date
        let duration: Double
        let title: String?
        let length: Int64
        let temp: URL
        let file: FileHandle
    }
    private var upload: Upload?
    private var received: Int64 = 0
    private var hasher = SHA256()

    init(connection: NWConnection, store: Store, token: [UInt8]) {
        self.connection = connection
        self.store = store
        self.token = token
        peer = peerName(connection.endpoint)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
        arm(headTimeout)
        receiveHead()
    }

    private func arm(_ seconds: TimeInterval) {
        timer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.closed else { return }
            if self.upload != nil { log("\(self.peer): nahrávání se zastavilo, spojení zavřeno") }
            self.close()
        }
        timer = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func receiveHead() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data { self.buffer.append(data) }
            if let range = self.buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = self.buffer.subdata(in: self.buffer.startIndex..<range.lowerBound)
                let rest = self.buffer.subdata(in: range.upperBound..<self.buffer.endIndex)
                self.buffer = Data()
                self.handle(head: head, rest: rest)
            } else if self.buffer.count > maxHead {
                self.fail(431, "Hlavička požadavku je příliš dlouhá.")
            } else if isComplete || error != nil {
                self.close()
            } else {
                self.receiveHead()
            }
        }
    }

    private func handle(head data: Data, rest: Data) {
        guard let head = parseHead(data) else { return fail(400, "Nesrozumitelný požadavek.") }
        let auth = head.headers["authorization"] ?? ""
        guard auth.hasPrefix("Bearer "), constantTimeEqual(Array(auth.dropFirst(7).utf8), token) else {
            Registry.shared.logRejected(peer)
            return fail(401, "Špatný klíč.")
        }
        let path = head.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? head.path
        let prefix = "/v1/recordings/"
        switch head.method {
        case "GET" where path == "/v1/ping":
            respond(200, ["ok": true, "name": computerName, "count": store.entries.count])
        case "GET" where path == "/v1/recordings":
            let since = query(head.path)["since"].flatMap { Int($0) }
            respond(200, ["ok": true, "rev": store.rev, "recordings": store.changes(since: since)])
        case "GET" where path.hasPrefix(prefix):
            sendAudio(id: String(path.dropFirst(prefix.count)))
        case "DELETE" where path.hasPrefix(prefix):
            guard let uuid = UUID(uuidString: String(path.dropFirst(prefix.count))) else { return fail(400, "Špatné označení nahrávky.") }
            guard store.delete(id: uuid.uuidString) else { return fail(404, "Mac tuhle nahrávku nemá.") }
            log("\(peer): smazáno v telefonu, přesunuto do Smazané: \(store.entry(for: uuid.uuidString)?.file ?? "")")
            respond(200, ["ok": true])
        case "PUT" where path.hasPrefix(prefix):
            beginUpload(head, id: String(path.dropFirst(prefix.count)), rest: rest)
        case "PATCH" where path.hasPrefix(prefix), "POST" where path.hasPrefix(prefix):   // POST: Android neumí PATCH
            let id = String(path.dropFirst(prefix.count))
            readSmallBody(head, rest: rest) { [weak self] body in self?.updateMeta(id: id, body: body) }
        default:
            fail(404, "Neznámá adresa.")
        }
    }

    private func query(_ path: String) -> [String: String] {
        guard let q = path.split(separator: "?", maxSplits: 1).dropFirst().first else { return [:] }
        var result: [String: String] = [:]
        for pair in q.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { result[String(kv[0])] = String(kv[1]).removingPercentEncoding }
        }
        return result
    }

    // MARK: Stažení zvuku (pro druhý telefon)

    private func sendAudio(id rawID: String) {
        guard let uuid = UUID(uuidString: rawID) else { return fail(400, "Špatné označení nahrávky.") }
        guard let entry = store.entry(for: uuid.uuidString), entry.deleted != true else { return fail(404, "Mac tuhle nahrávku nemá.") }
        let url = store.audioURL(entry)
        guard let handle = try? FileHandle(forReadingFrom: url),
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64
        else { return fail(404, "Soubor na Macu chybí.") }
        let head = "HTTP/1.1 200 OK\r\n"
            + "Content-Type: audio/mp4\r\n"
            + "Content-Length: \(size)\r\n"
            + "X-Recorder-SHA256: \(entry.sha256)\r\n"
            + "Cache-Control: no-store\r\n"
            + "Connection: close\r\n\r\n"
        timer?.cancel()
        arm(bodyTimeout)
        var sent: Int64 = 0
        func next() {
            guard !closed else { try? handle.close(); return }
            let chunk = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
            if chunk.isEmpty || sent >= size {
                try? handle.close()
                connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { [weak self] _ in self?.close() })
                arm(10)
                return
            }
            sent += Int64(chunk.count)
            connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
                guard let self, !self.closed else { try? handle.close(); return }
                if error != nil {
                    try? handle.close()
                    self.close()
                } else {
                    self.arm(bodyTimeout)
                    next()
                }
            })
        }
        connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
            guard let self, !self.closed else { try? handle.close(); return }
            if error != nil {
                try? handle.close()
                self.close()
            } else {
                next()
            }
        })
    }

    private func beginUpload(_ head: RequestHead, id rawID: String, rest: Data) {
        guard let uuid = UUID(uuidString: rawID) else { return fail(400, "Špatné označení nahrávky.") }
        if head.headers["transfer-encoding"] != nil { return fail(501, "Posílejte s Content-Length.") }
        guard let lengthText = head.headers["content-length"], let length = Int64(lengthText), length >= 0 else {
            return fail(411, "Chybí délka nahrávky.")
        }
        guard length > 0 else { return fail(400, "Nahrávka je prázdná.") }
        guard length <= maxBody else { return fail(413, "Nahrávka je příliš velká.") }
        guard let sha = head.headers["x-recorder-sha256"]?.lowercased(), sha.count == 64,
              sha.allSatisfy({ $0.isHexDigit })
        else { return fail(400, "Chybí kontrolní součet.") }
        let created = parseDate(head.headers["x-recorder-created"]) ?? Date()
        let duration = head.headers["x-recorder-duration"].flatMap(Double.init) ?? 0
        let title = head.headers["x-recorder-title"].flatMap { $0.removingPercentEncoding }

        let id = uuid.uuidString
        let temp = store.incoming.appendingPathComponent("\(id)-\(UUID().uuidString.prefix(8)).part")
        guard FileManager.default.createFile(atPath: temp.path, contents: nil),
              let file = try? FileHandle(forWritingTo: temp)
        else {
            log("Nejde vytvořit \(temp.path)")
            return fail(507, "Na Macu nejde nahrávku uložit.")
        }
        upload = Upload(id: id, sha256: sha, created: created, duration: duration, title: title, length: length, temp: temp, file: file)
        received = 0
        hasher = SHA256()

        if head.headers["expect"]?.lowercased() == "100-continue" {
            connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
        }
        arm(bodyTimeout)
        if !rest.isEmpty, !consume(rest) { return }
        if received == length { finishUpload() } else { receiveBody() }
    }

    /// Zapíše další kus těla. Vrací false, pokud už odpověděl chybou.
    private func consume(_ data: Data) -> Bool {
        guard let upload else { return false }
        guard received + Int64(data.count) <= upload.length else {
            fail(400, "Tělo je delší, než hlásí Content-Length.")
            return false
        }
        do {
            try upload.file.write(contentsOf: data)
        } catch {
            log("Zápis selhal: \(error.localizedDescription)")
            fail(507, "Na Macu nejde nahrávku uložit.")
            return false
        }
        hasher.update(data: data)
        received += Int64(data.count)
        return true
    }

    private func receiveBody() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed, let upload = self.upload else { return }
            if let data, !data.isEmpty {
                guard self.consume(data) else { return }
                self.arm(bodyTimeout)
            }
            if self.received == upload.length {
                self.finishUpload()
            } else if isComplete || error != nil {
                log("\(self.peer): spojení se přerušilo po \(self.received) z \(upload.length) B")
                self.close()
            } else {
                self.receiveBody()
            }
        }
    }

    private func finishUpload() {
        guard let upload else { return }
        timer?.cancel()
        try? upload.file.close()
        self.upload = nil
        let fm = FileManager.default
        let digest = hex(hasher.finalize())
        guard digest == upload.sha256 else {
            try? fm.removeItem(at: upload.temp)
            log("\(peer): nahrávka \(upload.id) dorazila poškozená")
            return fail(422, "Nahrávka dorazila poškozená.")
        }
        if let existing = store.entry(for: upload.id), existing.sha256 == digest {
            // Stejná nahrávka podruhé (telefon nedostal odpověď): jen případně srovnat název.
            try? fm.removeItem(at: upload.temp)
            var file = existing.file
            if existing.deleted == true || Store.phoneTitle(upload.title) != (existing.fullTitle ?? existing.title),
               let renamed = try? store.update(id: upload.id, title: upload.title) {
                file = renamed.file
            }
            return respond(200, ["ok": true, "file": file, "duplicate": true])
        }
        do {
            let (entry, replaced) = try store.commit(temp: upload.temp, id: upload.id, sha256: digest, size: upload.length,
                                                     created: upload.created, duration: upload.duration, title: upload.title)
            log("\(peer): \(replaced ? "nahrazeno" : "uloženo") \(entry.file) (\(upload.length) B, \(Int(upload.duration.rounded())) s)")
            respond(replaced ? 200 : 201, ["ok": true, "file": entry.file, "replaced": replaced])
        } catch {
            try? fm.removeItem(at: upload.temp)
            log("Uložení do \(store.folder.path) selhalo: \(error.localizedDescription)")
            fail(507, "Na Macu nejde nahrávku uložit: \(error.localizedDescription)")
        }
    }

    // MARK: Název, poznámky a značky

    /// Krátké tělo požadavku (JSON), nejvýš 1 MB.
    private func readSmallBody(_ head: RequestHead, rest: Data, then handler: @escaping (Data) -> Void) {
        guard let lengthText = head.headers["content-length"], let length = Int(lengthText), length >= 0 else {
            return fail(411, "Chybí délka.")
        }
        guard length <= 1024 * 1024 else { return fail(413, "Poznámky jsou příliš dlouhé.") }
        var body = rest
        func next() {
            if body.count >= length { return handler(body.prefix(length)) }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
                guard let self, !self.closed else { return }
                if let data { body.append(data) }
                if body.count >= length {
                    handler(body.prefix(length))
                } else if isComplete || error != nil {
                    self.close()
                } else {
                    next()
                }
            }
        }
        next()
    }

    private func updateMeta(id rawID: String, body: Data) {
        guard let uuid = UUID(uuidString: rawID) else { return fail(400, "Špatné označení nahrávky.") }
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return fail(400, "Čekám JSON s názvem.")
        }
        let title = json["title"] as? String
        let notes = json["notes"] as? String
        let marks = (json["marks"] as? [Any])?.compactMap { $0 as? String }
        do {
            guard let entry = try store.update(id: uuid.uuidString, title: title, notes: notes, marks: marks) else {
                return fail(404, "Mac tuhle nahrávku nemá.")
            }
            log("\(peer): upraveno \(entry.file)")
            respond(200, ["ok": true, "file": entry.file])
        } catch {
            log("Přejmenování selhalo: \(error.localizedDescription)")
            fail(507, "Na Macu nejde nahrávku přejmenovat: \(error.localizedDescription)")
        }
    }

    private func fail(_ status: Int, _ message: String) {
        respond(status, ["ok": false, "error": message])
    }

    private func respond(_ status: Int, _ body: [String: Any]) {
        guard !closed else { return }
        timer?.cancel()
        let json = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        let head = "HTTP/1.1 \(status) \(reason(status))\r\n"
            + "Content-Type: application/json; charset=utf-8\r\n"
            + "Content-Length: \(json.count)\r\n"
            + "Cache-Control: no-store\r\n"
            + "Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + json, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in self?.close() })
        // Kdyby klient odpověď nečetl, spojení se zavře nejpozději za 10 s.
        arm(10)
    }

    func close() {
        guard !closed else { return }
        closed = true
        timer?.cancel()
        if let upload {
            try? upload.file.close()
            try? FileManager.default.removeItem(at: upload.temp)
            self.upload = nil
        }
        connection.stateUpdateHandler = nil
        connection.cancel()
        Registry.shared.remove(self)
    }
}

// MARK: - Start

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

// Záznam (stdout z LaunchAgentu) nesmí růst donekonečna: nad 10 MB se při startu vyprázdní.
let logFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Recorder/server.log")
if let size = (try? FileManager.default.attributesOfItem(atPath: logFile.path))?[.size] as? Int, size > 10 * 1024 * 1024 {
    truncate(logFile.path, 0)
}

let config = loadConfig()
let store = Store(folder: config.folder, support: config.support)

let tls = NWProtocolTLS.Options()
guard let secIdentity = sec_identity_create(config.identity) else {
    log("Certifikát nejde použít pro TLS.")
    exit(78)
}
sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)

let tcp = NWProtocolTCP.Options()
tcp.noDelay = true
let parameters = NWParameters(tls: tls, tcp: tcp)
parameters.allowLocalEndpointReuse = true

let listener: NWListener
do {
    listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: config.port)!)
} catch {
    log("Nejde naslouchat na portu \(config.port): \(error)")
    exit(1)
}
listener.newConnectionHandler = { connection in
    guard Registry.shared.count < maxClients, Registry.shared.count(from: peerName(connection.endpoint)) < maxClientsPerPeer else {
        connection.cancel()
        return
    }
    let client = Client(connection: connection, store: store, token: config.token)
    Registry.shared.add(client)
    client.start()
}
listener.stateUpdateHandler = { state in
    switch state {
    case .ready:
        log("Recorder Server naslouchá na portu \(config.port), nahrávky ukládá do \(config.folder.path)")
    case .failed(let error):
        log("Naslouchání selhalo: \(error)")
        exit(1)
    default:
        break
    }
}
listener.start(queue: queue)

let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
signal(SIGTERM, SIG_IGN)
termSource.setEventHandler {
    log("Ukončuji server")
    exit(0)
}
termSource.resume()

dispatchMain()
