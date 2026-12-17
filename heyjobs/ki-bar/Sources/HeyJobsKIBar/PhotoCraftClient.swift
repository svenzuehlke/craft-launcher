import Foundation
import CryptoKit
import Security

/// Talks to a running PhotoCraft over its loopback control channel (docs/control-protocol.md).
/// The app publishes `agent-connection.json` in its settings folder while agents may connect
/// (Edit › Preferences › AI Integrations, or the ArtCraft Launcher's agents switch).
/// Authentication is the challenge method, so the token is never sent over the socket.
final class PhotoCraftClient {
    enum ClientError: LocalizedError {
        case notRunning
        case connectFailed
        case authFailed(String)
        case remote(String)
        case protocolError(String)

        var errorDescription: String? {
            switch self {
            case .notRunning: return "PhotoCraft läuft nicht oder lässt keine Agenten zu (Edit › Preferences › AI Integrations)."
            case .connectFailed: return "Keine Verbindung zu PhotoCraft."
            case .authFailed(let m): return "Anmeldung bei PhotoCraft fehlgeschlagen: \(m)"
            case .remote(let m): return "PhotoCraft meldet: \(m)"
            case .protocolError(let m): return "Unerwartete Antwort von PhotoCraft: \(m)"
            }
        }
    }

    struct Connection: Decodable {
        let version: Int
        let pid: Int32
        let port: Int
        let tokenFile: String
    }

    static var settingsFolder: URL {
        if let custom = ProcessInfo.processInfo.environment["PHOTOCRAFT_CONFIG_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Photocraft")
    }

    /// The default agent folder, where PhotoCraft lets agents read and write
    /// (unless a different folder is set in Preferences › AI Integrations).
    static var agentFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/ArtCraft/Agents/PhotoCraft")
    }

    /// The connection file, if PhotoCraft is running and accepting agents.
    static func currentConnection() -> Connection? {
        let url = settingsFolder.appendingPathComponent("agent-connection.json")
        guard let data = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode(Connection.self, from: data) else { return nil }
        // A file left behind after quitting names a pid that no longer runs.
        guard kill(c.pid, 0) == 0 else { return nil }
        return c
    }

    static var isAvailable: Bool { currentConnection() != nil }

    private var input: InputStream?
    private var output: OutputStream?
    private var buffer = Data()
    private var nextId = 1

    deinit { close() }

    func connect() throws {
        guard let c = Self.currentConnection() else { throw ClientError.notRunning }
        let tokenHex = try String(contentsOfFile: c.tokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var inS: InputStream?
        var outS: OutputStream?
        Stream.getStreamsToHost(withName: "127.0.0.1", port: c.port, inputStream: &inS, outputStream: &outS)
        guard let i = inS, let o = outS else { throw ClientError.connectFailed }
        i.open(); o.open()
        input = i; output = o
        try authenticate(tokenHex: tokenHex)
    }

    func close() {
        input?.close(); output?.close()
        input = nil; output = nil
    }

    // MARK: Authentication

    private func authenticate(tokenHex: String) throws {
        var nonce = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &nonce) == errSecSuccess else {
            throw ClientError.authFailed("kein Zufallswert")
        }
        let clientNonce = nonce.map { String(format: "%02x", $0) }.joined()
        let challenge = try request("auth.challenge", ["clientNonce": clientNonce])
        guard let serverNonce = (challenge["serverNonce"] as? String)?.lowercased(),
              let serverProof = (challenge["serverProof"] as? String)?.lowercased() else {
            throw ClientError.authFailed("keine Challenge")
        }
        let key = SymmetricKey(data: Data(tokenHex.utf8))
        func proof(_ label: String) -> String {
            let msg = "\(label)\n\(clientNonce)\n\(serverNonce)"
            let mac = HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: key)
            return mac.map { String(format: "%02x", $0) }.joined()
        }
        // The server must prove it holds the token before we answer.
        guard proof("photocraft-control-v1 server") == serverProof else {
            close()
            throw ClientError.authFailed("PhotoCraft konnte sich nicht ausweisen")
        }
        let result = try request("auth", ["proof": proof("photocraft-control-v1 client")])
        guard result["authenticated"] as? Bool == true else { throw ClientError.authFailed("abgelehnt") }
    }

    // MARK: Requests

    /// Sends one request line and waits for the reply with the same id.
    @discardableResult
    func request(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
        guard let output else { throw ClientError.connectFailed }
        let id = nextId; nextId += 1
        let frame: [String: Any] = ["id": id, "method": method, "params": params]
        var data = try JSONSerialization.data(withJSONObject: frame)
        data.append(0x0A)
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < data.count {
                let n = output.write(raw.baseAddress!.advanced(by: offset).assumingMemoryBound(to: UInt8.self),
                                     maxLength: data.count - offset)
                if n <= 0 { throw ClientError.connectFailed }
                offset += n
            }
        }
        while true {
            let line = try readLine()
            guard let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                throw ClientError.protocolError("kein JSON")
            }
            // Skip replies that belong to another request.
            if let rid = obj["id"] as? Int, rid != id { continue }
            if obj["ok"] as? Bool == true {
                return (obj["result"] as? [String: Any]) ?? [:]
            }
            throw ClientError.remote((obj["error"] as? String) ?? "unbekannter Fehler")
        }
    }

    /// Switches PhotoCraft's own contextual task bar off, so the KI-Bar is the only bar.
    /// Uses the control method `ui.set` (field `panels.context_task_bar`); PhotoCraft keeps the
    /// choice in its config.toml. Older builds may want the fields wrapped, so both shapes are tried.
    func hideNativeTaskBar() throws {
        let fields: [String: Any] = ["panels": ["context_task_bar": false]]
        do { try request("ui.set", fields) } catch { try request("ui.set", ["fields": fields]) }
    }

    /// Runs an engine command (`engine.execute`).
    @discardableResult
    func run(_ command: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
        try request("engine.execute", ["command": command, "params": params])
    }

    private func readLine() throws -> Data {
        guard let input else { throw ClientError.connectFailed }
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                return line
            }
            let n = input.read(&chunk, maxLength: chunk.count)
            if n <= 0 { throw ClientError.connectFailed }
            buffer.append(chunk, count: n)
        }
    }
}
