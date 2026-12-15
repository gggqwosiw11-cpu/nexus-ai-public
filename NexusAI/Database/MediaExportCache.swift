import Foundation

/// A share extension can still be reading after the preview disappears. Keep protected
/// copies for a limited time, or until their owning conversation is deleted.
enum MediaExportCache {
    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("NexusMediaExports", isDirectory: true)
    }

    static func purgeExpired(in root: URL = directory) {
        let cutoff = Date().addingTimeInterval(-48 * 60 * 60)
        removeCopies(in: root) { _, date in date.map { $0 < cutoff } ?? false }
    }

    static func removeCopies(for deleted: Set<UUID>) {
        guard !deleted.isEmpty else { return }
        removeCopies(in: directory) { id, _ in deleted.contains(id) }
    }

    private static func removeCopies(in root: URL, matching predicate: (UUID, Date?) -> Bool) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let folder = try? root.resourceValues(forKeys: keys), folder.isDirectory == true, folder.isSymbolicLink == false,
              let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) else { return }
        for url in entries {
            guard let id = UUID(uuidString: url.lastPathComponent),
                  let values = try? url.resourceValues(forKeys: keys), values.isDirectory == true, values.isSymbolicLink == false,
                  predicate(id, values.contentModificationDate) else { continue }
            try? fm.removeItem(at: url)
        }
    }
}
