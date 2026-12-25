import Foundation

public enum ModelError: Error, Equatable, LocalizedError {
    case licenseNotAccepted(String)
    case notEnoughSpace(needed: Int64, free: Int64)
    case incomplete(String)
    case wrongSize(String)
    case checksumMismatch(String)
    case wrongFormat(String)
    case busy

    public var errorDescription: String? {
        switch self {
        case .licenseNotAccepted(let name): "Accept the \(name) first."
        case .notEnoughSpace(let needed, let free):
            "Not enough disk space: \(needed.formatted(.byteCount(style: .file))) needed, \(free.formatted(.byteCount(style: .file))) free."
        case .incomplete(let file): "The download of \(file) stopped early. Resume to continue."
        case .wrongSize(let file): "\(file) does not have the expected size, so it is a different or damaged file."
        case .checksumMismatch(let file): "\(file) failed its SHA-256 check, so it was not installed."
        case .wrongFormat(let file): "\(file) is not a GGUF or safetensors model file."
        case .busy: "Another download is running."
        }
    }
}

public struct DownloadProgress: Equatable, Sendable {
    public var received: Int64
    public var total: Int64
    public var bytesPerSecond: Double?

    public init(received: Int64, total: Int64, bytesPerSecond: Double?) {
        self.received = received
        self.total = total
        self.bytesPerSecond = bytesPerSecond
    }

    public var fraction: Double { total > 0 ? Double(received) / Double(total) : 0 }
    public var secondsLeft: Double? {
        bytesPerSecond.flatMap { $0 > 0 ? Double(total - received) / $0 : nil }
    }
}

/// Measures speed over the last few seconds and limits how often the UI hears about it.
struct ProgressMeter {
    private var samples: [(time: Double, bytes: Int64)] = []
    private let window = 5.0
    private let interval = 0.25

    /// Returns a value when it is time to report one.
    mutating func update(received: Int64, total: Int64, at now: Double) -> DownloadProgress? {
        if let last = samples.last, now - last.time < interval, received < total { return nil }
        samples.append((now, received))
        samples.removeAll { now - $0.time > window }
        let first = samples[0]
        let speed = now > first.time ? Double(received - first.bytes) / (now - first.time) : nil
        return DownloadProgress(received: received, total: total, bytesPerSecond: speed)
    }
}

/// Appends a download to its `.part` file.
private final class PartWriter: DownloadSink, @unchecked Sendable {
    private let handle: FileHandle
    private let total: Int64
    private var received: Int64
    private var meter = ProgressMeter()
    private let report: @Sendable (DownloadProgress) -> Void

    init(url: URL, offset: Int64, total: Int64, report: @escaping @Sendable (DownloadProgress) -> Void) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: UInt64(offset))
        received = offset
        self.total = total
        self.report = report
    }

    func begin(resumed: Bool) throws {
        guard !resumed else { return }
        try handle.truncate(atOffset: 0)
        received = 0
        meter = ProgressMeter()
    }

    func receive(_ data: Data) throws {
        try handle.write(contentsOf: data)
        received += Int64(data.count)
        if let progress = meter.update(received: received, total: total, at: ProcessInfo.processInfo.systemUptime) {
            report(progress)
        }
    }

    func close() { try? handle.close() }
}

/// Puts model files into the vault. Nothing gets its final name before it has passed its checks.
struct ModelInstaller: Sendable {
    enum Step: Sendable { case downloading(DownloadProgress), verifying(Double) }

    /// Which files passed their SHA-256 check. Size and date are kept too, so a file that was
    /// changed later no longer counts as verified, without hashing 11 GB at every launch.
    struct Record: Codable, Equatable { var sha256: String; var size: Int64; var modified: Date }

    static let reserve: Int64 = 2 << 30

    let vault: StorageVault
    private var recordsURL: URL { vault.models.appending(path: ".verified.json") }

    // MARK: Status

    func partialSize(_ component: ModelCatalog.Component) -> Int64 { fileInfo(vault.partialURL(for: component))?.size ?? 0 }

    func isInstalled(_ component: ModelCatalog.Component) -> Bool { fileInfo(vault.url(for: component)) != nil }

    func isVerified(_ component: ModelCatalog.Component) -> Bool {
        guard let info = fileInfo(vault.url(for: component)), let record = records()[component.id] else { return false }
        return record.sha256 == component.sha256 && record.size == info.size
            && abs(record.modified.timeIntervalSince(info.modified)) < 0.001
    }

    private func fileInfo(_ url: URL) -> (size: Int64, modified: Date)? {
        // Does not follow links: a link in models/ is not an installed model.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? Int64, let modified = attributes[.modificationDate] as? Date
        else { return nil }
        return (size, modified)
    }

