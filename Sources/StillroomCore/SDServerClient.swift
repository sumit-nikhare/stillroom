import Foundation

public enum EndpointError: Error, Equatable { case notLoopback(String) }

/// An address on this Mac. There is no way to build one that points anywhere else.
public struct LoopbackEndpoint: Sendable, Equatable {
    public static let host = "127.0.0.1"
    public let port: UInt16

    public init(port: UInt16) throws {
        guard port > 0 else { throw EndpointError.notLoopback("port 0") }
        self.port = port
    }

    /// Accepts only `http://127.0.0.1:<port>`. Names such as `localhost` are refused
    /// because they depend on name lookup.
    public init(url: URL) throws {
        guard url.scheme?.lowercased() == "http", url.host(percentEncoded: false) == Self.host,
              url.user == nil, url.password == nil, let port = url.port.flatMap(UInt16.init(exactly:)), port > 0,
              ["", "/"].contains(url.path), url.query == nil, url.fragment == nil
        else { throw EndpointError.notLoopback(url.host(percentEncoded: false) ?? url.absoluteString) }
        self.port = port
    }

    var api: URL { URL(string: "http://\(Self.host):\(port)/sdcpp/v1")! }
}

// MARK: Requests

public struct GenerationRequest: Encodable, Sendable, Equatable {
    struct Guidance: Encodable, Equatable { var txt_cfg: Double }
    struct Sampling: Encodable, Equatable {
        var sample_method: String
        var sample_steps: Int
        var custom_sigmas: [Double]?
        var guidance: Guidance
    }
    struct Selection: Encodable, Equatable { var recipe: String; var models: [String: String] }
    struct Tiling: Encodable, Equatable { var enabled = true }

    let prompt: String
    let negative_prompt: String?
    let width: Int
    let height: Int
    let seed: UInt32
    let ref_images: [Data]
    let init_image: Data?
    let mask_image: Data?
    /// Below 1 the engine skips denoising steps, so it is always sent.
    let strength: Double
    let sample_params: Sampling
    let model: Selection
    let vae_tiling_params = Tiling()
    let batch_count = 1
    let output_format = "png"
    /// Prompts and seeds stay out of the image file.
    let embed_image_metadata = false

    /// Images are PNG or JPEG data. `Data` is sent as base64, which is what the engine expects.
    public init(model: ModelCatalog.Model, prompt: String, negativePrompt: String? = nil, size: ImageSize, seed: UInt32,
                references: [Data] = [], initial: Data? = nil, mask: Data? = nil, strength: Double = 1,
                steps: Int? = nil, cfgScale: Double? = nil, sampler: String? = nil) {
        let cfg = cfgScale ?? model.parameters.cfgScale
        let steps = steps ?? model.parameters.steps
        self.prompt = Self.plain(prompt)
        // Has no effect at CFG 1, where only the positive prompt is evaluated.
        negative_prompt = cfg == 1 ? nil : negativePrompt.map(Self.plain)
        width = size.width
        height = size.height
        self.seed = seed
        ref_images = references
        init_image = initial
        mask_image = mask
        self.strength = strength
        // A sigma list fixes the number of steps, so it only fits the count it was made for.
        // For any other count send an empty list: leaving the field out would make the
        // engine use the recipe's own list and ignore the requested steps.
        let sigmas = model.parameters.sigmas.map { $0.count == steps + 1 ? $0 : [] }
        sample_params = Sampling(sample_method: sampler ?? model.parameters.sampler, sample_steps: steps,
                                 custom_sigmas: sigmas, guidance: Guidance(txt_cfg: cfg))
        self.model = Selection(recipe: model.recipe,
                               models: Dictionary(uniqueKeysWithValues: model.components.map { ($0.slot, $0.id) }))
    }

    /// The engine reads `<image:name>` in a prompt as a request to load an image. Text the
    /// user typed must stay text.
    static func plain(_ prompt: String) -> String { prompt.replacingOccurrences(of: "<image:", with: "< image:") }
}

// MARK: Responses

public struct EngineJob: Decodable, Sendable, Equatable {
    public enum Status: String, Decodable, Sendable { case queued, generating, completed, failed, cancelled }
    public struct Progress: Decodable, Sendable, Equatable {
        public let stage: String
        public let detail: String?
        public let completed: Int?
        public let total: Int?
    }
    struct Output: Decodable, Equatable { let b64_json: Data? }
    struct Result: Decodable, Equatable { let images: [Output]? }
    struct Failure: Decodable, Equatable { let code: String; let message: String }

    public let id: String
    public let status: Status
    public let progress: Progress?
    let result: Result?
    let error: Failure?

