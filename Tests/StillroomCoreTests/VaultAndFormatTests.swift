import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import StillroomCore

final class VaultAndFormatTests: CoreTestCase {
    private func makeVault() throws -> StorageVault { try StorageVault(root: folder.appending(path: "vault")) }

    // MARK: Vault

    func testLayoutPermissionsAndExclusions() throws {
        let vault = try makeVault()
        for path in ["models/diffusion_models", "models/text_encoders", "models/vae", "outputs", "tmp", ".metadata_never_index"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: vault.root.appending(path: path).path), path)
        }
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: vault.root.path)[.posixPermissions] as? Int, 0o700)
        for folder in [vault.models, vault.temporary] {
            XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true, folder.path)
        }
        XCTAssertEqual(StorageVault.defaultRoot.lastPathComponent, "Stillroom.noindex", "the suffix keeps the vault out of Spotlight")
        XCTAssertTrue(vault.root.path.hasPrefix("/private/"), "the sandbox needs real paths")
        XCTAssertGreaterThan(try vault.freeSpace(), 0)
    }

    func testRefusesLinkedFolders() throws {
        let vault = try makeVault()
        try FileManager.default.removeItem(at: vault.models)
        try FileManager.default.createSymbolicLink(at: vault.models, withDestinationURL: folder)
        XCTAssertThrowsError(try makeVault())
    }

    func testWipeRemovesLinksButNotTheirTargets() throws {
        let vault = try makeVault()
        let outside = folder.appending(path: "photo.png")
        try Data("mine".utf8).write(to: outside)
        try Data("temp".utf8).write(to: vault.temporary.appending(path: "a"))
        try FileManager.default.createSymbolicLink(at: vault.temporary.appending(path: "b"), withDestinationURL: outside)
        try vault.wipeTemporaryFiles()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: vault.temporary.path), [])
        XCTAssertEqual(try Data(contentsOf: outside), Data("mine".utf8))
    }

    func testOutputsRoundTrip() throws {
        let vault = try makeVault()
        let old = OutputRecord(created: .now.addingTimeInterval(-60), workflow: .generate, modelID: "m", prompt: "old", seed: 1, width: 768, height: 1024, steps: 8, cfgScale: 1, sampler: "euler")
        let new = OutputRecord(workflow: .clothes, modelID: "m", prompt: "new", seed: .max, width: 768, height: 1024, steps: 8, cfgScale: 1, sampler: "euler")
        try vault.save(makePNG(), record: old)
        try vault.save(makePNG(), record: new, inputs: [makePNG(), makePNG()], mask: makePNG())
        XCTAssertNil(try Data(contentsOf: vault.inputURL(for: new.id, 1)).range(of: Data("SECRET".utf8)))
        try Data("damaged".utf8).write(to: vault.outputs.appending(path: "x.json"))
        XCTAssertEqual(vault.records(), [new, old])
        try vault.deleteOutput(new.id)
        XCTAssertEqual(vault.records(), [old])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: vault.outputs.path).contains { $0.hasPrefix(new.id.uuidString) }, "input photos must go too")
    }

    func testMoveAndMissingDisk() throws {
        let vault = try makeVault()
        try Data("keep".utf8).write(to: vault.outputs.appending(path: "note"))
        XCTAssertThrowsError(try vault.move(into: vault.outputs, defaults: defaults))
        let disk = folder.appending(path: "disk")
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        let moved = try vault.move(into: disk, defaults: defaults)
        XCTAssertEqual(moved.root.lastPathComponent, "Stillroom.noindex")
        XCTAssertEqual(try Data(contentsOf: moved.outputs.appending(path: "note")), Data("keep".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.root.path))
        XCTAssertEqual(try StorageVault.open(defaults: defaults), moved)
        try FileManager.default.moveItem(at: disk, to: folder.appending(path: "unplugged"))
        XCTAssertThrowsError(try StorageVault.open(defaults: defaults)) { XCTAssertTrue($0 is VaultError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: disk.path), "a missing vault must not be recreated")
    }

    // MARK: PNG

    private func makePNG(metadata: Bool = true) throws -> Data {
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 0.5))
        context.fill(CGRect(x: 0, y: 0, width: 5, height: 5))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        let properties = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: "SECRET PROMPT"],
                          kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "SECRET SEED"]] as CFDictionary
        CGImageDestinationAddImage(destination, context.makeImage()!, metadata ? properties : nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func pixels(_ png: Data) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)?.dataProvider?.data) as Data
    }

    func testStrippingRemovesMetadataAndKeepsPixels() throws {
        let original = try makePNG()
        XCTAssertNotNil(original.range(of: Data("SECRET PROMPT".utf8)), "the test image must contain metadata")
        let clean = try PNGMetadata.stripped(original + Data("SECRET TRAILER".utf8))
        XCTAssertNil(clean.range(of: Data("SECRET".utf8)))
        XCTAssertEqual(try pixels(clean), try pixels(original))
        XCTAssertThrowsError(try PNGMetadata.stripped(Data("not a png".utf8)))
        XCTAssertThrowsError(try PNGMetadata.stripped(original.prefix(60)))
    }

    // MARK: Sizes and prompts

    func testSnapsToMultiplesOf32() {
        for (input, expected) in [(768, 768), (1024, 1024), (783, 768), (784, 800), (1000, 992), (1, 256), (9999, 2048), (-5, 256)] {
            XCTAssertEqual(ImageSize.snap(input), expected, "\(input)")
        }
        for value in 0...2100 { XCTAssertEqual(ImageSize.snap(value) % 32, 0) }
        XCTAssertTrue(ImageSize(width: 1312, height: 1024).isRisky(limit: 1280, lowMemory: true))
        XCTAssertFalse(ImageSize(width: 1280, height: 1280).isRisky(limit: 1280, lowMemory: true))
        XCTAssertFalse(ImageSize(width: 2048, height: 2048).isRisky(limit: 1280, lowMemory: false))
    }

    func testTransparentPromptUsesTheOfficialWording() {
        let expected = "This is an RGBA image with transparency. A red coat. The image has alpha channel and the background is transparent."
        XCTAssertEqual(PromptFormat.transparent("A red coat"), expected)
        XCTAssertEqual(PromptFormat.transparent(" A red coat. \n"), expected)
        XCTAssertEqual(PromptFormat.transparent(expected), expected, "wrapping twice must change nothing")
    }

    // MARK: SHA-256

    func testDigestMatchesKnownValues() throws {
        let file = folder.appending(path: "f")
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(try FileDigest.sha256(of: file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let large = Data((0..<9_000_001).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try large.write(to: file)
        var last = 0.0
        XCTAssertEqual(try FileDigest.sha256(of: file) { last = $0 }, sha256(large))
        XCTAssertEqual(last, 1)
    }

    func testDigestDoesNotLoadTheFileIntoMemory() throws {
        let file = folder.appending(path: "big")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 1 << 30)
        try handle.close()
        func footprint() -> UInt64 {
            var info = rusage_info_v4()
            withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ = proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
            return info.ri_phys_footprint
        }
        let before = footprint()
        var peak = before
        _ = try FileDigest.sha256(of: file) { _ in peak = max(peak, footprint()) }
        XCTAssertLessThan(peak - min(before, peak), 64 << 20, "hashing 1 GB must not need more than 64 MB")
    }

    // MARK: Catalog

    func testBundledCatalog() throws {
        let catalog = try bundledCatalog()
        let qwen = catalog.defaultModel
        XCTAssertEqual(qwen.id, "qwen-image-21-turbo")
        XCTAssertEqual(qwen.components.map(\.slot), ["diffusion_model", "llm", "llm_vision", "vae"])
        XCTAssertEqual(qwen.parameters.steps, 8)
        XCTAssertEqual(qwen.parameters.cfgScale, 1)
        XCTAssertEqual(qwen.parameters.sampler, "euler")
        XCTAssertEqual(qwen.parameters.sigmas, [1.0, 0.978453, 0.95418, 0.926626, 0.89508, 0.845148, 0.704534, 0.414568, 0.0])
        XCTAssertTrue(qwen.license.requiresAcceptance)
        XCTAssertFalse(qwen.license.commercialUse)
        XCTAssertEqual(catalog.models.last?.license.id, "apache-2.0")
        XCTAssertEqual(catalog.sizeMultiple, ImageSize.multiple)
        for preset in catalog.dimensionPresets { XCTAssertEqual(ImageSize(width: preset.width, height: preset.height), .init(width: preset.width, height: preset.height)) }
        XCTAssertTrue(catalog.prefersLowMemory(physicalMemory: 16 << 30))
        XCTAssertFalse(catalog.prefersLowMemory(physicalMemory: 24 << 30))
        XCTAssertTrue(catalog.engineArguments(lowMemory: false).contains("--vae-tiling"))
    }

    func testRejectsATamperedCatalog() throws {
        let text = try String(contentsOf: bundledResources.appending(path: "models.json"), encoding: .utf8)
        for (from, to) in [("https://huggingface.co/AtomicChat", "https://example.com/AtomicChat"), ("https://huggingface.co/AtomicChat", "http://huggingface.co/AtomicChat"),
                           ("\"Qwen-Image-2.1-Turbo-AD-Q4_K.gguf\"", "\"../../evil.gguf\""), ("\"schemaVersion\": 1", "\"schemaVersion\": 2")] {
            XCTAssertTrue(text.contains(from), from)
            let file = folder.appending(path: "models.json")
            try text.replacingOccurrences(of: from, with: to).write(to: file, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try ModelCatalog(contentsOf: file), to)
        }
    }
}
