import AppKit
import StillroomCore
import SwiftUI
import UniformTypeIdentifiers

enum RunState: Equatable {
    case idle
    /// `fraction` is nil while the length of a stage is unknown. `finish` is an estimate.
    case running(text: String, fraction: Double?, since: Date, finish: Date? = nil)
    case failed(String)
}

/// A complete, repeatable generation: the settings plus the exact images that were sent.
struct GenerationJob: Sendable {
    var record: OutputRecord
    var inputs: [Data] = []
    var mask: Data?
}

/// The state of the app. Views read it and call its methods; they contain no logic of their own.
@MainActor @Observable
final class StudioModel {
    let catalog: ModelCatalog
    let downloads: ModelDownloadManager
    let engine: EngineProcessManager
    private(set) var vault: StorageVault

    var section: AppSection = .image
    /// The mode shown in the Image section.
    var workflow: Workflow = .generate
    var drafts: [Workflow: Draft] = Dictionary(uniqueKeysWithValues: Workflow.allCases.map { ($0, Draft($0)) })
    var settings = GenerationSettings()
    var modelID: String { didSet { defaults.set(modelID, forKey: "modelID"); resetAdvanced() } }

    private(set) var run: RunState = .idle
    private(set) var runningWorkflow: Workflow?
    /// The latest result of each workflow.
    private(set) var results: [Workflow: OutputRecord] = [:]
    private(set) var history: [OutputRecord] = []
    /// The image open in the history.
    var selectedRecordID: UUID?

    private(set) var isOfflineLocked: Bool
    private(set) var acceptedLicenses: Set<String> = []
    private(set) var logEntries: [AuditEntry] = []
    var showsLogs = false { didSet { if showsLogs { logEntries = log.entries } } }
    var showsInspector = true
    /// A problem that needs an alert, such as a file that could not be read.
    var alert: String?

    var stripsMetadata: Bool { didSet { defaults.set(stripsMetadata, forKey: "stripMetadataOnExport") } }
    var lowMemory: Bool {
        didSet {
            defaults.set(lowMemory, forKey: "lowMemoryMode")
            engine.arguments = catalog.engineArguments(lowMemory: lowMemory)
        }
    }
    var idleMinutes: Int {
        didSet {
            defaults.set(idleMinutes, forKey: "idleMinutes")
            engine.idleTimeout = .seconds(idleMinutes * 60)
        }
    }

    @ObservationIgnored private let gate: NetworkGate
    @ObservationIgnored private let log: AuditLog
    @ObservationIgnored private let licenses: LicenseStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var samplingBegan: (date: Date, step: Int)?
    @ObservationIgnored private var logRefresh: Task<Void, Never>?
    @ObservationIgnored private var images = NSCache<NSString, CGImage>()

    // MARK: Setup

    init(resources: URL, vault: StorageVault, defaults: UserDefaults = .standard, enginePort: UInt16 = EngineProcessManager.defaultPort) throws {
        let log = AuditLog()
        let gate = NetworkGate(defaults: defaults, log: log)
        let licenses = LicenseStore(defaults: defaults)
        let catalog = try ModelCatalog(contentsOf: resources.appending(path: "models.json"))
        let lowMemory = defaults.object(forKey: "lowMemoryMode") as? Bool ?? catalog.prefersLowMemory()
        let idleMinutes = max(1, defaults.object(forKey: "idleMinutes") as? Int ?? 5)
        self.log = log
        self.gate = gate
        self.licenses = licenses
        self.catalog = catalog
        self.vault = vault
        self.defaults = defaults
        self.lowMemory = lowMemory
        self.idleMinutes = idleMinutes
        stripsMetadata = defaults.object(forKey: "stripMetadataOnExport") as? Bool ?? true
        isOfflineLocked = gate.isLocked
        let savedModel = defaults.string(forKey: "modelID")
        modelID = catalog.models.first { $0.id == savedModel }?.id ?? catalog.defaultModel.id
        downloads = ModelDownloadManager(catalog: catalog, vault: vault, gate: gate, licenses: licenses, log: log, defaults: defaults)
        engine = EngineProcessManager(files: EngineFiles(resources: resources), vault: vault, log: log, arguments: catalog.engineArguments(lowMemory: lowMemory),
                                      idleTimeout: .seconds(idleMinutes * 60), preferredPort: enginePort)
        // Left over if the app crashed. Everything in here is temporary by definition.
        try? vault.wipeTemporaryFiles()
        acceptedLicenses = Set(catalog.models.map(\.license).filter(licenses.isSatisfied).map(\.id))
        history = vault.records()
        resetAdvanced()
        section = downloads.isReady(model) ? .image : .models

        gate.observe { [weak self] locked in Task { @MainActor in self?.isOfflineLocked = locked } }
        log.observe { [weak self] _ in Task { @MainActor in self?.scheduleLogRefresh() } }
    }

