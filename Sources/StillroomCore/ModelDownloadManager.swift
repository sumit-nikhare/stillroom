import Foundation
import Observation

/// Model files as the UI sees them: status, downloads and offline import.
@MainActor @Observable
public final class ModelDownloadManager {
    public enum State: Equatable, Sendable {
        case notInstalled
        case waiting
        case downloading(DownloadProgress)
        case paused(received: Int64)
        case verifying(Double)
        case installed(verified: Bool)
        case failed(String)
    }

    static let autoRelockKey = "autoRelockOffline"

    public let catalog: ModelCatalog
    /// Keyed by component ID.
    public private(set) var states: [String: State] = [:]
    public private(set) var activeModelID: String?

    /// Turns Offline Lock back on as soon as no download is running. On by default.
    public var autoRelock: Bool { didSet { defaults.set(autoRelock, forKey: Self.autoRelockKey) } }

    @ObservationIgnored private let installer: ModelInstaller
    @ObservationIgnored private let gate: NetworkGate
    @ObservationIgnored private let licenses: LicenseStore
    @ObservationIgnored private let log: AuditLog
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var work: Task<Void, Error>?

    public init(catalog: ModelCatalog, vault: StorageVault, gate: NetworkGate, licenses: LicenseStore, log: AuditLog,
                defaults: UserDefaults = .standard) {
        self.catalog = catalog
        self.gate = gate
        self.licenses = licenses
        self.log = log
        self.defaults = defaults
        installer = ModelInstaller(vault: vault)
        autoRelock = defaults.object(forKey: Self.autoRelockKey) as? Bool ?? true
        refresh()
    }

    /// Reads the current state from disk. Touches no network.
    public func refresh() {
        for component in catalog.models.flatMap(\.components) { states[component.id] = stateOnDisk(component) }
    }

    private func stateOnDisk(_ component: ModelCatalog.Component) -> State {
        if installer.isInstalled(component) { return .installed(verified: installer.isVerified(component)) }
        let received = installer.partialSize(component)
        return received > 0 ? .paused(received: received) : .notInstalled
    }

    public func isInstalled(_ model: ModelCatalog.Model) -> Bool { model.components.allSatisfy(installer.isInstalled) }

    /// True when the license is accepted and every file is present.
    public func isReady(_ model: ModelCatalog.Model) -> Bool { licenses.isSatisfied(model.license) && isInstalled(model) }

    // MARK: Download

    /// Downloads whatever `model` is missing, resuming unfinished files. The user must have
    /// accepted the license and unlocked downloads; this never unlocks by itself.
    public func download(_ model: ModelCatalog.Model) async throws {
        guard activeModelID == nil else { throw ModelError.busy }
        guard licenses.isSatisfied(model.license) else { throw ModelError.licenseNotAccepted(model.license.name) }
        guard !gate.isLocked else { throw NetworkError.offlineLocked }
        defer { if autoRelock { gate.lockOffline() } }

        let missing = model.components.filter { !installer.isInstalled($0) }
        try installer.checkSpace(for: missing)
        activeModelID = model.id
        missing.forEach { states[$0.id] = .waiting }
        defer { activeModelID = nil; work = nil }

        for component in missing {
            do {
                try await run(component) { [installer, gate] step in
                    try await installer.download(component, gate: gate, step: step)
                }
            } catch {
                missing.filter { states[$0.id] == .waiting }.forEach { states[$0.id] = stateOnDisk($0) }
                throw error
            }
        }
    }

    /// Stops the download and keeps what has arrived. `download` continues from there.
    public func pause() { work?.cancel() }

    /// Stops the download and deletes this model's unfinished files.
    public func cancel(_ model: ModelCatalog.Model) async throws {
        if activeModelID == model.id {
            work?.cancel()
            while activeModelID == model.id { try await Task.sleep(for: .milliseconds(20)) }
        }
        for component in model.components { try installer.removePartial(component) }
        refresh()
    }

    // MARK: Import

    /// The catalog entry a file from Finder belongs to, if any.
    public func component(matching file: URL) -> ModelCatalog.Component? { ModelInstaller.match(file, in: catalog) }

    /// Installs a file from disk. Works with Offline Lock on.
    public func importFile(_ file: URL, as component: ModelCatalog.Component, verifyChecksum: Bool = true) async throws {
        guard activeModelID == nil else { throw ModelError.busy }
        let model = catalog.models.first { $0.components.contains(component) }
        if let model, !licenses.isSatisfied(model.license) { throw ModelError.licenseNotAccepted(model.license.name) }
        activeModelID = model?.id ?? component.id
        defer { activeModelID = nil; work = nil }
        try await run(component) { [installer] step in
            try installer.importFile(file, as: component, verifyChecksum: verifyChecksum, step: step)
        }
        log.add(.vault, .info, "Imported \(component.filename)\(verifyChecksum ? ", SHA-256 verified" : " without a checksum check")")
    }

    /// Deletes a model, except for files that another installed model also uses.
    public func remove(_ model: ModelCatalog.Model) throws {
        guard activeModelID == nil else { throw ModelError.busy }
        let shared = Set(catalog.models.filter { $0.id != model.id && isInstalled($0) }.flatMap(\.components).map(\.id))
        for component in model.components where !shared.contains(component.id) { try installer.remove(component) }
        refresh()
    }

    // MARK: Running

    private func run(_ component: ModelCatalog.Component,
                     _ body: @escaping @Sendable (@escaping @Sendable (ModelInstaller.Step) -> Void) async throws -> Void) async throws {
        // One ordered stream, so a late progress report can never overwrite the final state.
        let (steps, report) = AsyncStream.makeStream(of: ModelInstaller.Step.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task.detached(priority: .utility) {
            defer { report.finish() }
            try await body { report.yield($0) }
        }
        work = task
        do {
            try await withTaskCancellationHandler {
                for await step in steps {
                    states[component.id] = switch step {
                    case .downloading(let progress): .downloading(progress)
                    case .verifying(let fraction): .verifying(fraction)
                    }
                }
                try await task.value
            } onCancel: { task.cancel() }
            states[component.id] = stateOnDisk(component)
        } catch {
            let interrupted = error is CancellationError || error as? NetworkError == .offlineLocked
            states[component.id] = interrupted ? stateOnDisk(component) : .failed(error.localizedDescription)
            if !interrupted { log.add(.vault, .warning, error.localizedDescription) }
            throw error
        }
    }
}
