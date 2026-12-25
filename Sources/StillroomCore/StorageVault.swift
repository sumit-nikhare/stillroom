import Foundation

public enum VaultError: Error, Equatable, LocalizedError {
    case unavailable(String)
    case unsafeFolder(String)
    case destinationExists(String)
    case insideItself

    public var errorDescription: String? {
        switch self {
        case .unavailable(let path): "The vault at \(path) is not available. If it is on an external disk, connect it."
        case .unsafeFolder(let path): "\(path) is a link or a file. The vault needs a real folder there."
        case .destinationExists(let path): "\(path) already exists. Choose another place."
        case .insideItself: "The vault cannot be moved into itself."
        }
    }
}

/// What the gallery needs to show an image and run it again.
public struct OutputRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var created: Date
    public var workflow: Workflow
    public var modelID: String
    public var prompt: String
    public var seed: UInt32
    public var width: Int
    public var height: Int
    public var steps: Int
    public var cfgScale: Double
    public var sampler: String
    public var negativePrompt: String?
    /// How many input images were saved with it, so the job can be run again.
    public var inputCount: Int
    public var hasMask: Bool

    /// Text for a PNG when the user chooses to export with metadata.
    public var summary: String {
        """
        \(prompt)
        \(negativePrompt.map { "Negative prompt: \($0)\n" } ?? "")Steps: \(steps), Sampler: \(sampler), CFG scale: \(cfgScale), Seed: \(seed), Size: \(width)x\(height), Model: \(modelID)
        """
    }

    public init(id: UUID = UUID(), created: Date = Date(), workflow: Workflow, modelID: String, prompt: String,
                seed: UInt32, width: Int, height: Int, steps: Int, cfgScale: Double, sampler: String,
                negativePrompt: String? = nil, inputCount: Int = 0, hasMask: Bool = false) {
        self.id = id
        // Stored as whole seconds, so a record reads back equal to what was saved.
        self.created = Date(timeIntervalSince1970: created.timeIntervalSince1970.rounded(.down))
        self.workflow = workflow
        self.modelID = modelID
        self.prompt = prompt
        self.seed = seed
        self.width = width
        self.height = height
        self.steps = steps
        self.cfgScale = cfgScale
        self.sampler = sampler
        self.negativePrompt = negativePrompt
        self.inputCount = inputCount
        self.hasMask = hasMask
    }
}

/// The one folder that holds everything the app stores: models, images and temporary files.
public struct StorageVault: Sendable, Equatable {
    static let locationKey = "vaultLocation"

    /// The `.noindex` suffix is what keeps private photos and prompts out of Spotlight.
    /// A `.metadata_never_index` file only works at the top of a disk, not in a folder.
    static let folderName = AppIdentity.name + ".noindex"

    /// Symlinks resolved, because the engine sandbox matches real paths.
    public let root: URL
    public var models: URL { root.appending(path: "models", directoryHint: .isDirectory) }
    public var outputs: URL { root.appending(path: "outputs", directoryHint: .isDirectory) }
    public var temporary: URL { root.appending(path: "tmp", directoryHint: .isDirectory) }