    /// For quitting. Everything here is synchronous, because the process is about to end.
    func shutDown() {
        runTask?.cancel()
        downloads.pause()
        engine.stopNow()
        try? vault.wipeTemporaryFiles()
    }

    /// The engine can print hundreds of lines a second, so the drawer updates a few times a second at most.
    private func scheduleLogRefresh() {
        guard showsLogs, logRefresh == nil else { return }
        logRefresh = Task {
            try? await Task.sleep(for: .milliseconds(250))
            logEntries = log.entries
            logRefresh = nil
        }
    }

    func clearLogs() {
        log.clear()
        logEntries = []
    }

    func open(_ workflow: Workflow) {
        self.workflow = workflow
        section = .image
    }

    // MARK: Model and settings

    var model: ModelCatalog.Model { catalog.models.first { $0.id == modelID } ?? catalog.defaultModel }
    var isModelReady: Bool { acceptedLicenses.contains(model.license.id) && downloads.isInstalled(model) }

    func accept(_ license: ModelCatalog.License) {
        licenses.accept(license)
        acceptedLicenses.insert(license.id)
    }

    /// Back to the values the model was made for.
    func resetAdvanced() {
        settings.advanced = false
        settings.steps = model.parameters.steps
        settings.cfgScale = model.parameters.cfgScale
        settings.sampler = model.parameters.sampler
        settings.negativePrompt = ""
    }

    func size(for workflow: Workflow) -> ImageSize {
        switch settings.sizeMode {
        case .matchSubject:
            guard let image = drafts[workflow]?.subject?.image else { fallthrough }
            return ImageSize(shapedLike: image.width, image.height)
        case .preset:
            let preset = catalog.dimensionPresets.first { settings.sizeMode == .preset($0.id) } ?? catalog.dimensionPresets[0]
            return ImageSize(width: preset.width, height: preset.height)
        case .custom:
            return ImageSize(width: settings.customWidth, height: settings.customHeight)
        }
    }

    func sizeWarning(for workflow: Workflow) -> String? {
        size(for: workflow).isRisky(limit: catalog.lowMemory.warnAboveDimension, lowMemory: catalog.prefersLowMemory())
            ? "Above \(catalog.lowMemory.warnAboveDimension) pixels, a 16 GB Mac may run out of memory." : nil
    }

    // MARK: Drafts

    private func builder(_ workflow: Workflow) -> PromptBuilder {
        let draft = drafts[workflow]!
        return PromptBuilder(workflow: workflow, instruction: draft.instruction, referenceCount: draft.references.compactMap { $0 }.count,
                             pose: workflow == .pose ? draft.pose : nil, keepsIdentity: draft.keepsIdentity, hasMask: MaskRenderer.hasPaint(draft.strokes))
    }

    func automaticPrompt(_ workflow: Workflow) -> String { builder(workflow).prompt }

    /// Exactly what the engine will be given.
    func finalPrompt(_ workflow: Workflow) -> String {
        let draft = drafts[workflow]!
        let prompt = draft.customPrompt ?? automaticPrompt(workflow)
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        return draft.transparent && model.supportsTransparency ? PromptFormat.transparent(prompt) : prompt
    }

    /// Why the Generate button is off, or nil when everything is ready.
    func missingInput(_ workflow: Workflow) -> String? {
        if !isModelReady { return "Install a model first" }
        if workflow.needsSubject, drafts[workflow]?.subject == nil { return "Add a subject photo" }
        if finalPrompt(workflow).isEmpty {
            switch workflow {
            case .generate: return "Describe the image"
            case .clothes: return "Add an outfit photo or describe the clothes"
            case .pose: return "Choose a pose, add a pose photo or describe it"
            case .studio: return "Describe the edit"
            }
        }
        return nil
    }

    enum Well: Hashable { case subject, reference(Int) }

