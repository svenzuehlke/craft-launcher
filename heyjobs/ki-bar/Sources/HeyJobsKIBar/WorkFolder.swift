import Foundation

/// The KI-Bar's exchange folder with PhotoCraft. Every action removes its own files when it
/// ends; this sweeps what a crash or a forced quit left behind.
enum WorkFolder {
    static var url: URL {
        PhotoCraftClient.agentFolder.appendingPathComponent("HeyJobs KI-Bar", isDirectory: true)
    }

    /// Deletes files in the folder older than `age` seconds (default: one hour).
    static func sweep(olderThan age: TimeInterval = 3600) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey],
                                                       options: [.skipsHiddenFiles]) else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for item in items {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < cutoff { try? fm.removeItem(at: item) }
        }
    }
}
