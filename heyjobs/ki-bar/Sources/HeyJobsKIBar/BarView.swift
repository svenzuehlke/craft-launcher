import SwiftUI

@MainActor
final class BarModel: ObservableObject {
    @Published var prompt = ""
    @Published var status = ""
    @Published var busy = false
    @Published var connected = false
    @Published var isError = false

    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        connected = PhotoCraftClient.isAvailable
        if !connected && !busy && status.isEmpty {
            status = "PhotoCraft nicht verbunden"
        } else if connected && status == "PhotoCraft nicht verbunden" {
            status = ""
        }
    }

    func expand() {
        perform { p, report in try await ExpandAction.run(prompt: p, progress: report) }
    }

    func fillSelection() {
        perform { p, report in try await AIEditActions.fillSelection(prompt: p, progress: report) }
    }

    func editImage() {
        perform { p, report in try await AIEditActions.editImage(prompt: p, progress: report) }
    }

    private func perform(_ action: @escaping (String, @escaping (String) -> Void) async throws -> Void) {
        guard !busy else { return }
        busy = true; isError = false
        let p = prompt
        Task {
            do {
                try await action(p) { msg in
                    Task { @MainActor in self.status = msg }
                }
                self.prompt = ""
            } catch {
                self.status = error.localizedDescription
                self.isError = true
            }
            self.busy = false
        }
    }
}

struct BarView: View {
    @ObservedObject var model: BarModel
    var openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("✦ KI").font(.system(size: 13, weight: .semibold))
                Circle().fill(model.connected ? Color.green : Color.orange).frame(width: 7, height: 7)
                    .help(model.connected ? "Mit PhotoCraft verbunden" : "PhotoCraft nicht verbunden")
                TextField("Prompt (optional)", text: $model.prompt)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 260)
                    .onSubmit { model.expand() }
                Button(action: openSettings) { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless).help("Einstellungen")
            }
            HStack(spacing: 8) {
                Button { model.expand() } label: {
                    Label("Bild erweitern", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .disabled(!model.connected || model.busy)
                .help("Füllt die transparenten Bereiche der Arbeitsfläche (Bria Expand)")

                Button { model.fillSelection() } label: { Label("Markierung ändern", systemImage: "selection.pin.in.out") }
                    .disabled(!model.connected || model.busy)
                    .help("Ändert nur den markierten Bereich nach dem Prompt (FLUX.1 Fill)")
                Button { model.editImage() } label: { Label("Bild bearbeiten", systemImage: "wand.and.stars") }
                    .disabled(!model.connected || model.busy)
                    .help("Bearbeitet das ganze Bild nach dem Prompt (Nano Banana)")

                if model.busy { ProgressView().controlSize(.small) }
            }
            if !model.status.isEmpty {
                Text(model.status)
                    .font(.system(size: 11))
                    .foregroundColor(model.isError ? .red : .secondary)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .fixedSize()
    }
}

struct SettingsView: View {
    @State private var key = Keychain.falKey ?? ""
    @State private var saved = false
    @State private var launchAtLogin = LoginItem.isEnabled

    var body: some View {
        Form {
            Section("fal.ai") {
                SecureField("API-Key", text: $key)
                HStack {
                    Button("Speichern") { Keychain.falKey = key; saved = true }
                    if saved { Text("Im Schlüsselbund gespeichert").foregroundColor(.secondary) }
                }
                Text("Der Key bleibt nur auf diesem Mac im Schlüsselbund.").font(.caption).foregroundColor(.secondary)
            }
            Section("Start") {
                Toggle("Beim Anmelden starten (Leiste erscheint mit PhotoCraft)", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { LoginItem.set($0) }
            }
            Section("Ordner") {
                Text("Austauschordner: \(PhotoCraftClient.agentFolder.path)/HeyJobs KI-Bar")
                    .font(.caption).foregroundColor(.secondary).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding()
    }
}
