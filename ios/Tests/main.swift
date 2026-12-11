// Zkouška bez iPhonu: síťová část aplikace proti skutečnému serveru a skládání úseků nahrávky.
// Spouští ios/Tests/run.sh (nastaví REC_PORT, REC_TOKEN, REC_PIN, REC_FOLDER, REC_WORK).
import AVFoundation
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let env = ProcessInfo.processInfo.environment
let port = Int(env["REC_PORT"]!)!
let token = env["REC_TOKEN"]!
let pin = env["REC_PIN"]!
let folder = URL(fileURLWithPath: env["REC_FOLDER"]!)
let work = URL(fileURLWithPath: env["REC_WORK"]!)

var failures = 0
func check(_ condition: Bool, _ name: String) {
    print(condition ? "ok    \(name)" : "CHYBA \(name)")
    if !condition { failures += 1 }
}

func config(hosts: [String] = ["127.0.0.1"], token: String = token, pin: String = pin) -> AppConfig {
    AppConfig(hosts: hosts, port: port, token: token, pin: pin, name: "Zkušební Mac")
}

/// Úsek s tónem dané délky, zapsaný stejně jako v telefonu (AAC v m4a).
func makeTone(_ url: URL, seconds: Double, frequency: Double) throws {
    let rate = 44_100.0
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: rate,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 96_000,
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
    let frames = AVAudioFrameCount(seconds * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    let samples = buffer.floatChannelData![0]
    for i in 0..<Int(frames) { samples[i] = Float(0.3 * sin(2 * .pi * frequency * Double(i) / rate)) }
    try file.write(from: buffer)
}

func files() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
}

