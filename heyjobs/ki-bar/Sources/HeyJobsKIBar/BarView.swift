import SwiftUI

@MainActor
final class BarModel: ObservableObject {
    @Published var prompt = ""
    @Published var status = ""
    @Published var busy = false
    @Published var connected = false
    @Published var isError = false
    @Published var editModel: AIEditActions.Model {
        didSet { UserDefaults.standard.set(editModel.rawValue, forKey: "editModel") }
    }

    private var timer: Timer?

    init() {
        let saved = AIEditActions.Model(rawValue: UserDefaults.standard.string(forKey: "editModel") ?? "")
        editModel = saved == .nanoBanana3 ? .nanoBanana3 : .nanoBananaPro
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
        perform { p, report in try await AIEditActions.expand(prompt: p, progress: report) }
    }

    func edit() {
        let m = editModel
        perform { p, report in try await AIEditActions.edit(prompt: p, model: m, progress: report) }
    }

    private func perform(_ action: @escaping (String, @escaping (String) -> Void) async throws -> Void) {
        guard !busy, connected else { return }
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

/// Colours taken from PhotoCraft's dark theme.
enum PCTheme {
    static let panel = Color(red: 0.145, green: 0.145, blue: 0.145)      // bar background
    static let border = Color(white: 0.28)
    static let field = Color(red: 0.11, green: 0.11, blue: 0.11)         // input fields
    static let control = Color(white: 0.21)                               // buttons
    static let text = Color(white: 0.90)
    static let secondary = Color(white: 0.58)
    static let accent = Color(red: 0.23, green: 0.47, blue: 0.84)         // PhotoCraft's focus blue
}

struct BarView: View {
    @ObservedObject var model: BarModel
    var openSettings: () -> Void
    @FocusState private var promptFocused: Bool

    static let size = CGSize(width: 640, height: 76)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(model.connected ? PCTheme.accent : PCTheme.secondary)
                    .help(model.connected ? "Mit PhotoCraft verbunden" : "PhotoCraft nicht verbunden")

                TextField("", text: $model.prompt,
                          prompt: Text("Beschreibe, was die KI tun soll …").foregroundColor(PCTheme.secondary))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(PCTheme.text)
                    .focused($promptFocused)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(PCTheme.field))
                    .overlay(RoundedRectangle(cornerRadius: 6)
                        .stroke(promptFocused ? PCTheme.accent : PCTheme.border, lineWidth: 1))
                    .onSubmit { model.edit() }

                actionButton("Erweitern", icon: "arrow.up.left.and.arrow.down.right", primary: false,
                             help: "Bria (kommerziell sicher), mit oder ohne Prompt: füllt leere Flächen der Arbeitsfläche oder die Auswahl passend zur Umgebung.",
                             action: model.expand)
                actionButton("Bearbeiten", icon: "wand.and.stars", primary: true,
                             help: "\(model.editModel.title): ändert die Auswahl (ohne Prompt: Inhalt entfernen) oder ohne Auswahl das ganze Bild nach dem Prompt.",
                             action: model.edit)

                // Which Nano Banana "Bearbeiten" uses.
                Menu {
                    ForEach([AIEditActions.Model.nanoBananaPro, .nanoBanana3]) { m in
                        Button { model.editModel = m } label: {
                            Text(m == model.editModel ? "✓ \(m.title)" : "    \(m.title)")
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(model.editModel == .nanoBanana3 ? "3" : "Pro").font(.system(size: 11, weight: .medium))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundColor(PCTheme.text)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 14).fill(PCTheme.control))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(PCTheme.border, lineWidth: 1))
                .help("Modell für „Bearbeiten“: \(model.editModel.title). \(model.editModel.detail)")

                Button(action: openSettings) {
                    Image(systemName: "gearshape").font(.system(size: 12)).foregroundColor(PCTheme.secondary)
                }
                .buttonStyle(.plain)
                .help("Einstellungen")
            }

            // Always one line, so the bar never changes its size.
            Text(model.status.isEmpty ? hint : model.status)
                .font(.system(size: 11))
                .foregroundColor(model.isError ? Color(red: 1, green: 0.42, blue: 0.4) : PCTheme.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(model.status)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(RoundedRectangle(cornerRadius: 10).fill(PCTheme.panel))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(PCTheme.border, lineWidth: 1))
        .preferredColorScheme(.dark)
    }

    private func actionButton(_ title: String, icon: String, primary: Bool, help: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundColor(model.connected && !model.busy ? .white : PCTheme.secondary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 14)
                .fill(primary && model.connected && !model.busy ? PCTheme.accent : PCTheme.control))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(primary ? Color.clear : PCTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!model.connected || model.busy)
        .help(help)
    }

    private var hint: String {
        "Erweitern: leere Fläche oder Auswahl füllen (Bria) · Bearbeiten: Auswahl oder ganzes Bild (\(model.editModel.title))"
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