    func image(_ well: Well, _ workflow: Workflow) -> ImportedImage? {
        switch well {
        case .subject: drafts[workflow]?.subject
        case .reference(let index): drafts[workflow]?.references[index]
        }
    }

    func set(_ image: ImportedImage?, _ well: Well, _ workflow: Workflow) {
        switch well {
        case .subject:
            drafts[workflow]?.subject = image
            // A mask belongs to the photo it was painted on.
            drafts[workflow]?.strokes = []
            results[workflow] = nil
            if image != nil, settings.sizeMode == .preset("portrait") { settings.sizeMode = .matchSubject }
        case .reference(let index):
            drafts[workflow]?.references[index] = image
        }
    }

    func add(_ url: URL, _ well: Well, _ workflow: Workflow) async {
        do {
            // Large photos take a moment to decode.
            let image = try await Task.detached { try ImportedImage(contentsOf: url) }.value
            set(image, well, workflow)
        } catch { alert = error.localizedDescription }
    }

    func add(_ data: Data, _ well: Well, _ workflow: Workflow) async {
        do {
            let image = try await Task.detached { try ImportedImage(data: data) }.value
            set(image, well, workflow)
        } catch { alert = error.localizedDescription }
    }

    /// Takes a photo from a drop or a paste. Accepts files and image data only: a web
    /// address is never loaded.
    @discardableResult
    func add(_ providers: [NSItemProvider], _ well: Well, _ workflow: Workflow) -> Bool {
        let isFile = { (provider: NSItemProvider) in provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        if let provider = providers.first(where: isFile) {
            _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                guard let url, url.isFileURL else { return }
                Task { await self?.add(url, well, workflow) }
            }
        } else if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) {
            _ = provider.loadDataRepresentation(for: .image) { [weak self] data, _ in
                guard let data else { return }
                Task { await self?.add(data, well, workflow) }
            }
        } else { return false }
        return true
    }

    /// Where a photo pasted with the keyboard goes: the first empty slot, or else the subject.
    func pasteTarget(_ workflow: Workflow) -> Well? {
        guard workflow.needsSubject, let draft = drafts[workflow] else { return nil }
        if draft.subject == nil { return .subject }
        return draft.references.firstIndex { $0 == nil }.map(Well.reference) ?? .subject
    }

    /// Handles Command-V. Returns false when the clipboard has no picture, so that text
    /// still goes to the text field.
    func paste(from pasteboard: NSPasteboard, into workflow: Workflow) -> Bool {
        guard !isRunning, let well = pasteTarget(workflow) else { return false }
        if let url = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]]) as? [URL])?.first {
            Task { await add(url, well, workflow) }
            return true
        }
        // Text copied from a web page can come with a picture; the user means the text.
        guard pasteboard.string(forType: .string) == nil,
              let type = pasteboard.types?.first(where: { UTType($0.rawValue)?.conforms(to: .image) == true }), let data = pasteboard.data(forType: type) else { return false }
        Task { await add(data, well, workflow) }
        return true
    }

    func swapImages(_ workflow: Workflow) {
        guard let subject = drafts[workflow]?.subject, let reference = drafts[workflow]?.references.first ?? nil else { return }
        set(reference, .subject, workflow)
        set(subject, .reference(0), workflow)
    }

    // MARK: Generating

    var isRunning: Bool { if case .running = run { true } else { false } }

    func generate(_ workflow: Workflow) {
        guard !isRunning, missingInput(workflow) == nil else { return }
        do {
            try start(makeJob(workflow))
        } catch { run = .failed(error.localizedDescription) }
    }

    func makeJob(_ workflow: Workflow) throws -> GenerationJob {
        let draft = drafts[workflow]!
        let size = size(for: workflow)
        if settings.randomSeed { settings.seed = .random(in: 0...UInt32(Int32.max)) }
        let inputs = workflow.needsSubject ? ([draft.subject] + draft.references).compactMap { $0?.png } : []
        let masked = workflow == .studio && MaskRenderer.hasPaint(draft.strokes)
        let usesNegative = settings.advanced && settings.cfgScale != 1 && !settings.negativePrompt.isEmpty
        let record = OutputRecord(workflow: workflow, modelID: model.id, prompt: finalPrompt(workflow), seed: settings.seed, width: size.width, height: size.height,
                                  steps: settings.steps, cfgScale: settings.cfgScale, sampler: settings.sampler,
                                  negativePrompt: usesNegative ? settings.negativePrompt : nil, inputCount: inputs.count, hasMask: masked)
        return GenerationJob(record: record, inputs: inputs, mask: masked ? try MaskRenderer.png(draft.strokes, size: size) : nil)
    }

    /// Repeats an earlier generation with the same settings and photos.
    func rerun(_ record: OutputRecord, newSeed: Bool) {
        guard !isRunning else { return }
        guard let model = catalog.models.first(where: { $0.id == record.modelID }), acceptedLicenses.contains(model.license.id), downloads.isInstalled(model) else {
            alert = "The model used for this image is not installed."
            return
        }
        do {
            var copy = record
            copy.id = UUID()
            copy.created = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
            if newSeed { copy.seed = .random(in: 0...UInt32(Int32.max)) }
            let inputs = try (0..<record.inputCount).map { try Data(contentsOf: vault.inputURL(for: record.id, $0)) }
            let mask = record.hasMask ? try Data(contentsOf: vault.maskURL(for: record.id)) : nil
            open(record.workflow)
            start(GenerationJob(record: copy, inputs: inputs, mask: mask))
        } catch { alert = "The photos used for this image are missing: \(error.localizedDescription)" }
    }

    private func start(_ job: GenerationJob) {
        let workflow = job.record.workflow, began = Date()
        runningWorkflow = workflow
        samplingBegan = nil
        run = .running(text: engine.isRunning ? "Preparing…" : "Starting the engine…", fraction: nil, since: began)
        // Keeps the Mac awake for as long as this takes.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Generating an image")
        runTask = Task {
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                try await perform(job, began: began)
                run = .idle
            } catch is CancellationError {
                run = .idle
            } catch {
                run = .failed(error.localizedDescription)
            }
            runningWorkflow = nil
            // A generation takes minutes, so people switch away. Bounces the Dock icon once.
            if !NSApplication.shared.isActive { NSApplication.shared.requestUserAttention(.informationalRequest) }
        }
    }

    private func perform(_ job: GenerationJob, began: Date) async throws {
        let record = job.record
        guard let model = catalog.models.first(where: { $0.id == record.modelID }) else { return }
        let size = ImageSize(width: record.width, height: record.height)
        let original = job.mask == nil ? nil : try job.inputs.first.map { try ImageTools.filled(ImageTools.decode($0), size: size) }
        let request = GenerationRequest(model: model, prompt: record.prompt, negativePrompt: record.negativePrompt, size: size, seed: record.seed,
                                        references: job.inputs, initial: try original.map(ImageTools.png), mask: job.mask,
                                        steps: record.steps, cfgScale: record.cfgScale, sampler: record.sampler)
        let generated = try await engine.generate(request) { [weak self] update in
            await self?.show(update, began: began)
        }
        let image = try await Task.detached {
            guard let original, let mask = job.mask else { return generated }
            // The engine's mask works in coarse blocks. This puts every unpainted pixel back.
            return try ImageTools.png(ImageTools.composite(original: original, edited: ImageTools.decode(generated),
                                                           mask: MaskRenderer.softened(ImageTools.decode(mask), feather: 8)))
        }.value
        try vault.save(image, record: record, inputs: job.inputs, mask: job.mask)
        results[record.workflow] = record
        reloadHistory()
    }

    private func show(_ job: EngineJob, began: Date) {
        guard isRunning, !job.isFinished else { return }
        let text = job.statusText.isEmpty ? "Preparing…" : job.statusText
        var fraction: Double?, finish: Date?
        if job.progress?.stage == "sampling", let done = job.progress?.completed, let total = job.progress?.total, total > 0 {
            fraction = Double(done) / Double(total)
            if samplingBegan == nil { samplingBegan = (.now, done) }
            // The steps take equally long, so finished ones predict the rest.
            if let start = samplingBegan, done > start.step {
                finish = .now.addingTimeInterval(Date.now.timeIntervalSince(start.date) / Double(done - start.step) * Double(total - done))
            }
        }
        run = .running(text: text, fraction: fraction, since: began, finish: finish)
    }

    func cancel() {
        guard case .running(_, _, let since, _) = run else { return }
        run = .running(text: "Cancelling…", fraction: nil, since: since)
        runTask?.cancel()
    }

    func dismissError() { if case .failed = run { run = .idle } }

    // MARK: Results

    func show(result record: OutputRecord) { results[record.workflow] = record }

    func reloadHistory() { history = vault.records() }

    func image(for record: OutputRecord, maxSide: Int = 2048) -> CGImage? {
        cached("\(record.id)-\(maxSide)") { ImageTools.load(vault.imageURL(for: record.id), maxSide: maxSide) }
    }

    /// The subject photo cropped like the result, for the before and after slider.
    func before(_ record: OutputRecord) -> CGImage? {
        guard record.inputCount > 0 else { return nil }
        return cached("\(record.id)-before") {
            ImageTools.load(vault.inputURL(for: record.id, 0), maxSide: 2048)
                .flatMap { try? ImageTools.filled($0, size: ImageSize(width: record.width, height: record.height)) }
        }
    }

    private func cached(_ key: String, _ make: () -> CGImage?) -> CGImage? {
        if let image = images.object(forKey: key as NSString) { return image }
        guard let image = make() else { return nil }
        images.setObject(image, forKey: key as NSString)
        return image
    }

    /// PNG for saving or copying. Clean unless the user turned metadata on.
    func exportData(_ record: OutputRecord) throws -> Data {
        let png = try Data(contentsOf: vault.imageURL(for: record.id))
        return stripsMetadata ? try PNGMetadata.stripped(png) : try PNGMetadata.adding(record.summary, to: png)
    }

    func copy(_ record: OutputRecord) {
        do {
            let data = try exportData(record)
            // Without this, Universal Clipboard would offer the image to the user's other devices.
            NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
            NSPasteboard.general.setData(data, forType: .png)
        } catch { alert = error.localizedDescription }
    }

    func save(_ record: OutputRecord) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(AppIdentity.name) \(record.seed).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try exportData(record).write(to: url, options: .atomic) } catch { alert = error.localizedDescription }
    }

    func reveal(_ record: OutputRecord) { NSWorkspace.shared.activateFileViewerSelecting([vault.imageURL(for: record.id)]) }

    /// Chains edits: the result becomes the subject of the next workflow.
    func useAsSubject(_ record: OutputRecord, in workflow: Workflow) async {
        await add(vault.imageURL(for: record.id), .subject, workflow)
        open(workflow)
    }

    func delete(_ record: OutputRecord) {
        do {
            try vault.deleteOutput(record.id)
            for (workflow, result) in results where result.id == record.id { results[workflow] = nil }
            images.removeAllObjects()
            history = vault.records()
        } catch { alert = error.localizedDescription }
    }

    // MARK: Network and downloads

    /// All files of a model as one download.
    func progress(of model: ModelCatalog.Model) -> DownloadProgress {
        var total = DownloadProgress(received: 0, total: model.totalBytes, bytesPerSecond: nil)
        for component in model.components {
            switch downloads.states[component.id] {
            case .installed, .verifying: total.received += component.bytes
            case .paused(let received): total.received += received
            case .downloading(let progress):
                total.received += progress.received
                total.bytesPerSecond = progress.bytesPerSecond
            default: break
            }
        }
        return total
    }

    func lockOffline() { gate.lockOffline() }

    /// Call only from a button that says it allows downloads.
    func unlockDownloads() { gate.unlock() }

    func download(_ model: ModelCatalog.Model) {
        Task {
            do { try await downloads.download(model) } catch is CancellationError {} catch NetworkError.offlineLocked {} catch { alert = error.localizedDescription }
        }
    }

    func cancelDownload(_ model: ModelCatalog.Model) {
        Task { do { try await downloads.cancel(model) } catch { alert = error.localizedDescription } }
    }

    func remove(_ model: ModelCatalog.Model) {
        Task {
            // The engine may have the files open.
            await engine.stop()
            do { try downloads.remove(model) } catch { alert = error.localizedDescription }
        }
    }

    /// Imports files chosen in Finder. `verify` checks each against its SHA-256 hash.
    func importModels(_ files: [URL], verify: Bool) async {
        for file in files {
            guard let component = downloads.component(matching: file) else {
                alert = "\(file.lastPathComponent) does not match any file in the model list. Keep the original file name."
                continue
            }
            do { try await downloads.importFile(file, as: component, verifyChecksum: verify) } catch { alert = error.localizedDescription }
        }
    }

    func unloadEngine() { Task { await engine.stop() } }

    func wipeTemporaryFiles() {
        guard !engine.isRunning, !isRunning else { alert = "Unload the engine first. It is using the temporary folder."; return }
        do { try vault.wipeTemporaryFiles() } catch { alert = error.localizedDescription }
    }
}