func tagNames(_ name: String) -> [String] {
    ((try? folder.appendingPathComponent(name).resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []).sorted()
}

func notesName(_ name: String) -> String {
    (name as NSString).deletingPathExtension + ".txt"
}

func titleOnly(_ title: String?) -> RecordingMeta {
    RecordingMeta(title: title, notes: "", marks: [])
}

func meta(for url: URL, id: UUID = UUID(), created: Date) throws -> UploadMeta {
    let hash = try FileHash.sha256(of: url)
    return UploadMeta(id: id, created: created, duration: 3.5, sha256: hash.hex)
}

func run() async {
    let fm = FileManager.default
    let parts = work.appendingPathComponent("parts")
    try! fm.createDirectory(at: parts, withIntermediateDirectories: true)

    // --- Skládání úseků
    let a = parts.appendingPathComponent("1.m4a"), b = parts.appendingPathComponent("2.m4a"), c = parts.appendingPathComponent("3.m4a")
    try! makeTone(a, seconds: 1.0, frequency: 440)
    try! makeTone(b, seconds: 0.5, frequency: 660)
    try! makeTone(c, seconds: 2.0, frequency: 550)
    let broken = parts.appendingPathComponent("4.m4a")
    try! Data(repeating: 0x42, count: 5000).write(to: broken)   // úsek rozepsaný při pádu

    let durationA = await AudioMerge.duration(of: a)
    check(durationA != nil && abs(durationA! - 1.0) < 0.1, "délka úseku (\(durationA ?? -1) s)")
    check(await AudioMerge.duration(of: broken) == nil, "poškozený úsek se pozná")

    let merged = work.appendingPathComponent("merged.m4a")
    do {
        let total = try await AudioMerge.merge([a, b, broken, c], into: merged)
        let measured = await AudioMerge.duration(of: merged) ?? -1
        check(abs(total - 3.5) < 0.15, "tři úseky složené do jedné nahrávky (\(String(format: "%.2f", total)) s)")
        check(abs(measured - total) < 0.05, "složená nahrávka jde přečíst (\(String(format: "%.2f", measured)) s)")
    } catch {
        check(false, "skládání úseků: \(error)")
    }
    let single = work.appendingPathComponent("single.m4a")
    let singleDuration = try? await AudioMerge.merge([b], into: single)
    check(singleDuration != nil && fm.fileExists(atPath: b.path), "jeden úsek se jen zkopíruje")
    do {
        _ = try await AudioMerge.merge([broken], into: work.appendingPathComponent("empty.m4a"))
        check(false, "prázdná nahrávka se neuloží")
    } catch AudioMergeError.nothingToSave {
        check(true, "prázdná nahrávka se neuloží")
    } catch {
        check(false, "prázdná nahrávka: \(error)")
    }

    // --- Spojení
    let client = MacClient(config: config(hosts: ["10.255.255.1", "127.0.0.1"]))
    let started = Date()
    let host = try? await client.findHost(timeout: 4)
    check(host == "127.0.0.1", "závod adres najde Mac (\(host ?? "nic"))")
    check(Date().timeIntervalSince(started) < 2, "a nečeká na nedostupnou adresu")

    let created = ISO8601DateFormatter().date(from: "2026-12-10T20:30:12Z")!
    let id = UUID()
    let upload = try! meta(for: merged, id: id, created: created)
    let progress = ProgressBox()
    do {
        let result = try await client.upload(file: merged, meta: upload, host: "127.0.0.1") { progress.set($0) }
        let name = result.file
        check(result.isNew, "Mac pozná novou nahrávku")
        let local = DateFormatter()
        local.dateFormat = "yyyy-MM-dd HH.mm"
        check(name == "\(local.string(from: created)).m4a", "nahrání, jméno podle času nahrávky (\(name))")
        let stored = try? Data(contentsOf: folder.appendingPathComponent(name))
        check(stored == (try? Data(contentsOf: merged)), "na Macu je přesně stejný soubor")
        check(progress.value == 1, "průběh nahrávání dojde na 100 %")
        let attributes = try? fm.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
        check((attributes?[.modificationDate] as? Date).map { abs($0.timeIntervalSince(created)) < 1 } ?? false,
              "soubor má datum nahrávky")
    } catch {
        check(false, "nahrání: \(error)")
    }

    do {
        let again = try await client.upload(file: merged, meta: upload, host: "127.0.0.1") { _ in }
        check(files().count == 1 && again.file == files().first && !again.isNew, "opakované nahrání nevytvoří kopii")
    } catch {
        check(false, "opakované nahrání: \(error)")
    }

    do {
        let second = try meta(for: single, created: created)
        let name = try await client.upload(file: single, meta: second, host: "127.0.0.1") { _ in }.file
        check(name.hasSuffix(" (2).m4a"), "dvě nahrávky ve stejné minutě (\(name))")
    } catch {
        check(false, "druhá nahrávka: \(error)")
    }

    do {
        var titled = try meta(for: c, created: created)
        titled.title = "Nápad na web: verze 2/3"
        let name = try await client.upload(file: c, meta: titled, host: "127.0.0.1") { _ in }.file
        check(name.hasSuffix(" Nápad na web verze 2 3.m4a"), "název v jménu souboru, bez / a : (\(name))")
        let renamedName = try await client.updateMeta(id: titled.id, meta: titleOnly("Úplně jiný název"), host: "127.0.0.1")
        check(renamedName.hasSuffix(" Úplně jiný název.m4a") && files().contains(renamedName) && !files().contains(name),
              "přejmenování na Macu (\(renamedName))")
        let cleared = try await client.updateMeta(id: titled.id, meta: titleOnly(nil), host: "127.0.0.1")
        check(!cleared.contains("název") && files().contains(cleared), "smazaný název vrátí jméno jen s datem (\(cleared))")
        _ = try await client.updateMeta(id: titled.id, meta: titleOnly("Zpátky"), host: "127.0.0.1")
        // Stejné id, jiný obsah (donahráno v telefonu): Mac nahradí soubor, jméno zůstane.
        let count = files().count
        var longer = try meta(for: merged, id: titled.id, created: created)
        longer.title = "Zpátky"
        let replaced = try await client.upload(file: merged, meta: longer, host: "127.0.0.1") { _ in }
        let replacedName = replaced.file
        check(replacedName.hasSuffix(" Zpátky.m4a") && files().count == count && !replaced.isNew
              && (try? Data(contentsOf: folder.appendingPathComponent(replacedName))) == (try? Data(contentsOf: merged)),
              "donahraná nahrávka nahradí soubor (\(replacedName))")
        do {
            _ = try await client.updateMeta(id: UUID(), meta: titleOnly("x"), host: "127.0.0.1")
            check(false, "přejmenování neznámé nahrávky")
        } catch MacClientError.rejected(let status, _) {
            check(status == 404, "přejmenování neznámé nahrávky: 404")
        }

        // Poznámky → „<jméno>.txt“ vedle nahrávky, značky → štítky Finderu.
        let notesText = "Zavolat Petrovi\nve čtvrtek: cena 2/3"
        let noted = try await client.updateMeta(id: titled.id, meta: RecordingMeta(title: "Zpátky", notes: notesText, marks: ["star", "red", "nesmysl"]),
                                                host: "127.0.0.1")
        let txt = notesName(noted)
        let written = try? String(contentsOf: folder.appendingPathComponent(txt), encoding: .utf8)
        check(noted == replacedName && written == notesText + "\n", "poznámky v souboru vedle nahrávky (\(txt))")
        let tags = tagNames(noted)
        check(tags.count == 2 && tags.contains("Hvězdička") && tagNames(txt) == tags, "značky jako štítky Finderu (\(tags.joined(separator: ", ")))")
        let moved = try await client.updateMeta(id: titled.id, meta: RecordingMeta(title: "Jinam", notes: notesText, marks: ["star", "red"]),
                                                host: "127.0.0.1")
        check(files().contains(notesName(moved)) && !files().contains(txt) && tagNames(moved) == tags,
              "poznámky a štítky jdou s přejmenovanou nahrávkou (\(notesName(moved)))")
        var appended = try meta(for: a, id: titled.id, created: created)
        appended.title = "Jinam"
        let afterAppend = try await client.upload(file: a, meta: appended, host: "127.0.0.1") { _ in }
        check(afterAppend.file == moved && !afterAppend.isNew && tagNames(moved) == tags && files().contains(notesName(moved)),
              "po donahrání zůstanou poznámky i štítky")
        let bare = try await client.updateMeta(id: titled.id, meta: titleOnly("Zpátky"), host: "127.0.0.1")
        check(!files().contains { $0.hasSuffix(".txt") } && tagNames(bare).isEmpty, "bez poznámek a značek žádný .txt ani štítky")
    } catch {
        check(false, "názvy a přejmenování: \(error)")
    }

    do {
        let bad = UploadMeta(id: UUID(), created: created, duration: 1, sha256: String(repeating: "0", count: 64))
        _ = try await client.upload(file: single, meta: bad, host: "127.0.0.1") { _ in }
        check(false, "poškozená nahrávka se odmítne")
    } catch let error as MacClientError {
        if case .rejected(let status, _) = error { check(status == 422, "poškozená nahrávka se odmítne (422)") }
        else { check(false, "poškozená nahrávka: \(error)") }
    } catch {
        check(false, "poškozená nahrávka: \(error)")
    }
    check(files().count == 3, "po odmítnutí nezůstal na Macu žádný soubor navíc")

    // Velký soubor (20 MB) dorazí celý.
    let big = work.appendingPathComponent("big.m4a")
    var bytes = Data(count: 20 * 1024 * 1024)
    bytes.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
    try! bytes.write(to: big)
    do {
        let name = try await client.upload(file: big, meta: try meta(for: big, created: Date()), host: "127.0.0.1") { _ in }.file
        check((try? Data(contentsOf: folder.appendingPathComponent(name))) == bytes, "20 MB dorazí beze změny")
    } catch {
        check(false, "velký soubor: \(error)")
    }

    let wrongKey = MacClient(config: config(token: String(repeating: "a", count: 64)))
    do {
        _ = try await wrongKey.findHost(timeout: 3)
        check(false, "špatný klíč se pozná")
    } catch {
        check((error as? MacClientError) == .unauthorized, "špatný klíč se pozná")
    }

    let wrongPin = MacClient(config: config(pin: String(repeating: "0", count: 64)))
    do {
        _ = try await wrongPin.findHost(timeout: 3)
        check(false, "cizí certifikát se odmítne")
    } catch {
        check((error as? MacClientError) == .wrongCertificate, "cizí certifikát se odmítne")
    }

    let nobody = MacClient(config: AppConfig(hosts: ["127.0.0.1"], port: port + 1, token: token, pin: pin, name: "x"))
    let none = try? await nobody.findHost(timeout: 2)
    check(none == nil, "vypnutý Mac: žádná adresa")

    // --- Knihovna a synchronizace jako v aplikaci
    let libraryDir = work.appendingPathComponent("library")
    let before = files().count
    let (library, sync) = await MainActor.run { () -> (Library, Sync) in
        let library = Library(directory: libraryDir)
        return (library, Sync(library: library, config: config(hosts: ["10.255.255.1", "localhost", "127.0.0.1"])))
    }
    var ownIDs: [UUID] = []
    for (index, source) in [a, c].enumerated() {
        let recordingID = UUID()
        ownIDs.append(recordingID)
        try! await MainActor.run {
            let target = library.audioURL(for: recordingID)
            try FileManager.default.copyItem(at: source, to: target)
            let hash = try FileHash.sha256(of: target)
            try library.add(Recording(id: recordingID, created: Date().addingTimeInterval(Double(index) * 90),
                                      duration: 1, size: hash.size, sha256: hash.hex))
        }
    }
    let own = ownIDs
    let pendingBefore = await MainActor.run { library.pending.count }
    check(pendingBefore == 2, "dvě nahrávky čekají")
    await sync.run()
    let (pendingAfter, link, names) = await MainActor.run {
        (library.pending.count, sync.link, own.compactMap { library.recording($0)?.remoteName })
    }
    check(pendingAfter == 0 && link == .online, "synchronizace poslala obě nahrávky")
    check(files().count == before + 2 && names.count == 2, "na Macu přibyly dvě (\(names.joined(separator: ", ")))")
    let (reloaded, total) = await MainActor.run { (Library(directory: libraryDir).recordings, library.recordings.count) }
    check(reloaded.count == total && total == files().count && reloaded.allSatisfy(\.isOnMac),
          "stav nahrání přežije restart aplikace, v telefonu je i všechno ostatní z Macu (\(total))")

    // Přejmenování v aplikaci → soubor na Macu se přejmenuje.
    let first = await MainActor.run { library.recording(own[0])! }
    let oldName = first.remoteName!
    await MainActor.run { library.rename(first.id, to: "  Schůzka s Petrem  ") }
    check(await MainActor.run { library.pending.count } == 1, "přejmenovaná nahrávka čeká na Mac")
    await sync.run()
    let renamed = await MainActor.run { library.recording(first.id)! }
    check(renamed.remoteName?.hasSuffix(" Schůzka s Petrem.m4a") == true && !files().contains(oldName)
          && files().contains(renamed.remoteName!) && !renamed.needsSync,
          "přejmenování se promítne na Mac (\(renamed.remoteName ?? "nic"))")

    // Poznámky a značka z aplikace → .txt a štítek na Macu.
    await MainActor.run {
        library.setNotes(first.id, "Poznámka z telefonu")
        library.toggleMark(first.id, .idea)
    }
    check(await MainActor.run { library.pending.count } == 1, "poznámky a značka čekají na Mac")
    await sync.run()
    let annotated = await MainActor.run { library.recording(first.id)! }
    let annotatedNotes = try? String(contentsOf: folder.appendingPathComponent(notesName(annotated.remoteName ?? "-")), encoding: .utf8)
    check(!annotated.needsSync && annotatedNotes == "Poznámka z telefonu\n" && tagNames(annotated.remoteName ?? "-") == ["Nápad"],
          "poznámky a značka dorazí na Mac")
    await MainActor.run { library.rename(first.id, to: "Schůzka s Petrem a Janou") }
    await sync.run()
    let renamedWithNotes = await MainActor.run { library.recording(first.id)! }
    check(files().contains(notesName(renamedWithNotes.remoteName ?? "-")) && !files().contains(notesName(annotated.remoteName ?? "-")),
          "přejmenování v aplikaci vezme poznámky s sebou")

    // Donahrání: nový zvuk se stejným id → Mac nahradí obsah téhož souboru.
    let countBefore = files().count
    let extended = work.appendingPathComponent("extended.m4a")
    let firstAudio = await MainActor.run { library.audioURL(for: first.id) }
    _ = try? await AudioMerge.merge([firstAudio, b], into: extended)
    let extendedHash = try! FileHash.sha256(of: extended)
    try! await MainActor.run {
        try library.replaceAudio(first.id, with: extended, duration: 1.5, size: extendedHash.size, sha256: extendedHash.hex)
    }
    check(await MainActor.run { library.recording(first.id)!.needsUpload }, "donahraná nahrávka čeká na Mac")
    await sync.run()
    let afterAppend = await MainActor.run { library.recording(first.id)! }
    let onMac = try? Data(contentsOf: folder.appendingPathComponent(afterAppend.remoteName ?? "-"))
    check(!afterAppend.needsSync && files().count == countBefore && afterAppend.remoteName == renamedWithNotes.remoteName
          && tagNames(afterAppend.remoteName ?? "-") == ["Nápad"]
          && onMac == (try? Data(contentsOf: firstAudio)),
          "donahraná verze nahradí soubor na Macu, žádná kopie")

    // --- Dva telefony téhož uživatele (iPhone a Android) se synchronizují přes Mac.
    let (other, otherSync) = await MainActor.run { () -> (Library, Sync) in
        let library = Library(directory: work.appendingPathComponent("other-phone"))
        return (library, Sync(library: library, config: config()))
    }
    await otherSync.run()
    let copied = await MainActor.run { other.recording(first.id) }
    let sameAudio = await MainActor.run { (try? Data(contentsOf: other.audioURL(for: first.id))) == (try? Data(contentsOf: library.audioURL(for: first.id))) }
    check(copied?.title == "Schůzka s Petrem a Janou" && copied?.notes == "Poznámka z telefonu" && copied?.marks == [.idea]
          && copied?.needsSync == false && sameAudio,
          "druhý telefon si stáhne nahrávky i s názvem, poznámkami a značkami")
    let otherCount = await MainActor.run { other.recordings.count }
    check(otherCount >= 2, "druhý telefon má všechny nahrávky z Macu (\(otherCount))")

    // Souběžné úpravy: tady název, v druhém telefonu poznámky → obojí zůstane.
    await MainActor.run {
        library.rename(first.id, to: "Porada")
        other.setNotes(first.id, "Doplněno v druhém telefonu")
        other.toggleMark(first.id, .robot)
    }
    await otherSync.run()
    await sync.run()
    await otherSync.run()
    let mergedHere = await MainActor.run { library.recording(first.id)! }
    let mergedThere = await MainActor.run { other.recording(first.id)! }
    check(mergedHere.title == "Porada" && mergedHere.notes == "Doplněno v druhém telefonu" && mergedHere.marks == [.idea, .robot]
          && mergedThere.meta == mergedHere.meta && !mergedHere.needsSync && !mergedThere.needsSync,
          "souběžné úpravy ze dvou telefonů se spojí (\(mergedThere.title ?? "-"), \(mergedThere.marks.map(\.rawValue)))")

    // Nová nahrávka v druhém telefonu → objeví se tady.
    let fromOther = UUID()
    try! await MainActor.run {
        let target = other.audioURL(for: fromOther)
        try FileManager.default.copyItem(at: b, to: target)
        let hash = try FileHash.sha256(of: target)
        try other.add(Recording(id: fromOther, created: Date().addingTimeInterval(300), duration: 0.5, size: hash.size,
                                sha256: hash.hex, title: "Z Androidu", marks: [.green], notes: "Ahoj"))
    }
    await otherSync.run()
    await sync.run()
    let arrived = await MainActor.run { library.recording(fromOther) }
    check(arrived?.title == "Z Androidu" && arrived?.marks == [.green] && arrived?.notes == "Ahoj" && arrived?.needsSync == false,
          "nová nahrávka z druhého telefonu se objeví i tady")

    // Donahrání tady → druhý telefon dostane novou verzi.
    let longerHere = work.appendingPathComponent("longer-here.m4a")
    let arrivedAudio = await MainActor.run { library.audioURL(for: fromOther) }
    _ = try? await AudioMerge.merge([arrivedAudio, a], into: longerHere)
    let longerHash = try! FileHash.sha256(of: longerHere)
    try! await MainActor.run {
        try library.replaceAudio(fromOther, with: longerHere, duration: 1.5, size: longerHash.size, sha256: longerHash.hex)
    }
    await sync.run()
    await otherSync.run()
    let otherVersion = await MainActor.run { other.recording(fromOther) }
    let otherData = await MainActor.run { try? Data(contentsOf: other.audioURL(for: fromOther)) }
    let hereData = await MainActor.run { try? Data(contentsOf: library.audioURL(for: fromOther)) }
    check(otherVersion?.sha256 == longerHash.hex && otherData == hereData && otherVersion?.needsSync == false
          && otherVersion?.notes == "Ahoj",
          "donahraná verze dorazí do druhého telefonu")

    // Smazání v druhém telefonu → zmizí i tady, na Macu je ve Smazané.
    let doomedName = await MainActor.run { library.recording(fromOther)?.remoteName ?? "-" }
    await MainActor.run { other.delete(fromOther) }
    await otherSync.run()
    await sync.run()
    let trash = folder.appendingPathComponent("Smazané")
    let trashed = (try? fm.contentsOfDirectory(atPath: trash.path)) ?? []
    check(await MainActor.run { library.recording(fromOther) == nil } && !files().contains(doomedName) && trashed.contains(doomedName)
          && trashed.contains(notesName(doomedName)),
          "smazání v druhém telefonu smaže i tady, na Macu je ve Smazané (\(trashed.joined(separator: ", ")))")
    await sync.run()
    check(await MainActor.run { library.recording(fromOther) == nil && other.recording(fromOther) == nil },
          "smazaná se znovu nestáhne")

    // Popis z první verze aplikace (bez uploadedSHA) se načte jako nahraný.
    let legacyID = UUID()
    let legacy = """
    {"id":"\(legacyID.uuidString)","created":"2026-12-10T20:00:00Z","duration":3,"size":10,"sha256":"abc",
     "uploadedAt":"2026-12-10T20:01:00Z","remoteName":"2026-12-10 21.00.m4a"}
    """
    let legacyDir = work.appendingPathComponent("legacy")
    try! fm.createDirectory(at: legacyDir, withIntermediateDirectories: true)
    try! Data(legacy.utf8).write(to: legacyDir.appendingPathComponent("\(legacyID.uuidString).json"))
    try! Data("x".utf8).write(to: legacyDir.appendingPathComponent("\(legacyID.uuidString).m4a"))
    // Druhá verze aplikace: hvězdička a název na Macu.
    let starredID = UUID()
    let starred = """
    {"id":"\(starredID.uuidString)","created":"2026-12-10T21:00:00Z","duration":3,"size":10,"sha256":"def","title":"Starý",
     "starred":true,"uploadedSHA":"def","remoteTitle":"Starý","remoteName":"2026-12-10 22.00 Starý.m4a"}
    """
    try! Data(starred.utf8).write(to: legacyDir.appendingPathComponent("\(starredID.uuidString).json"))
    try! Data("y".utf8).write(to: legacyDir.appendingPathComponent("\(starredID.uuidString).m4a"))
    let legacyLoaded = await MainActor.run { Library(directory: legacyDir).recordings }
    let first1 = legacyLoaded.first { $0.id == legacyID }, second1 = legacyLoaded.first { $0.id == starredID }
    check(legacyLoaded.count == 2 && first1?.isOnMac == true && first1?.needsSync == false && first1?.marks.isEmpty == true,
          "nahrávky z první verze se načtou a neposílají znovu")
    check(second1?.marks == [.star] && second1?.remoteMeta?.title == "Starý" && second1?.needsUpload == false && second1?.needsMetaSync == true,
          "hvězdička z dřívější verze je značka a pošle se na Mac jen jako změna")

    // Synchronizace bez Macu: nic se neztratí, nahrávka čeká.
    let (offlineLibrary, offlineSync) = await MainActor.run { () -> (Library, Sync) in
        let dir = work.appendingPathComponent("offline")
        let library = Library(directory: dir)
        return (library, Sync(library: library, config: AppConfig(hosts: ["127.0.0.1"], port: port + 1, token: token, pin: pin, name: "x")))
    }
    try! await MainActor.run {
        let recordingID = UUID()
        try FileManager.default.copyItem(at: b, to: offlineLibrary.audioURL(for: recordingID))
        let hash = try FileHash.sha256(of: offlineLibrary.audioURL(for: recordingID))
        try offlineLibrary.add(Recording(id: recordingID, created: Date(), duration: 0.5, size: hash.size, sha256: hash.hex))
    }
    await offlineSync.run()
    let (offlinePending, offlineLink) = await MainActor.run { (offlineLibrary.pending.count, offlineSync.link) }
    check(offlinePending == 1 && offlineLink == .offline, "bez Macu nahrávka počká v telefonu")
}

final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Double = 0
    var value: Double { lock.withLock { stored } }
    func set(_ v: Double) { lock.withLock { stored = max(stored, v) } }
}

await run()
print(failures == 0 ? "\nVšechno v pořádku." : "\n\(failures) zkoušek selhalo.")
exit(failures == 0 ? 0 : 1)
