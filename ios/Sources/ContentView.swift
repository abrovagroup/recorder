import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var showConnection = false

    var body: some View {
        @Bindable var recorder = model.recorder
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Nápady")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Theme.text)
                Spacer()
                ConnectionPill { showConnection = true }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 4)

            RecordingList()
            RecorderPanel()
        }
        .background(Theme.background.ignoresSafeArea())
        .sheet(isPresented: $showConnection) {
            ConnectionSheet()
                .presentationDetents([.medium])
                .presentationBackground(Theme.surface)
        }
        .alert("Recorder nemá přístup k mikrofonu", isPresented: $recorder.microphoneDenied) {
            #if canImport(UIKit)
            Button("Otevřít Nastavení") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            #endif
            Button("Zavřít", role: .cancel) {}
        } message: {
            Text("Povol ho v Nastavení → Aplikace → Recorder → Mikrofon.")
        }
    }
}

// MARK: - Seznam nahrávek

struct RecordingList: View {
    @Environment(AppModel.self) private var model
    @State private var pendingDelete: Recording?

    private var days: [(title: String, items: [Recording])] {
        var result: [(title: String, items: [Recording])] = []
        for recording in model.library.recordings {
            let title = Format.day(recording.created)
            if result.last?.title == title {
                result[result.count - 1].items.append(recording)
            } else {
                result.append((title, [recording]))
            }
        }
        return result
    }

    var body: some View {
        if model.library.recordings.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "waveform")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Theme.tertiary)
                Text("Zatím tu nic není")
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                Text("Nahrávka se uloží v telefonu a hned, jak to půjde, i na Mac.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            List {
                ForEach(days, id: \.title) { day in
                    Section {
                        ForEach(day.items) { recording in
                            RecordingRow(recording: recording)
                                .listRowBackground(Theme.background)
                                .listRowSeparatorTint(Theme.hairline)
                                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                                .swipeActions(edge: .trailing) {
                                    // Bez role .destructive: ta by řádek schovala dřív, než se uživatel rozhodne.
                                    Button { requestDelete(recording) } label: {
                                        Label("Smazat", systemImage: "trash")
                                    }
                                    .tint(Theme.record)
                                }
                                .contextMenu {
                                    ShareLink(item: model.library.audioURL(for: recording.id),
                                              preview: SharePreview("Nápad \(Format.time(recording.created))")) {
                                        Label("Sdílet", systemImage: "square.and.arrow.up")
                                    }
                                    Button(role: .destructive) { requestDelete(recording) } label: {
                                        Label("Smazat z telefonu", systemImage: "trash")
                                    }
                                }
                        }
                    } header: {
                        Text(day.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.secondary)
                            .textCase(nil)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 6)
                            .background(Theme.background)
                            .listRowInsets(EdgeInsets())
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .animation(.default, value: model.library.recordings)
            .alert("Nahrávka ještě není na Macu", isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ), presenting: pendingDelete) { recording in
                Button("Smazat", role: .destructive) { model.delete(recording) }
                Button("Nechat", role: .cancel) {}
            } message: { _ in
                Text("Když ji teď smažeš, nebude ani v telefonu, ani na Macu.")
            }
        }
    }

    /// Nahrávka, která už je na Macu, se smaže hned. Jinak se zeptá.
    private func requestDelete(_ recording: Recording) {
        if recording.isUploaded {
            model.delete(recording)
        } else {
            pendingDelete = recording
        }
    }
}

struct RecordingRow: View {
    @Environment(AppModel.self) private var model
    let recording: Recording

    private var isCurrent: Bool { model.player.currentID == recording.id }
    private var isPlaying: Bool { isCurrent && model.player.isPlaying }
    private var playbackBlocked: Bool { model.recorder.state == .recording || model.recorder.state == .saving }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Button {
                    model.player.toggle(recording.id, url: model.library.audioURL(for: recording.id))
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Theme.raised))
                }
                .buttonStyle(.plain)
                .disabled(playbackBlocked)
                .opacity(playbackBlocked ? 0.4 : 1)
                .accessibilityLabel(isPlaying ? "Pozastavit přehrávání" : "Přehrát")

                VStack(alignment: .leading, spacing: 2) {
                    Text(Format.time(recording.created))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.text)
                    Text(Format.duration(recording.duration))
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 8)
                UploadBadge(recording: recording)
            }

            if isCurrent {
                PlaybackBar()
                    .padding(.leading, 54)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.2), value: isCurrent)
    }
}

struct PlaybackBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let player = model.player
        VStack(spacing: 2) {
            Slider(value: Binding(get: { player.position }, set: { player.seek(to: $0) }),
                   in: 0...max(player.duration, 0.1))
                .tint(Theme.text)
            HStack {
                Text(Format.duration(player.position))
                Spacer()
                Text("-" + Format.duration(max(0, player.duration - player.position)))
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(Theme.tertiary)
        }
    }
}

