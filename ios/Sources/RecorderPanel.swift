import SwiftUI

/// Spodní část obrazovky: velké tlačítko, a když se nahrává, čas, hlasitost, Zahodit a Uložit.
struct RecorderPanel: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDiscard = false

    private var recorder: Recorder { model.recorder }
    private var active: Bool { recorder.state != .idle }

    var body: some View {
        VStack(spacing: 0) {
            if active { meter }
            if let notice = recorder.notice {
                noticeView(notice)
            } else if !active, let status = SyncStatus(sync: model.sync) {
                statusView(status)
            }
            controls
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(panelBackground)
        .animation(.spring(duration: 0.35, bounce: 0.15), value: active)
        .animation(.easeOut(duration: 0.2), value: recorder.notice)
        .modifier(Feedback(state: recorder.state))
        .confirmationDialog(recorder.appendingTo == nil ? "Zahodit tuhle nahrávku?" : "Zahodit, co jsi donahrál?",
                            isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Zahodit", role: .destructive) { recorder.discard() }
            Button("Nechat", role: .cancel) {}
        }
    }

    private var meter: some View {
        VStack(spacing: 4) {
            if let id = recorder.appendingTo, let target = model.library.recording(id) {
                Text("Donahrávání k \(target.title ?? Format.time(target.created))")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .padding(.bottom, 10)
            }
            LevelMeter(levels: recorder.levels, live: recorder.state == .recording)
                .frame(height: 40)
                .padding(.bottom, 12)
            Text(Format.duration(recorder.elapsed))
                .font(.system(size: 52, weight: .light))
                .monospacedDigit()
                .foregroundStyle(recorder.state == .recording ? Theme.text : Theme.secondary)
                .contentTransition(.numericText())
                .accessibilityLabel("Délka \(Format.duration(recorder.elapsed))")
            Text(stateText)
                .font(.subheadline)
                .foregroundStyle(Theme.secondary)
        }
        .padding(.bottom, 18)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func noticeView(_ notice: String) -> some View {
        Text(notice)
            .font(.footnote)
            .foregroundStyle(Theme.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8)
            .padding(.bottom, 16)
            .onTapGesture { recorder.notice = nil }
            .task(id: notice) {
                try? await Task.sleep(for: .seconds(8))
                if recorder.notice == notice { recorder.notice = nil }
            }
    }

    private func statusView(_ status: SyncStatus) -> some View {
        Button { model.sync.resume() } label: {
            Text(status.text)
                .font(.footnote)
                .foregroundStyle(status.problem ? Theme.waiting : Theme.tertiary)
                .multilineTextAlignment(.center)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.bottom, 16)
        .accessibilityHint("Zkusit poslat hned")
    }

    private var controls: some View {
        let busy = !active || recorder.state == .saving
        return HStack(alignment: .center) {
            SideButton(symbol: "trash", title: "Zahodit") { confirmDiscard = true }
                .opacity(active ? 1 : 0)
                .disabled(busy)
            Spacer(minLength: 12)
            RecordButton(state: recorder.state) { model.toggleRecording() }
            Spacer(minLength: 12)
            SideButton(symbol: "checkmark", title: "Uložit", prominent: true) {
                Task { await recorder.finish() }
            }
            .opacity(active ? 1 : 0)
            .disabled(busy)
        }
        .padding(.horizontal, 12)
    }

    private var panelBackground: some View {
        UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
            .fill(Theme.surface)
            .ignoresSafeArea(edges: .bottom)
    }

    private var stateText: String {
        switch recorder.state {
        case .paused: return "Pozastaveno"
        case .saving: return "Ukládám…"
        case .recording, .idle: return " "
        }
    }
}

/// Jedna věta o odesílání na Mac, jen když něco čeká nebo nejde. Když je všechno na Macu, nic.
struct SyncStatus {
    let text: String
    let problem: Bool

    @MainActor
    init?(sync: Sync) {
        switch sync.link {
        case .notConfigured:
            return nil
        case .wrongCertificate:
            text = "Mac má jiný certifikát. Aplikaci je potřeba nainstalovat znovu."
            problem = true
        case .unauthorized:
            text = "Mac nepřijal klíč aplikace. Aplikaci je potřeba nainstalovat znovu."
            problem = true
        default:
            if let failure = sync.currentFailure {
                text = "Mac nahrávku odmítl: \(failure)"
                problem = true
            } else if sync.pendingCount > 0 {
                text = sync.isUploading ? "Posílám na Mac…" : Format.waiting(sync.pendingCount)
                problem = false
            } else {
                return nil
            }
        }
    }
}

/// Hmatová odezva: ťuknutí při začátku a pauze, potvrzení po uložení.
private struct Feedback: ViewModifier {
    let state: Recorder.State

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(.impact(weight: .medium), trigger: state, condition: Feedback.tap)
            .sensoryFeedback(.success, trigger: state, condition: Feedback.saved)
    }

    private static func tap(_ old: Recorder.State, _ new: Recorder.State) -> Bool {
        old != Recorder.State.saving && new != Recorder.State.saving
    }

    private static func saved(_ old: Recorder.State, _ new: Recorder.State) -> Bool {
        old == Recorder.State.saving && new == Recorder.State.idle
    }
}

/// Velké kulaté tlačítko: začít, pozastavit, pokračovat.
struct RecordButton: View {
    let state: Recorder.State
    let action: () -> Void

    private let outer: CGFloat = 96

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(Theme.text.opacity(0.92), lineWidth: 4)
                    .frame(width: outer, height: outer)
                Circle()
                    .fill(Theme.record)
                    .frame(width: outer - 16, height: outer - 16)
                if state == .recording {
                    HStack(spacing: 9) {
                        Capsule().frame(width: 8, height: 28)
                        Capsule().frame(width: 8, height: 28)
                    }
                    .foregroundStyle(.white)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else if state == .saving {
                    ProgressView()
                        .tint(.white)
                        .controlSize(.regular)
                }
            }
            .frame(width: outer + 8, height: outer + 8)
            .contentShape(Circle())
            .animation(.spring(duration: 0.25, bounce: 0.2), value: state)
        }
        .buttonStyle(PressScale())
        .disabled(state == .saving)
        .accessibilityLabel(label)
    }

    private var label: String {
        switch state {
        case .idle: return "Začít nahrávat"
        case .recording: return "Pozastavit"
        case .paused: return "Pokračovat v nahrávání"
        case .saving: return "Ukládám"
        }
    }
}

struct SideButton: View {
    let symbol: String
    let title: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(prominent ? Theme.background : Theme.text)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(prominent ? Theme.text : Theme.raised))
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(title)
    }
}

struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Hlasitost posledních pár vteřin, nejnovější vpravo.
struct LevelMeter: View {
    let levels: [Float]
    let live: Bool

    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 5
            let barWidth: CGFloat = 3
            let slots = max(1, Int(size.width / step))
            let shown = levels.suffix(slots)
            let color = live ? Theme.record : Theme.tertiary
            var x = size.width - barWidth
            for level in shown.reversed() {
                let height = max(3, CGFloat(level) * size.height)
                let rect = CGRect(x: x, y: (size.height - height) / 2, width: barWidth, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(color))
                x -= step
            }
            // Zbytek řádku: tečky na místě budoucích sloupců.
            while x >= 0 {
                let rect = CGRect(x: x, y: (size.height - 3) / 2, width: barWidth, height: 3)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(Theme.hairline))
                x -= step
            }
        }
        .accessibilityHidden(true)
    }
}
