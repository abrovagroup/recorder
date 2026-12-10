import AVFoundation
import Foundation

enum AudioMergeError: LocalizedError {
    case nothingToSave
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .nothingToSave: return "Nahrávka je prázdná."
        case .exportFailed(let reason): return "Nahrávku se nepodařilo složit: \(reason)"
        }
    }
}

/// Každý úsek mezi pauzami je samostatný soubor (při pauze se uzavře, takže ho neztratí ani pád aplikace).
/// Po dokončení se úseky složí do jedné nahrávky.
enum AudioMerge {
    /// Délka souboru, nebo nil, pokud není čitelný (např. úsek rozepsaný při pádu aplikace).
    static func duration(of url: URL) async -> TimeInterval? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
              let duration = try? await asset.load(.duration), duration.isNumeric
        else { return nil }
        let seconds = duration.seconds
        return seconds > 0 ? seconds : nil
    }

    /// Složí čitelné úseky v daném pořadí do `output` (m4a) a vrátí délku výsledku.
    /// Úseky nemaže; `output` nesmí existovat.
    static func merge(_ parts: [URL], into output: URL) async throws -> TimeInterval {
        // Asset musí žít až do konce exportu, stopa na něj drží jen slabý odkaz.
        var readable: [(url: URL, asset: AVURLAsset, track: AVAssetTrack, duration: CMTime)] = []
        for url in parts {
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
                  let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0
            else { continue }
            readable.append((url, asset, track, duration))
        }
        guard !readable.isEmpty else { throw AudioMergeError.nothingToSave }

        if readable.count == 1 {
            try FileManager.default.copyItem(at: readable[0].url, to: output)
            return readable[0].duration.seconds
        }

        let composition = AVMutableComposition()
        guard let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw AudioMergeError.exportFailed("zvuková stopa")
        }
        var cursor = CMTime.zero
        for part in readable {
            try target.insertTimeRange(CMTimeRange(start: .zero, duration: part.duration), of: part.track, at: cursor)
            cursor = cursor + part.duration
        }

        // Bez překódování, když to jde; jinak AAC znovu.
        var lastError = "neznámá chyba"
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A] {
            guard let export = AVAssetExportSession(asset: composition, presetName: preset) else { continue }
            try? FileManager.default.removeItem(at: output)
            do {
                try await export.export(to: output, as: .m4a)
                if let seconds = await duration(of: output) {
                    withExtendedLifetime(readable) {}
                    return seconds
                }
                lastError = "výsledek nejde přečíst"
            } catch {
                lastError = error.localizedDescription
            }
        }
        withExtendedLifetime(readable) {}
        try? FileManager.default.removeItem(at: output)
        throw AudioMergeError.exportFailed(lastError)
    }
}
