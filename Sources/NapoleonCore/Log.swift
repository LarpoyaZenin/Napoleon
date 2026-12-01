import Foundation
import os

/// OSLog integration. All application logging flows through here so that
/// Console.app / `log stream` show structured entries, while an in-memory
/// ring buffer powers the in-app diagnostics view.
public enum NapLog {
    public static let logger = Logger(subsystem: "com.sanketh.napoleon", category: "core")

    public static func log(_ level: LogLevel, _ category: String, _ message: String) {
        switch level {
        case .info: logger.info("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .warning: logger.warning("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .error: logger.error("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .debug: logger.debug("[\(category, privacy: .public)] \(message, privacy: .public)")
        }
    }
}

/// In-memory ring buffer of recent log entries for the diagnostics UI.
public actor LogStore {
    public static let shared = LogStore()
    private var entries: [LogEntry] = []
    private let capacity = 500

    public func add(level: LogLevel, category: String, message: String) {
        entries.append(LogEntry(level: level, category: category, message: message))
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        NapLog.log(level, category, message)
    }

    public func addMany(_ newEntries: [(LogLevel, String, String)]) {
        for (level, category, message) in newEntries {
            add(level: level, category: category, message: message)
        }
    }

    public func recent(_ count: Int = 200) -> [LogEntry] {
        Array(entries.suffix(count).reversed())
    }
}
