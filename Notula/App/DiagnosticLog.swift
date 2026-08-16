import Foundation
import OSLog

/// Appends diagnostics to a file alongside the database.
///
/// `Logger` alone proved insufficient here: its output stays in the in-memory
/// ring buffer and never reaches `log show`, so by the time a bug is noticed the
/// evidence is gone. For a menu-bar app with no console, a plain file is the
/// difference between diagnosing a failure and guessing at it.
enum DiagnosticLog {
    private static let queue = DispatchQueue(label: "dev.luqman.Notula.diaglog")
    private static let logger = Logger(subsystem: "dev.luqman.Notula", category: "Diagnostic")

    nonisolated static var fileURL: URL {
        AppSettings.dataDirectory.appending(path: "notula.log")
    }

    nonisolated static func write(_ message: String, category: String = "app") {
        logger.info("[\(category, privacy: .public)] \(message, privacy: .public)")
        queue.async {
            let stamp = ISO8601DateFormatter().string(from: Date())
            let line = "\(stamp) [\(category)] \(message)\n"
            guard let data = line.data(using: .utf8) else { return }

            let url = fileURL
            let fm = FileManager.default
            try? fm.createDirectory(at: AppSettings.dataDirectory, withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }
}
