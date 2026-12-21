import Foundation
import OSLog

/// Dual logging: Console.app (subsystem `com.jcmbsoft.flickr`) and a text file under Application Support.
public enum FlickrLog {
    public static let subsystem = "com.jcmbsoft.flickr"

    private static let logger = Logger(subsystem: subsystem, category: "app")
    private static let lock = NSLock()
    private static var fileURL: URL?
    private static var supportDirectory: URL?

    /// Call once at app launch. Logs go to:
    /// `~/Library/Application Support/FLICKR/Logs/flickr.log`
    /// and Console.app (filter subsystem `com.jcmbsoft.flickr`).
    public static func configure(supportDirectory: URL) {
        let logs = supportDirectory.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let url = logs.appendingPathComponent("flickr.log")

        lock.lock()
        Self.supportDirectory = supportDirectory
        fileURL = url
        lock.unlock()

        // Log after releasing the lock — NSLock is not recursive.
        info("Logging started — file: \(url.path)")
    }

    public static var logFilePath: String {
        lock.lock()
        defer { lock.unlock() }
        return fileURL?.path
            ?? supportDirectory?.appendingPathComponent("Logs/flickr.log").path
            ?? "(not configured)"
    }

    public static func debug(_ message: String) {
        logger.debug("\(message, privacy: .public)")
        append("DEBUG", message)
    }

    public static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        append("INFO", message)
    }

    public static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        append("ERROR", message)
    }

    private static func append(_ level: String, _ message: String) {
        lock.lock()
        let url = fileURL
        lock.unlock()

        guard let url else { return }
        let line = "\(ISO8601DateFormatter().string(from: Date())) [\(level)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        lock.lock()
        defer { lock.unlock() }
        if FileManager.default.fileExists(atPath: url.path) {
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}
