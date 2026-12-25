import Foundation

/// The model list bundled with the app (`models.json`). Never fetched from the network.
public struct ModelCatalog: Decodable, Sendable {
    public struct License: Decodable, Sendable, Equatable {
        public let id: String
        public let name: String
        public let url: URL
        public let commercialUse: Bool
        public let requiresAcceptance: Bool
        public let acceptanceText: String?
    }

    /// The engine finds files by these folder names, so they are fixed.
    public enum Directory: String, Decodable, Sendable, CaseIterable {
        case diffusionModels = "diffusion_models"
        case textEncoders = "text_encoders"
        case vae
    }

    public struct Component: Decodable, Sendable, Equatable, Identifiable {
        public let slot: String
        public let label: String
        public let directory: Directory
        public let filename: String
        public let bytes: Int64
        public let sha256: String
        public let license: String
        public let url: URL
        public let note: String?

        /// Path below `models/`. The engine uses the same string as its file ID.
        public var id: String { "\(directory.rawValue)/\(filename)" }
    }

    public struct Parameters: Decodable, Sendable, Equatable {
        public let steps: Int
        public let cfgScale: Double
        public let sampler: String
        public let sigmaPreset: String?
        public let sigmas: [Double]?
        public let lockedByDefault: Bool
    }

    public struct Model: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        /// What the model is good for, in one sentence.
        public let summary: String
        public let recipe: String
        public let isDefault: Bool
        public let license: License
        public let maxReferenceImages: Int
        public let supportsTransparency: Bool
        public let parameters: Parameters
        public let components: [Component]
        public let totalBytes: Int64
    }

    public struct DimensionPreset: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let label: String
        public let width: Int
        public let height: Int
    }

    public struct LowMemory: Decodable, Sendable {
        public let maxPhysicalMemoryBytes: UInt64
        public let warnAboveDimension: Int
        public let engineArguments: [String]
    }

    public let schemaVersion: Int
    public let sizeMultiple: Int
    public let dimensionPresets: [DimensionPreset]
    public let engineArguments: [String]
    public let lowMemory: LowMemory
    public let models: [Model]

    public enum Problem: Error, Equatable { case unsupportedVersion(Int), invalid(String) }

    public init(contentsOf url: URL) throws {
        self = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        try validate()
    }

    /// Fails at launch rather than halfway through a 5 GB download.
    func validate() throws {
        guard schemaVersion == 1 else { throw Problem.unsupportedVersion(schemaVersion) }
        guard models.filter(\.isDefault).count == 1 else { throw Problem.invalid("there must be one default model") }
        for model in models {
            guard !model.license.requiresAcceptance || model.license.acceptanceText?.isEmpty == false else {
                throw Problem.invalid("\(model.id) has no license acceptance text")
            }
            guard model.totalBytes == model.components.reduce(0, { $0 + $1.bytes }) else {
                throw Problem.invalid("\(model.id) has a wrong total size")
            }
            for component in model.components {
                guard component.filename.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9._-]*\.(gguf|safetensors)/#) != nil else {
                    throw Problem.invalid("unsafe file name \(component.filename)")
                }
                guard component.sha256.wholeMatch(of: #/[0-9a-f]{64}/#) != nil, component.bytes > 0 else {
                    throw Problem.invalid("bad checksum or size for \(component.filename)")
                }
                if let reason = DownloadPolicy.violation(component.url) {
                    throw Problem.invalid("\(component.filename): \(reason)")
                }
            }
        }
    }

    public var defaultModel: Model { models.first(where: \.isDefault)! }

    /// Low Memory Mode is on by default on Macs with 16 GB or less.
    public func prefersLowMemory(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        physicalMemory <= lowMemory.maxPhysicalMemoryBytes
    }

    public func engineArguments(lowMemory enabled: Bool) -> [String] {
        engineArguments + (enabled ? lowMemory.engineArguments : [])
    }
}
