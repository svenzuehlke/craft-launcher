import Foundation

/// The KI-Bar's exchange folder with PhotoCraft. Every action removes its own files when it
/// ends; on top of that the folder is
/// - emptied when a document is saved or closed in PhotoCraft (while no action runs),
/// - swept every 10 minutes of files older than an hour,
/// - kept under `sizeLimit`, oldest files first.
enum WorkFolder {
    static var url: URL {
        PhotoCraftClient.agentFolder.appendingPathComponent("HeyJobs KI-Bar", isDirectory: true)
    }

    static let sizeLimit: Int64 = 5 * 1024 * 1024 * 1024   // 5 GB
    static let sweepInterval: TimeInterval = 10 * 60

    private struct Entry { let url: URL; let modified: Date; let size: Int64 }

    private static func entries() -> [Entry] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles]) else { return [] }
        return items.map { item in
            let v = try? item.resourceValues(forKeys: Set(keys))
            let size = Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
            return Entry(url: item, modified: v?.contentModificationDate ?? .distantPast, size: size)
        }
    }

    /// Deletes files older than `age` seconds (0: everything), then trims the folder to `sizeLimit`.
    static func sweep(olderThan age: TimeInterval = 3600) {
        let cutoff = Date().addingTimeInterval(-age)
        var kept: [Entry] = []
        for e in entries() {
            if age <= 0 || e.modified < cutoff { try? FileManager.default.removeItem(at: e.url) } else { kept.append(e) }
        }
        var total = kept.reduce(Int64(0)) { $0 + $1.size }
        for e in kept.sorted(by: { $0.modified < $1.modified }) where total > sizeLimit {
            try? FileManager.default.removeItem(at: e.url)
            total -= e.size
        }
    }
}

/// Also switches PhotoCraft's own contextual task bar off once per PhotoCraft launch.
/// Watches PhotoCraft's open documents: when one is saved (dirty → clean) or closed, the
/// exchange folder is emptied.
@MainActor
final class DocumentWatcher {
    private var last: [String: Bool] = [:]   // document key → dirty
    private var taskBarHiddenFor: Int32?     // PhotoCraft pid whose own task bar we switched off
    private var timer: Timer?
    private var sweepTimer: Timer?
    private let isBusy: () -> Bool

    init(isBusy: @escaping () -> Bool) {
        self.isBusy = isBusy
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        sweepTimer = Timer.scheduledTimer(withTimeInterval: WorkFolder.sweepInterval, repeats: true) { _ in
            WorkFolder.sweep()
        }
    }

    private func check() {
        guard let conn = PhotoCraftClient.currentConnection(), !isBusy() else { return }
        // Once per PhotoCraft launch: switch its own task bar off, so only the KI-Bar shows.
        // Only once, so a user who switches it back on by hand keeps it until the next launch.
        let hideBar = UserDefaults.standard.object(forKey: "hideNativeTaskBar") as? Bool ?? true
        let needsHide = hideBar && taskBarHiddenFor != conn.pid
        // The socket round trip runs off the main thread, so the bar never stutters.
        DispatchQueue.global(qos: .utility).async {
            let pc = PhotoCraftClient()
            guard (try? pc.connect()) != nil else { pc.close(); return }
            var hidden = false
            if needsHide { hidden = (try? pc.hideNativeTaskBar()) != nil }
            guard let session = try? pc.run("session.inspect") else {
                pc.close()
                if hidden { Task { @MainActor in self.taskBarHiddenFor = conn.pid } }
                return
            }
            pc.close()
            if hidden { Task { @MainActor in self.taskBarHiddenFor = conn.pid } }
            var now: [String: Bool] = [:]
            for d in (session["documents"] as? [[String: Any]]) ?? [] {
                let key = (d["path"] as? String) ?? (d["name"] as? String) ?? String(describing: d["index"])
                now[key] = d["dirty"] as? Bool ?? false
            }
            Task { @MainActor in self.compare(now) }
        }
    }

    private func compare(_ now: [String: Bool]) {
        let closed = last.keys.contains { now[$0] == nil }
        let saved = last.contains { key, wasDirty in wasDirty && now[key] == false }
        if !last.isEmpty && (closed || saved) && !isBusy() { WorkFolder.sweep(olderThan: 0) }
        last = now
    }
}
