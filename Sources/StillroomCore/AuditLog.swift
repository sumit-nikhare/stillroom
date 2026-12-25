import Foundation

public struct AuditEntry: Identifiable, Sendable, Equatable {
    public enum Source: String, Sendable { case network, engine, vault }
    public enum Level: String, Sendable { case info, allowed, blocked, warning }

    public let id: UUID
    public let date: Date
    public let source: Source
    public let level: Level
    public let message: String
}

/// In-memory log behind the Privacy & Engine Logs drawer. Never written to disk:
/// engine output can contain prompts.
public final class AuditLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [AuditEntry] = []
    private var observer: (@Sendable (AuditEntry) -> Void)?
    private let limit: Int

    public init(limit: Int = 2000) { self.limit = limit }

    public var entries: [AuditEntry] { lock.withLock { storage } }

    /// Called for each new entry, on whichever thread logged it.
    public func observe(_ handler: (@Sendable (AuditEntry) -> Void)?) {
        lock.withLock { observer = handler }
    }

    public func clear() { lock.withLock { storage.removeAll() } }

    func add(_ source: AuditEntry.Source, _ level: AuditEntry.Level, _ message: String) {
        let entry = AuditEntry(id: UUID(), date: Date(), source: source, level: level, message: message)
        let handler = lock.withLock {
            storage.append(entry)
            if storage.count > limit { storage.removeFirst(storage.count - limit) }
            return observer
        }
        handler?(entry)
    }
}
