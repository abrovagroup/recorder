import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum ListFilter: Hashable {
    case all
    case mark(Mark)

    var title: String {
        switch self {
        case .all: return "Nápady"
        case .mark(let mark): return mark.name
        }
    }
}

extension Recording {
    /// Název, nebo čas nahrání, když žádný nemá.
    var displayTitle: String { title ?? Format.time(created) }

    /// První neprázdný řádek poznámek.
    var notesPreview: String? {
        notes.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var filter = ListFilter.all
    @State private var opened: Recording?
    @State private var renaming: Recording?
    @State private var draft = ""
    @State private var deleting: Recording?

    var body: some View {
        @Bindable var recorder = model.recorder
        NavigationStack {
            RecordingList(query: query, filter: filter, open: { opened = $0 }, rename: startRename, delete: requestDelete)
                .navigationTitle(filter.title)
                .searchable(text: $query, prompt: "Hledat v názvech a poznámkách")
                .toolbar { ToolbarItem(placement: .topBarTrailing) { menu } }
                .toolbarBackground(Theme.background, for: .navigationBar)
                .safeAreaInset(edge: .bottom, spacing: 0) { RecorderPanel() }
                .background(Theme.background.ignoresSafeArea())
        }
        .sheet(item: $opened) { recording in
            RecordingDetail(id: recording.id)
                .presentationBackground(Theme.surface)
                .presentationDragIndicator(.visible)
        }
        .alert("Přejmenovat", isPresented: present($renaming)) {
            TextField("Název", text: $draft)
            Button("Uložit") {
                if let recording = renaming { model.rename(recording, to: draft) }
            }
            Button("Zrušit", role: .cancel) {}
        }
        .alert("Nahrávka ještě není na Macu", isPresented: present($deleting), presenting: deleting) { recording in
            Button("Smazat", role: .destructive) { model.delete(recording) }
            Button("Nechat", role: .cancel) {}
        } message: { _ in
            Text("Když ji teď smažeš, nebude ani v telefonu, ani na Macu.")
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

    private var menu: some View {
        Menu {
            Picker("Zobrazit", selection: $filter) {
                Label("Všechny", systemImage: "list.bullet").tag(ListFilter.all)
                ForEach(Mark.allCases) { mark in
                    Label { Text(mark.name) } icon: { mark.menuImage }.tag(ListFilter.mark(mark))
                }
            }
            if model.sync.pendingCount > 0 {
                Button("Poslat na Mac", systemImage: "arrow.up") { model.sync.resume() }
            }
        } label: {
            Image(systemName: filter == .all ? "ellipsis.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("Možnosti")
    }

    private func startRename(_ recording: Recording) {
        draft = recording.title ?? ""
        renaming = recording
    }

    /// Nahrávka, která už je na Macu, se smaže hned. Jinak se zeptá.
    private func requestDelete(_ recording: Recording) {
        if recording.isOnMac {
            model.delete(recording)
        } else {
            deleting = recording
        }
    }

    private func present(_ item: Binding<Recording?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

// MARK: - Seznam

struct RecordingList: View {
    @Environment(AppModel.self) private var model
    let query: String
    let filter: ListFilter
    let open: (Recording) -> Void
    let rename: (Recording) -> Void
    let delete: (Recording) -> Void

    private var shown: [Recording] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return model.library.recordings.filter { recording in
            if case .mark(let mark) = filter, !recording.marks.contains(mark) { return false }
            guard !needle.isEmpty else { return true }
            let haystack = [recording.title ?? "", Format.day(recording.created), Format.time(recording.created), recording.notes]
                .joined(separator: " ")
            return haystack.localizedStandardContains(needle)
        }
    }

    private var days: [(title: String, items: [Recording])] {
        var result: [(title: String, items: [Recording])] = []
        for recording in shown {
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
        let groups = days
        List {
            ForEach(groups, id: \.title) { day in
                Section {
                    ForEach(day.items) { recording in
                        row(recording)
                    }
                } header: {
                    Text(day.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.secondary)
                        .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .overlay { if groups.isEmpty { empty } }
        .animation(.default, value: shown)
    }

    private func row(_ recording: Recording) -> some View {
        RecordingRow(recording: recording)
            .contentShape(Rectangle())
            .onTapGesture { open(recording) }
            .listRowBackground(Theme.background)
            .listRowSeparatorTint(Theme.hairline)
            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
            .swipeActions(edge: .leading) {
                let starred = recording.marks.contains(.star)
                Button { model.toggleMark(recording, .star) } label: {
                    Label(starred ? "Bez hvězdičky" : "Hvězdička", systemImage: starred ? "star.slash" : "star")
                }
                .tint(Theme.waiting)
            }
            .swipeActions(edge: .trailing) {
                // Bez role .destructive: ta by řádek schovala dřív, než se uživatel rozhodne.
                Button { delete(recording) } label: { Label("Smazat", systemImage: "trash") }
                    .tint(Theme.record)
                Button { rename(recording) } label: { Label("Přejmenovat", systemImage: "pencil") }
                    .tint(Theme.raised)
            }
            .contextMenu {
                Button("Přejmenovat", systemImage: "pencil") { rename(recording) }
                Button("Donahrát", systemImage: "mic") { model.append(to: recording) }
                    .disabled(model.recorder.isActive)
                Menu {
                    ForEach(Mark.allCases) { mark in
                        Toggle(isOn: Binding(get: { recording.marks.contains(mark) }, set: { _ in model.toggleMark(recording, mark) })) {
                            Label { Text(mark.name) } icon: { mark.menuImage }
                        }
                    }
                } label: {
                    Label("Označit", systemImage: "star")
                }
                ShareLink(item: model.library.audioURL(for: recording.id),
                          preview: SharePreview(recording.displayTitle)) {
                    Label("Sdílet", systemImage: "square.and.arrow.up")
                }
                Button("Smazat z telefonu", systemImage: "trash", role: .destructive) { delete(recording) }
            }
    }

    @ViewBuilder
    private var empty: some View {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            Text(filter == .all ? "Zatím žádné nápady" : "Žádné nápady s touto značkou")
                .font(.body)
                .foregroundStyle(Theme.tertiary)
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Button {
                    model.player.toggle(recording.id, url: model.library.audioURL(for: recording.id))
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(Theme.raised))
                }
                .buttonStyle(.plain)
                .disabled(playbackBlocked)
                .opacity(playbackBlocked ? 0.4 : 1)
                .accessibilityLabel(isPlaying ? "Pozastavit přehrávání" : "Přehrát")

                VStack(alignment: .leading, spacing: 2) {
                    Text(recording.displayTitle)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    Text(subtitle)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                    if let preview = recording.notesPreview {
                        Text(preview)
                            .font(.subheadline)
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                MarkRow(marks: recording.marks)
                SyncMark(recording: recording)
            }
            if isCurrent {
                ProgressView(value: model.player.position, total: max(model.player.duration, 0.1))
                    .tint(Theme.text)
                    .padding(.leading, 52)
            }
        }
        .animation(.easeOut(duration: 0.2), value: isCurrent)
    }

    private var subtitle: String {
        recording.title == nil
            ? Format.duration(recording.duration)
            : "\(Format.time(recording.created)) · \(Format.duration(recording.duration))"
    }
}

/// Na Macu = nic. Jinak malá šipka nahoru, při odesílání kroužek s průběhem.
struct SyncMark: View {
    @Environment(AppModel.self) private var model
    let recording: Recording

    var body: some View {
        if let progress = model.sync.progress[recording.id] {
            ZStack {
                Circle().stroke(Theme.hairline, lineWidth: 2)
                Circle()
                    .trim(from: 0, to: max(0.04, progress))
                    .stroke(Theme.secondary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 14, height: 14)
            .accessibilityLabel("Posílá se na Mac")
        } else if recording.needsSync {
            Image(systemName: "arrow.up")
                .font(.caption.weight(.semibold))
                .foregroundStyle(model.sync.failures[recording.id] == nil ? Theme.tertiary : Theme.waiting)
                .accessibilityLabel("Čeká na Mac")
        }
    }
}

// MARK: - Detail nahrávky

struct RecordingDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    @State private var title = ""
    @State private var notes = ""
    /// Hodnoty při otevření (nebo po změně z druhého telefonu); uloží se jen to, co tu někdo upravil.
    @State private var shownTitle = ""
    @State private var shownNotes = ""
    @State private var notesSave: Task<Void, Never>?
    @State private var confirmDelete = false
    @State private var detent = PresentationDetent.medium
    @FocusState private var editing: Bool
    @FocusState private var writing: Bool

    var body: some View {
        if let recording = model.library.recording(id) {
            content(recording)
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }

    private func content(_ recording: Recording) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TextField(Format.time(recording.created), text: $title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .focused($editing)
                    .submitLabel(.done)
                    .onSubmit { commit(recording) }
                HStack(spacing: 8) {
                    Text("\(Format.full(recording.created)) · \(Format.duration(recording.duration))")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                    MarkRow(marks: recording.marks, size: 13, tint: Theme.secondary)
                }
                .padding(.top, 4)

                PlayerControls(recording: recording)
                    .padding(.vertical, 28)

                DetailActions(recording: recording, onAppend: {
                    dismiss()
                    model.append(to: recording)
                }, onDelete: {
                    if recording.isOnMac {
                        model.delete(recording)
                    } else {
                        confirmDelete = true
                    }
                })

                notesField(recording)

                Text(macLine(recording))
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 20)
            }
            .padding(24)
        }
        .scrollDismissesKeyboard(.interactively)
        .presentationDetents([.medium, .large], selection: $detent)
        .onAppear {
            title = recording.title ?? ""
            shownTitle = title
            notes = recording.notes
            shownNotes = notes
        }
        // Změna z druhého telefonu, když se tady zrovna nepíše.
        .onChange(of: recording.title) { _, new in
            if !editing, title == shownTitle {
                title = new ?? ""
                shownTitle = title
            }
        }
        .onChange(of: recording.notes) { _, new in
            if !writing, notes == shownNotes {
                notes = new
                shownNotes = new
            }
        }
        .onDisappear {
            commit(recording)
            saveNotes(send: true)
        }
        .onChange(of: editing) { _, now in if !now { commit(recording) } }
        .onChange(of: writing) { _, now in
            if now {
                withAnimation { detent = .large }
            } else {
                saveNotes(send: true)
            }
        }
        .onChange(of: notes) { _, _ in
            // Při psaní se ukládá průběžně, na Mac se pošle, až psaní skončí.
            notesSave?.cancel()
            notesSave = Task {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                saveNotes(send: false)
            }
        }
        .alert("Nahrávka ještě není na Macu", isPresented: $confirmDelete) {
            Button("Smazat", role: .destructive) { model.delete(recording) }
            Button("Nechat", role: .cancel) {}
        } message: {
            Text("Když ji teď smažeš, nebude ani v telefonu, ani na Macu.")
        }
    }

    /// Volné místo na text jako v Poznámkách: klepnutí kamkoli pod tlačítka začne psát.
    private func notesField(_ recording: Recording) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                if writing {
                    Button("Hotovo") { writing = false }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .padding(.leading, 12)
                }
            }
            .frame(height: 30)
            .padding(.top, 18)
            TextField("", text: $notes, prompt: Text("Poznámky").foregroundStyle(Theme.tertiary), axis: .vertical)
                .font(.body)
                .foregroundStyle(Theme.text)
                .focused($writing)
                .padding(.top, 8)
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 140)
                .contentShape(Rectangle())
                .onTapGesture { writing = true }
        }
    }

    private func commit(_ recording: Recording) {
        guard title != shownTitle else { return }
        shownTitle = title
        guard let current = model.library.recording(id), title.cleanedTitle != current.title else { return }
        model.rename(current, to: title)
    }

    private func saveNotes(send: Bool) {
        notesSave?.cancel()
        notesSave = nil
        guard let current = model.library.recording(id) else { return }
        if notes != shownNotes, current.notes != notes {
            shownNotes = notes
            model.setNotes(id, notes, send: send)
        } else if send, current.needsMetaSync {
            model.sync.kick()
        }
    }

    private func macLine(_ recording: Recording) -> String {
        if let failure = model.sync.failures[recording.id], recording.needsSync {
            return "Mac ji odmítl: \(failure)"
        }
        if recording.needsUpload {
            return recording.uploadedSHA == nil ? "Ještě není na Macu." : "Donahraná verze ještě není na Macu."
        }
        if let name = recording.remoteName {
            return recording.needsMetaSync ? "Na Macu jako \(name), změny se pošlou." : "Na Macu v Dokumentech → Recorder jako \(name)"
        }
        return ""
    }
}

struct PlayerControls: View {
    @Environment(AppModel.self) private var model
    let recording: Recording

    private var player: Player { model.player }
    private var isCurrent: Bool { player.currentID == recording.id }
    private var blocked: Bool { model.recorder.state == .recording || model.recorder.state == .saving }

    var body: some View {
        let position = isCurrent ? player.position : 0
        let duration = isCurrent ? player.duration : recording.duration
        VStack(spacing: 18) {
            VStack(spacing: 4) {
                Slider(value: Binding(get: { position }, set: { player.seek(to: $0) }), in: 0...max(duration, 0.1))
                    .disabled(!isCurrent)
                HStack {
                    Text(Format.duration(position))
                    Spacer()
                    Text("-" + Format.duration(max(0, duration - position)))
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.tertiary)
            }
            HStack {
                Button { player.cycleRate() } label: {
                    Text(Format.rate(player.rate))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.text)
                        .frame(width: 56, height: 34)
                        .background(Capsule().fill(Theme.raised))
                }
                .accessibilityLabel("Rychlost \(Format.rate(player.rate))")
                Spacer()
                Button { player.skip(by: -15) } label: {
                    Image(systemName: "gobackward.15").font(.title2)
                }
                .disabled(!isCurrent)
                .accessibilityLabel("O 15 sekund zpět")
                Button {
                    player.toggle(recording.id, url: model.library.audioURL(for: recording.id))
                } label: {
                    Image(systemName: isCurrent && player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .foregroundStyle(Theme.background)
                        .frame(width: 64, height: 64)
                        .background(Circle().fill(Theme.text))
                }
                .disabled(blocked)
                .padding(.horizontal, 24)
                .accessibilityLabel(isCurrent && player.isPlaying ? "Pozastavit" : "Přehrát")
                Button { player.skip(by: 15) } label: {
                    Image(systemName: "goforward.15").font(.title2)
                }
                .disabled(!isCurrent)
                .accessibilityLabel("O 15 sekund dopředu")
                Spacer()
                Color.clear.frame(width: 56, height: 34)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.text)
        }
    }
}

struct DetailActions: View {
    @Environment(AppModel.self) private var model
    let recording: Recording
    let onAppend: () -> Void
    let onDelete: () -> Void
    @State private var picking = false

    var body: some View {
        HStack(alignment: .top) {
            action("Donahrát", "mic", action: onAppend)
                .disabled(model.recorder.isActive)
            Spacer()
            ShareLink(item: model.library.audioURL(for: recording.id), preview: SharePreview(recording.displayTitle)) {
                label("Sdílet", "square.and.arrow.up")
            }
            .buttonStyle(.plain)
            Spacer()
            Button { picking = true } label: {
                labelView(recording.marks.isEmpty ? "Označit" : "Označeno") {
                    if let first = recording.marks.first {
                        MarkIcon(mark: first, size: 17)
                    } else {
                        Image(systemName: "star").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.text)
                    }
                }
            }
            .buttonStyle(.plain)
            .popover(isPresented: $picking, arrowEdge: .bottom) {
                MarkPicker(selected: model.library.recording(recording.id)?.marks ?? []) { mark in
                    model.toggleMark(recording, mark)
                }
                .presentationCompactAdaptation(.popover)
                .presentationBackground(Theme.raised)
            }
            Spacer()
            action("Smazat", "trash", action: onDelete)
        }
    }

    private func action(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { label(title, symbol) }
            .buttonStyle(.plain)
    }

    private func label(_ title: String, _ symbol: String) -> some View {
        labelView(title) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Theme.text)
        }
    }

    private func labelView<Icon: View>(_ title: String, @ViewBuilder icon: () -> Icon) -> some View {
        VStack(spacing: 6) {
            icon()
                .frame(width: 52, height: 52)
                .background(Circle().fill(Theme.raised))
            Text(title)
                .font(.caption)
                .foregroundStyle(Theme.secondary)
        }
        .frame(minWidth: 64)
    }
}