    public var image: Data? { result?.images?.first?.b64_json }
    public var isFinished: Bool { [.completed, .failed, .cancelled].contains(status) }

    /// Text for the progress overlay.
    public var statusText: String {
        guard status == .generating, let progress else { return status == .queued ? "Waiting…" : "" }
        switch progress.stage {
        case "sampling":
            guard let done = progress.completed, let total = progress.total else { return "Denoising…" }
            return "Denoising step \(min(done + 1, total))/\(total)…"
        case "conditioning": return "Reading the prompt…"
        case "vae_encode": return "Reading the images…"
        case "vae_decode": return "Decoding the image…"
        case "encoding": return "Saving…"
        default: return "Loading model…"
        }
    }
}

public struct EngineRecipe: Decodable, Sendable, Equatable { public let id: String }

public enum EngineAPIError: Error, Equatable, LocalizedError {
    case http(status: Int, message: String)
    case jobFailed(code: String, message: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .http(let status, let message): "The engine refused the request (\(status)): \(message)"
        case .jobFailed("out_of_memory", _): "The Mac ran out of memory. Try a smaller size, or close other apps."
        case .jobFailed(_, let message): "Generation failed: \(message)"
        case .invalidResponse: "The engine sent an answer the app does not understand."
        }
    }
}

// MARK: Client

/// Talks to `sd-server`, and only on 127.0.0.1.
public struct SDServerClient: Sendable {
    public let endpoint: LoopbackEndpoint
    private let key: String
    private let session: URLSession

    public init(endpoint: LoopbackEndpoint, key: String) { self.init(endpoint: endpoint, key: key, protocolClasses: []) }

    init(endpoint: LoopbackEndpoint, key: String, protocolClasses: [AnyClass]) {
        self.endpoint = endpoint
        self.key = key
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        // A proxy set in System Settings must never see prompts or photos.
        configuration.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: false, kCFNetworkProxiesHTTPSEnable as String: false,
            kCFNetworkProxiesSOCKSEnable as String: false, kCFNetworkProxiesProxyAutoConfigEnable as String: false,
        ]
        configuration.timeoutIntervalForRequest = 30
        if !protocolClasses.isEmpty { configuration.protocolClasses = protocolClasses }
        session = URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
    }

    /// Succeeds once the engine is ready.
    public func checkHealth() async throws { _ = try await send("GET", "capabilities") }

    public func recipes() async throws -> [EngineRecipe] {
        struct Answer: Decodable { let recipes: [EngineRecipe] }
        return try await decode(Answer.self, send("GET", "recipes")).recipes
    }

    /// Queues a job and returns its ID.
    public func submit(_ request: GenerationRequest) async throws -> String {
        struct Answer: Decodable { let id: String }
        return try await decode(Answer.self, send("POST", "img_gen", body: JSONEncoder().encode(request))).id
    }

    public func job(_ id: String) async throws -> EngineJob {
        try await decode(EngineJob.self, send("GET", "jobs/\(checked(id))"))
    }

    /// A running job stops at its next checkpoint, so it can still report `generating` for a while.
    public func cancel(_ id: String) async throws { _ = try await send("POST", "jobs/\(checked(id))/cancel") }

    /// Waits for a job and returns the image.
    public func result(of id: String, every interval: Duration = .milliseconds(500),
                       onUpdate: @Sendable (EngineJob) async -> Void = { _ in }) async throws -> Data {
        while true {
            let job = try await job(id)
            await onUpdate(job)
            switch job.status {
            case .completed:
                guard let image = job.image else { throw EngineAPIError.invalidResponse }
                return image
            case .failed: throw EngineAPIError.jobFailed(code: job.error?.code ?? "unknown", message: job.error?.message ?? "no reason given")
            case .cancelled: throw CancellationError()
            case .queued, .generating: try await Task.sleep(for: interval)
            }
        }
    }

    private func checked(_ id: String) throws -> String {
        guard id.wholeMatch(of: #/[A-Za-z0-9_-]{1,128}/#) != nil else { throw EngineAPIError.invalidResponse }
        return id
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw EngineAPIError.invalidResponse }
    }

    private func send(_ method: String, _ path: String, body: Data? = nil) async throws -> Data {
        var request = URLRequest(url: endpoint.api.appending(path: path))
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw EngineAPIError.invalidResponse }
        guard (200..<300).contains(status) else {
            throw EngineAPIError.http(status: status, message: Self.message(in: data))
        }
        return data
    }

    /// The engine reports errors either as `{"error": "text"}` or as `{"error": {"message": "text"}}`.
    private static func message(in data: Data) -> String {
        let error = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"]
        return error as? String ?? (error as? [String: Any])?["message"] as? String ?? "no reason given"
    }
}

private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
