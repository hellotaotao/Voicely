import CryptoKit
import Foundation

/// Keeps a copy of the downloaded English & European model in the app's own
/// folder, which the model is loaded from.
///
/// The system stages an asset pack in a folder of its own background-assets
/// service, and the app may only read there. CoreML loads a model from that
/// folder fine, but the Neural Engine's compiled form of it does not survive
/// the app's process: on an iPhone 17 Pro (1.3.0 build 15, 2026-11-29) every
/// launch compiled the 594 MB encoder again, 10.6–11.7 s before the first
/// English transcription, while Qwen3-ASR in the app bundle loads in 0.8 s.
/// The copy is made with `FileManager.copyItem`, which clones on APFS, so
/// the two folders share their data on disk.
enum EnglishModelMirror {
    /// Identifies a model folder's contents: every file's relative path and
    /// size, and a hash of its first and last 64 KB, so a new model version
    /// is noticed even when its weights keep their size. Reads a few MB at most.
    nonisolated static func fingerprint(of directory: URL, fileManager: FileManager = .default) throws -> String {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        guard let enumerator = fileManager.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: directory.path])
        }
        var entries: [String] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { continue }
            let size = values.fileSize ?? 0
            let relative = String(url.standardizedFileURL.resolvingSymlinksInPath().path.dropFirst(root.path.count))
            entries.append("\(relative)|\(size)|\(try edgeHash(of: url, size: size))")
        }
        let digest = SHA256.hash(data: Data(entries.sorted().joined(separator: "\n").utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static let edgeBytes = 64 * 1024

    nonisolated private static func edgeHash(of url: URL, size: Int) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        hasher.update(data: try handle.read(upToCount: edgeBytes) ?? Data())
        if size > edgeBytes {
            try handle.seek(toOffset: UInt64(max(size - edgeBytes, edgeBytes)))
            hasher.update(data: try handle.readToEnd() ?? Data())
        }
        return hasher.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Makes `root/<fingerprint of source>` a copy of `source` unless it is
    /// there already, and removes anything else in `root` (copies of earlier
    /// versions, copies a crash left half done). Returns the copy, and whether
    /// this call made it.
    nonisolated static func mirror(
        _ source: URL,
        into root: URL,
        isComplete: (URL) -> Bool,
        fileManager: FileManager = .default
    ) throws -> (directory: URL, copied: Bool) {
        let name = try fingerprint(of: source, fileManager: fileManager)
        let destination = root.appendingPathComponent(name, isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var backupRoot = root
        try? backupRoot.setResourceValues(excluded)

        for item in (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? [] where item != name {
            try? fileManager.removeItem(at: root.appendingPathComponent(item))
        }
        if fileManager.fileExists(atPath: destination.path), isComplete(destination) {
            return (destination, false)
        }
        try? fileManager.removeItem(at: destination)

        // Copied under another name first, so a copy cut short never looks finished.
        let incoming = root.appendingPathComponent(".incoming-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.copyItem(at: source, to: incoming)
            try fileManager.moveItem(at: incoming, to: destination)
        } catch {
            try? fileManager.removeItem(at: incoming)
            throw error
        }
        guard isComplete(destination) else {
            try? fileManager.removeItem(at: destination)
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: destination.path])
        }
        return (destination, true)
    }

    /// Where the copies live: Application Support, kept out of backups.
    nonisolated static var defaultRoot: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("EnglishSpeechModel", isDirectory: true)
    }

    /// Free space for important data on the app's volume, in MB.
    nonisolated static func freeMegabytes() -> Int? {
        let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage.map { Int($0 / 1_000_000) }
    }
}