/// Stav nahrávky vůči Macu.
struct UploadBadge: View {
    @Environment(AppModel.self) private var model
    let recording: Recording

    var body: some View {
        Group {
            if recording.isUploaded {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.online.opacity(0.85))
                    .accessibilityLabel("Uloženo na Macu")
            } else if let progress = model.sync.progress[recording.id] {
                ZStack {
                    Circle().stroke(Theme.hairline, lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: max(0.04, progress))
                        .stroke(Theme.text, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 18, height: 18)
                .accessibilityLabel("Nahrává se na Mac")
            } else if model.sync.failures[recording.id] != nil {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(Theme.waiting)
                    .accessibilityLabel("Mac nahrávku odmítl, zkusí se znovu")
            } else {
                Image(systemName: "arrow.up.circle")
                    .foregroundStyle(Theme.tertiary)
                    .accessibilityLabel("Čeká na nahrání na Mac")
            }
        }
        .font(.system(size: 18))
        .frame(width: 24, height: 24)
    }
}

// MARK: - Spojení s Macem

struct ConnectionPill: View {
    @Environment(AppModel.self) private var model
    let action: () -> Void

    var body: some View {
        let status = ConnectionStatus(sync: model.sync)
        Button(action: action) {
            HStack(spacing: 7) {
                Circle()
                    .fill(status.color)
                    .frame(width: 7, height: 7)
                Text(status.short)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.text.opacity(0.85))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Capsule().fill(Theme.surface))
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(status.long)
        .accessibilityHint("Podrobnosti o spojení s Macem")
    }
}

struct ConnectionStatus {
    let color: Color
    let short: String
    let long: String

    @MainActor
    init(sync: Sync) {
        let pending = sync.pendingCount
        switch sync.link {
        case .notConfigured:
            color = Theme.tertiary
            short = "Bez Macu"
            long = "Aplikace nemá nastavené spojení s Macem. Nahraj ji znovu podpisovým skriptem."
        case .unknown, .searching:
            color = Theme.tertiary
            short = "Hledám Mac…"
            long = "Hledám \(sync.macName) v síti."
        case .online:
            if sync.isUploading || pending > 0 {
                color = Theme.waiting
                short = "Posílám na Mac"
                long = "Posílám na \(sync.macName): \(Format.recordings(pending))."
            } else {
                color = Theme.online
                short = "Vše na Macu"
                long = "Spojeno s \(sync.macName). Všechny nahrávky jsou na Macu."
            }
        case .offline:
            color = pending > 0 ? Theme.waiting : Theme.tertiary
            short = pending > 0 ? "Čeká \(pending)" : "Mac nedostupný"
            long = pending > 0
                ? "\(sync.macName) teď není k zastižení. \(Format.recordings(pending)) čeká v telefonu a pošle se, jakmile bude Mac dostupný."
                : "\(sync.macName) teď není k zastižení. Nahrávky se uloží v telefonu a pošlou se později."
        case .wrongCertificate:
            color = Theme.record
            short = "Jiný Mac"
            long = "Na adrese Macu odpovídá server s jiným certifikátem. Aplikaci je potřeba znovu podepsat a nahrát."
        case .unauthorized:
            color = Theme.record
            short = "Mac odmítl klíč"
            long = "Mac nepřijal klíč aplikace. Aplikaci je potřeba znovu podepsat a nahrát."
        }
    }
}

struct ConnectionSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sync = model.sync
        let status = ConnectionStatus(sync: sync)
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Circle().fill(status.color).frame(width: 10, height: 10)
                Text(sync.macName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.text)
            }
            Text(status.long)
                .font(.body)
                .foregroundStyle(Theme.text.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                detail("V telefonu", Format.recordings(model.library.recordings.count))
                detail("Čeká na Mac", sync.pendingCount == 0 ? "nic" : Format.recordings(sync.pendingCount))
                if let last = sync.lastContact {
                    detail("Naposledy spojeno", last.formatted(.relative(presentation: .named).locale(Locale(identifier: "cs_CZ"))))
                }
                detail("Na Macu", "Dokumenty → Recorder")
            }

            Text("Doma a v kanceláři jde spojení přes Wi-Fi, odjinud přes Tailscale (v telefonu musí být zapnutý).")
                .font(.footnote)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            Button {
                sync.resume()
            } label: {
                Text(sync.link == .searching ? "Hledám…" : "Zkusit znovu")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.background)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Capsule().fill(Theme.text))
            }
            .buttonStyle(PressScale())
            .disabled(sync.link == .searching || sync.link == .notConfigured)
        }
        .padding(24)
    }

    private func detail(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.secondary)
            Spacer()
            Text(value).foregroundStyle(Theme.text)
        }
        .font(.subheadline)
    }
}