    private func records() -> [String: Record] {
        (try? JSONDecoder().decode([String: Record].self, from: Data(contentsOf: recordsURL))) ?? [:]
    }

    private func setRecord(_ record: Record?, for component: ModelCatalog.Component) throws {
        var all = records()
        all[component.id] = record
        try JSONEncoder().encode(all).write(to: recordsURL, options: .atomic)
    }

    func checkSpace(for components: [ModelCatalog.Component]) throws {
        let missing = components.reduce(Int64(0)) { $0 + max(0, $1.bytes - partialSize($1)) }
        let free = try vault.freeSpace()
        guard free >= missing + Self.reserve else {
            throw ModelError.notEnoughSpace(needed: missing + Self.reserve, free: free)
        }
    }

    // MARK: Download

    func download(_ component: ModelCatalog.Component, gate: NetworkGate, step: @escaping @Sendable (Step) -> Void) async throws {
        let part = vault.partialURL(for: component)
        if partialSize(component) > component.bytes { try FileManager.default.removeItem(at: part) }
        let offset = partialSize(component)
        if offset < component.bytes {
            let writer = try PartWriter(url: part, offset: offset, total: component.bytes) { step(.downloading($0)) }
            defer { writer.close() }
            try await gate.stream(component.url, from: offset, maxBytes: component.bytes, into: writer)
            guard partialSize(component) == component.bytes else { throw ModelError.incomplete(component.filename) }
        }
        try verify(part, component, step: step)
        try install(part, component, verified: true)
    }

    // MARK: Import

    /// Copies a file the user already has. Uses no network, so it works while locked.
    func importFile(_ source: URL, as component: ModelCatalog.Component, verifyChecksum: Bool,
                    step: @escaping @Sendable (Step) -> Void) throws {
        let source = source.resolvingSymlinksInPath()
        guard let size = fileInfo(source)?.size else { throw ModelError.wrongFormat(source.lastPathComponent) }
        try checkFormat(source, named: source.lastPathComponent)
        if verifyChecksum, size != component.bytes { throw ModelError.wrongSize(source.lastPathComponent) }
        let free = try vault.freeSpace()
        guard free >= size + Self.reserve else { throw ModelError.notEnoughSpace(needed: size + Self.reserve, free: free) }

        // Its own name, so that an import never destroys a paused download.
        let copy = vault.url(for: component).appendingPathExtension("import.part")
        try? FileManager.default.removeItem(at: copy)
        do {
            try FileManager.default.copyItem(at: source, to: copy)
            // Check the copy, not the source: the copy is what the engine will load.
            if verifyChecksum { try verify(copy, component, step: step) }
            try install(copy, component, verified: verifyChecksum)
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
    }

    /// Finds the catalog entry a file belongs to: by name first, then by exact size.
    static func match(_ file: URL, in catalog: ModelCatalog) -> ModelCatalog.Component? {
        let components = catalog.models.flatMap(\.components)
        if let named = components.first(where: { $0.filename.lowercased() == file.lastPathComponent.lowercased() }) { return named }
        guard let size = try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return components.first { $0.bytes == Int64(size) }
    }

    // MARK: Checks

    private func checkFormat(_ file: URL, named name: String) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let head = Data(try handle.read(upToCount: 9) ?? Data())
        // GGUF starts with its name; safetensors with an 8-byte length and then JSON.
        guard head.starts(with: Data("GGUF".utf8)) || (head.count == 9 && head[8] == UInt8(ascii: "{")) else {
            throw ModelError.wrongFormat(name)
        }
    }

    private func verify(_ file: URL, _ component: ModelCatalog.Component, step: @Sendable (Step) -> Void) throws {
        var last = -1.0
        let digest = try FileDigest.sha256(of: file) { fraction in
            if fraction - last >= 0.01 || fraction >= 1 { last = fraction; step(.verifying(fraction)) }
        }
        guard digest == component.sha256 else {
            try? FileManager.default.removeItem(at: file)
            throw ModelError.checksumMismatch(component.filename)
        }
    }

    private func install(_ file: URL, _ component: ModelCatalog.Component, verified: Bool) throws {
        let target = vault.url(for: component)
        try setRecord(nil, for: component)
        guard rename(file.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        if verified, let info = fileInfo(target) {
            try setRecord(Record(sha256: component.sha256, size: info.size, modified: info.modified), for: component)
        }
    }

    // MARK: Removal

    func removePartial(_ component: ModelCatalog.Component) throws {
        let part = vault.partialURL(for: component)
        if FileManager.default.fileExists(atPath: part.path) { try FileManager.default.removeItem(at: part) }
    }

    func remove(_ component: ModelCatalog.Component) throws {
        try removePartial(component)
        let file = vault.url(for: component)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        try setRecord(nil, for: component)
    }
}
