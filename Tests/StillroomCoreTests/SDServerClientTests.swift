import XCTest
@testable import StillroomCore

final class SDServerClientTests: CoreTestCase {
    private func makeClient() throws -> SDServerClient {
        SDServerClient(endpoint: try LoopbackEndpoint(port: 9999), key: "k", protocolClasses: [StubProtocol.self])
    }

    func testOnlyLoopbackAddressesExist() throws {
        XCTAssertEqual(try LoopbackEndpoint(url: URL(string: "http://127.0.0.1:8368")!).port, 8368)
        XCTAssertEqual(try LoopbackEndpoint(url: URL(string: "http://127.0.0.1:8368/")!).port, 8368)
        for refused in ["http://localhost:8368", "http://0.0.0.0:8368", "http://192.168.1.5:8368", "http://127.0.0.2:8368", "http://example.com:8368",
                        "http://127.0.0.1.example.com:8368", "http://127.0.0.1@example.com:8368", "http://user@127.0.0.1:8368", "http://[::1]:8368",
                        "http://2130706433:8368", "http://127.1:8368", "https://127.0.0.1:8368", "http://127.0.0.1", "http://127.0.0.1:0",
                        "http://127.0.0.1:99999", "http://127.0.0.1:8368/other", "file:///tmp/x"] {
            guard let url = URL(string: refused) else { continue }
            XCTAssertThrowsError(try LoopbackEndpoint(url: url), refused)
        }
        XCTAssertThrowsError(try LoopbackEndpoint(port: 0))
    }

    func testSendsTheKeyAndRefusesRedirects() async throws {
        StubProtocol.respond { _ in .redirect("https://example.com/steal") }
        let client = try makeClient()
        do { try await client.checkHealth(); XCTFail("expected a failure") } catch {}
        XCTAssertEqual(StubProtocol.requests.count, 1, "the redirect must not be followed")
        XCTAssertEqual(StubProtocol.requests[0].url?.absoluteString, "http://127.0.0.1:9999/sdcpp/v1/capabilities")
        XCTAssertEqual(StubProtocol.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer k")
    }

    private func json(_ request: GenerationRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
    }

    func testRequestBody() throws {
        let model = try bundledCatalog().defaultModel
        let body = try json(GenerationRequest(model: model, prompt: "p", negativePrompt: "n", size: ImageSize(width: 770, height: 1024), seed: .max, references: [Data("img".utf8)]))
        XCTAssertEqual(body["width"] as? Int, 768)
        XCTAssertEqual(body["seed"] as? UInt32, .max)
        XCTAssertEqual(body["ref_images"] as? [String], ["aW1n"])
        XCTAssertNil(body["negative_prompt"], "unused at CFG 1")
        XCTAssertEqual(body["embed_image_metadata"] as? Bool, false)
        XCTAssertEqual((body["vae_tiling_params"] as? [String: Bool])?["enabled"], true)
        let selection = try XCTUnwrap(body["model"] as? [String: Any])
        XCTAssertEqual(selection["recipe"] as? String, "qwen-image-21-turbo")
        XCTAssertEqual((selection["models"] as? [String: String])?["vae"], "vae/qwen_image_2.1_vae_bf16.safetensors")
        let sampling = try XCTUnwrap(body["sample_params"] as? [String: Any])
        XCTAssertEqual(sampling["custom_sigmas"] as? [Double], model.parameters.sigmas)
        XCTAssertEqual(sampling["sample_steps"] as? Int, 8)
    }

    func testAdvancedSettingsOverrideTheTurboSchedule() throws {
        let catalog = try bundledCatalog()
        let size = ImageSize(width: 768, height: 1024)
        let changed = try json(GenerationRequest(model: catalog.defaultModel, prompt: "p", negativePrompt: "n", size: size, seed: 1, steps: 12, cfgScale: 3))
        XCTAssertEqual(changed["negative_prompt"] as? String, "n")
        XCTAssertEqual((changed["sample_params"] as? [String: Any])?["custom_sigmas"] as? [Double], [], "an explicit empty list, or the recipe's 8 steps win")
        let flux = try json(GenerationRequest(model: catalog.models[1], prompt: "p", size: size, seed: 1))
        XCTAssertNil((flux["sample_params"] as? [String: Any])?["custom_sigmas"])
    }

    func testJobLifecycle() async throws {
        let client = try makeClient()
        nonisolated(unsafe) var polls = 0
        StubProtocol.respond { _ in
            polls += 1
            return .data(Data((polls < 3
                ? #"{"id":"job_1","kind":"img_gen","status":"generating","result":null,"error":null,"progress":{"stage":"sampling","detail":"","pass":1,"completed":\#(polls),"total":8,"unit":"steps"}}"#
                : #"{"id":"job_1","status":"completed","result":{"output_format":"png","images":[{"index":0,"b64_json":"cG5n"}]},"error":null}"#).utf8))
        }
        nonisolated(unsafe) var texts: [String] = []
        let image = try await client.result(of: "job_1", every: .milliseconds(1)) { texts.append($0.statusText) }
        XCTAssertEqual(image, Data("png".utf8))
        XCTAssertEqual(texts, ["Denoising step 2/8…", "Denoising step 3/8…", ""])
    }

    func testFailuresAreReported() async throws {
        let client = try makeClient()
        StubProtocol.respond { _ in .data(Data(#"{"id":"j","status":"failed","result":null,"error":{"code":"out_of_memory","message":"m"}}"#.utf8)) }
        await assertThrows(EngineAPIError.jobFailed(code: "out_of_memory", message: "m")) { _ = try await client.result(of: "j") }
        StubProtocol.respond { _ in .data(Data(#"{"error":"No current model is configured","code":"model_not_loaded"}"#.utf8), status: 503) }
        await assertThrows(EngineAPIError.http(status: 503, message: "No current model is configured")) { try await client.checkHealth() }
        StubProtocol.respond { _ in .data(Data(#"{"error":{"code":401,"message":"Invalid API Key"}}"#.utf8), status: 401) }
        await assertThrows(EngineAPIError.http(status: 401, message: "Invalid API Key")) { try await client.checkHealth() }
        StubProtocol.respond { _ in .data(Data()) }
        await assertThrows(EngineAPIError.invalidResponse) { _ = try await client.job("../../capabilities") }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }
}