    public static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: folderName, directoryHint: .isDirectory)
    }

    /// Opens the vault, creating it if needed.
    public init(root: URL) throws {
        try Self.makeFolder(root)
        self.root = URL(filePath: root.resolvingSymlinksInPath().path(percentEncoded: false).realPath, directoryHint: .isDirectory)
        try prepare()
    }

    /// Opens the vault the user chose earlier, or the default one. A chosen vault that
    /// has gone missing is an error: recreating it would hide that the disk is unplugged.
    public static func open(defaults: UserDefaults = .standard) throws -> StorageVault {
        guard let saved = defaults.string(forKey: locationKey) else { return try StorageVault(root: defaultRoot) }
        guard FileManager.default.fileExists(atPath: saved) else { throw VaultError.unavailable(saved) }
        return try StorageVault(root: URL(filePath: saved, directoryHint: .isDirectory))
    }

    /// Goes back to the default place. The vault that was used before is left as it is.
    public static func forgetLocation(defaults: UserDefaults = .standard) { defaults.removeObject(forKey: locationKey) }

    private func prepare() throws {
        for folder in [models, outputs, temporary] + ModelCatalog.Directory.allCases.map({ models.appending(path: $0.rawValue) }) {
            try Self.makeFolder(folder)
        }
        // Has an effect only if the vault is the top of its own disk; see `folderName`.
        let marker = root.appending(path: ".metadata_never_index")
        if !FileManager.default.fileExists(atPath: marker.path) { try Data().write(to: marker) }
        for var folder in [models, temporary] {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        }
    }

    /// Private to the user. Refuses links, which could point the vault somewhere else.
    private static func makeFolder(_ url: URL) throws {
        let path = url.path(percentEncoded: false)
        if let type = try? FileManager.default.attributesOfItem(atPath: path.trimmingTrailingSlash)[.type] as? FileAttributeType {
            guard type == .typeDirectory else { throw VaultError.unsafeFolder(path) }
        } else {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    // MARK: Models

    public func url(for component: ModelCatalog.Component) -> URL {
        models.appending(path: component.directory.rawValue).appending(path: component.filename)
    }

    /// Unfinished files sit beside the finished ones, so moving them into place is instant.
    /// The engine ignores the `.part` extension.
    func partialURL(for component: ModelCatalog.Component) -> URL {
        url(for: component).appendingPathExtension("part")
    }

    public func freeSpace() throws -> Int64 {
        try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            // Some external disks do not report the first value.
            .flatMap { $0 > 0 ? $0 : nil }
            ?? Int64(root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0)
    }

    public func diskUsage(of folder: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))
        return (files?.allObjects as? [URL] ?? []).reduce(0) { total, file in
            total + Int64((try? file.resourceValues(forKeys: keys).totalFileAllocatedSize) ?? 0)
        }
    }

    // MARK: Temporary files

    /// Empties `tmp/`. Links inside it are removed, not followed.
    public func wipeTemporaryFiles() throws {
        for item in try FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: item)
        }
    }

    // MARK: Outputs

    public func imageURL(for id: UUID) -> URL { outputs.appending(path: "\(id.uuidString).png") }
    public func inputURL(for id: UUID, _ index: Int) -> URL { outputs.appending(path: "\(id.uuidString).input\(index + 1).png") }
    public func maskURL(for id: UUID) -> URL { outputs.appending(path: "\(id.uuidString).mask.png") }
    private func recordURL(for id: UUID) -> URL { outputs.appending(path: "\(id.uuidString).json") }

    /// Details go in the JSON file next to the image. The image itself never carries them.
    public func save(_ png: Data, record: OutputRecord, inputs: [Data] = [], mask: Data? = nil) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for (index, input) in inputs.enumerated() { try PNGMetadata.stripped(input).write(to: inputURL(for: record.id, index), options: .atomic) }
        if let mask { try PNGMetadata.stripped(mask).write(to: maskURL(for: record.id), options: .atomic) }
        try PNGMetadata.stripped(png).write(to: imageURL(for: record.id), options: .atomic)
        // Last, because an image without its record is ignored, but not the other way round.
        try encoder.encode(record).write(to: recordURL(for: record.id), options: .atomic)
    }

    /// Newest first. Files that cannot be read are skipped, not deleted.
    public func records() -> [OutputRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: outputs, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(OutputRecord.self, from: Data(contentsOf: $0)) }
            .filter { FileManager.default.fileExists(atPath: imageURL(for: $0.id).path) }
            .sorted { $0.created > $1.created }
    }

    /// Deletes the image, its details and the input photos saved with it.
    public func deleteOutput(_ id: UUID) throws {
        for file in try FileManager.default.contentsOfDirectory(at: outputs, includingPropertiesForKeys: nil)
        where file.lastPathComponent.hasPrefix(id.uuidString + ".") {
            try FileManager.default.removeItem(at: file)
        }
    }

    // MARK: Moving

    /// Moves the whole vault into `parent`, for example an external SSD, and remembers the
    /// new place. Stop the engine and any download first. The old copy is only removed
    /// after everything has been copied.
    public func move(into parent: URL, defaults: UserDefaults = .standard) throws -> StorageVault {
        let parent = parent.resolvingSymlinksInPath()
        let destination = parent.appending(path: Self.folderName, directoryHint: .isDirectory)
        let path = destination.path(percentEncoded: false).trimmingTrailingSlash
        guard !(path + "/").hasPrefix(root.path(percentEncoded: false).trimmingTrailingSlash + "/") else { throw VaultError.insideItself }
        guard !FileManager.default.fileExists(atPath: path) else { throw VaultError.destinationExists(path) }
        try FileManager.default.moveItem(at: root, to: destination)
        defaults.set(path, forKey: Self.locationKey)
        return try StorageVault(root: destination)
    }
}

extension String {
    var trimmingTrailingSlash: String { count > 1 && hasSuffix("/") ? String(dropLast()) : self }

    /// Fully resolved path. Foundation leaves `/var` and `/tmp` as they are; Seatbelt does not.
    var realPath: String {
        guard let resolved = realpath(self, nil) else { return self }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
