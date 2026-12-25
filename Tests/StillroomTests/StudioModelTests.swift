import StillroomCore
import XCTest
@testable import Stillroom

/// Whole flows through the app, with a stand-in engine that runs in the real sandbox.
final class StudioModelTests: StudioTestCase {
    private func pixels(_ image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return data
    }

    private func finish(_ studio: StudioModel, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await eventually("generation finished", file: file, line: line) { !studio.isRunning }
        XCTAssertEqual(studio.run, .idle, file: file, line: line)
    }

    func testGenerateSavesAnImageThatCanBeRunAgain() async throws {
        let studio = try makeStudio(result: Drawing.portrait(Drawing.green))
        XCTAssertEqual(studio.section, .image, "with a model installed the app opens ready to work")
        XCTAssertEqual(studio.missingInput(.generate), "Describe the image")
        studio.drafts[.generate]?.instruction = "a green coat"
        XCTAssertNil(studio.missingInput(.generate))
        studio.generate(.generate)
        XCTAssertTrue(studio.isRunning)
        try await finish(studio)

        let record = try XCTUnwrap(studio.results[.generate])
        XCTAssertEqual(record.prompt, "a green coat")
        XCTAssertEqual([record.width, record.height, record.steps], [768, 1024, 8])
        XCTAssertEqual(studio.history, [record])
        XCTAssertEqual(pixels(try XCTUnwrap(studio.image(for: record))), pixels(Drawing.portrait(Drawing.green)))
        XCTAssertNil(studio.before(record), "nothing to compare with")

        studio.rerun(record, newSeed: false)
        try await finish(studio)
        XCTAssertEqual(studio.history.count, 2)
        XCTAssertEqual(studio.results[.generate]?.seed, record.seed)
        XCTAssertNotEqual(studio.results[.generate]?.id, record.id)
        studio.rerun(record, newSeed: true)
        try await finish(studio)
        XCTAssertNotEqual(studio.results[.generate]?.seed, record.seed)
    }

    func testClothesKeepsPhotosForRerunsAndChainsIntoPose() async throws {
        let studio = try makeStudio(result: Drawing.portrait(Drawing.suit))
        XCTAssertEqual(studio.missingInput(.clothes), "Add a subject photo")
        studio.set(try Drawing.imported(Drawing.casual), .subject, .clothes)
        XCTAssertEqual(studio.missingInput(.clothes), "Add an outfit photo or describe the clothes")
        studio.set(try Drawing.imported(Drawing.outfit), .reference(0), .clothes)
        studio.generate(.clothes)
        try await finish(studio)
        let record = try XCTUnwrap(studio.results[.clothes])
        XCTAssertEqual(record.inputCount, 2)
        XCTAssertTrue(record.prompt.contains("Image 2"))
        XCTAssertNotNil(studio.before(record))

        // The photos are gone from the form, but the saved ones are used.
        studio.set(nil, .subject, .clothes)
        studio.rerun(record, newSeed: false)
        try await finish(studio)
        XCTAssertEqual(studio.results[.clothes]?.inputCount, 2)

        await studio.useAsSubject(record, in: .pose)
        XCTAssertEqual(studio.section, .image)
        XCTAssertEqual(studio.workflow, .pose)
        XCTAssertEqual(studio.image(.subject, .pose)?.image.width, 768)
        studio.drafts[.pose]?.pose = .seated
        XCTAssertTrue(studio.finalPrompt(.pose).contains("seated"))
        XCTAssertNil(studio.missingInput(.pose))
    }

    func testMaskedEditChangesOnlyThePaintedArea() async throws {
        let studio = try makeStudio(result: Drawing.portrait(Drawing.walk))
        let subject = try Drawing.imported(Drawing.casual)
        studio.set(subject, .subject, .studio)
        studio.drafts[.studio]?.instruction = "a red coat"
        studio.drafts[.studio]?.strokes = [MaskStroke(points: [CGPoint(x: 0.5, y: 0.8)], width: 0.3, erases: false)]
        studio.generate(.studio)
        try await finish(studio)
        let record = try XCTUnwrap(studio.results[.studio])
        XCTAssertTrue(record.hasMask)
        let before = pixels(subject.image), after = pixels(try XCTUnwrap(studio.image(for: record)))
        let changed = (0..<768 * 1024).filter { before[$0 * 4..<$0 * 4 + 4] != after[$0 * 4..<$0 * 4 + 4] }
        XCTAssertGreaterThan(changed.count, 10_000)
        for pixel in changed {
            let distance = hypot(Double(pixel % 768) - 384, Double(pixel / 768) - 819)
            guard distance < 0.15 * 768 + 2 else { return XCTFail("a pixel \(Int(distance)) points from the brush changed") }
        }
    }

    func testCancelReturnsToIdleAndSavesNothing() async throws {
        let studio = try makeStudio() // no result, so the job never ends
        studio.drafts[.generate]?.instruction = "x"
        studio.generate(.generate)
        try await eventually("working") { if case .running(_, .some, _, _) = studio.run { true } else { false } }
        studio.cancel()
        try await eventually("cancelled", within: 15) { !studio.isRunning }
        XCTAssertEqual(studio.run, .idle)
        XCTAssertTrue(studio.history.isEmpty)
    }

    func testEngineFailureIsShown() async throws {
        let studio = try makeStudio(engineArguments: ["--fail"])
        studio.drafts[.generate]?.instruction = "x"
        studio.generate(.generate)
        try await eventually("failed") { if case .failed = studio.run { true } else { false } }
        studio.dismissError()
        XCTAssertEqual(studio.run, .idle)
    }

    func testFirstRunOpensModelsAndNeedsALicense() throws {
        let studio = try makeStudio(installed: false)
        XCTAssertEqual(studio.section, .models)
        XCTAssertTrue(studio.isOfflineLocked)
        XCTAssertFalse(studio.isModelReady)
        XCTAssertEqual(studio.missingInput(.generate), "Install a model first")
        studio.accept(studio.model.license)
        XCTAssertTrue(studio.acceptedLicenses.contains("qwen-research"))
    }

    func testLockStateReachesTheInterface() async throws {
        let studio = try makeStudio()
        studio.unlockDownloads()
        try await eventually("unlocked") { !studio.isOfflineLocked }
        studio.lockOffline()
        try await eventually("locked") { studio.isOfflineLocked }
    }

    func testPromptEditingTransparencyAndAdvancedReset() throws {
        let studio = try makeStudio()
        studio.drafts[.generate]?.instruction = "a sticker"
        studio.drafts[.generate]?.transparent = true
        XCTAssertTrue(studio.finalPrompt(.generate).hasPrefix("This is an RGBA image"))
        studio.set(try Drawing.imported(Drawing.casual), .subject, .clothes)
        studio.drafts[.clothes]?.customPrompt = "my words"
        XCTAssertEqual(studio.finalPrompt(.clothes), "my words")

        studio.settings.advanced = true
        studio.settings.steps = 20
        studio.settings.cfgScale = 3
        studio.settings.negativePrompt = "blurry"
        XCTAssertEqual(try studio.makeJob(.generate).record.negativePrompt, "blurry")
        studio.modelID = "flux2-klein-4b"
        XCTAssertEqual(studio.settings.steps, 4, "another model starts from its own values")
        XCTAssertFalse(studio.finalPrompt(.generate).contains("RGBA"), "FLUX has no transparency")
    }

    func testSizeAndMaskFollowTheSubject() throws {
        let studio = try makeStudio()
        let wide = try ImportedImage(data: ImageTools.png(Drawing.portrait(Drawing.casual, width: 1200, height: 800)))
        studio.set(wide, .subject, .studio)
        let size = studio.size(for: .studio)
        XCTAssertGreaterThan(size.width, size.height)
        XCTAssertEqual(studio.size(for: .generate), ImageSize(width: 768, height: 1024), "text to image has no subject to match")
        studio.drafts[.studio]?.strokes = [MaskStroke(points: [.zero], width: 0.1, erases: false)]
        studio.set(try Drawing.imported(Drawing.suit), .subject, .studio)
        XCTAssertEqual(studio.drafts[.studio]?.strokes, [], "a mask belongs to the photo it was painted on")
    }

    func testExportFollowsTheMetadataSetting() async throws {
        let studio = try makeStudio(result: Drawing.portrait(Drawing.green))
        studio.drafts[.generate]?.instruction = "secret words"
        studio.generate(.generate)
        try await finish(studio)
        let record = try XCTUnwrap(studio.results[.generate])
        XCTAssertNil(try studio.exportData(record).range(of: Data("secret words".utf8)))
        studio.stripsMetadata = false
        XCTAssertNotNil(try studio.exportData(record).range(of: Data("secret words".utf8)))
        studio.delete(record)
        XCTAssertTrue(studio.history.isEmpty)
        XCTAssertNil(studio.results[.generate])
    }

    func testShuttingDownStopsTheEngineAndEmptiesTheTemporaryFolder() async throws {
        let studio = try makeStudio(result: Drawing.portrait(Drawing.green))
        studio.drafts[.generate]?.instruction = "x"
        studio.generate(.generate)
        try await finish(studio)
        XCTAssertTrue(studio.engine.isRunning)
        studio.shutDown()
        XCTAssertEqual(studio.engine.state, .stopped)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: studio.vault.temporary.path), [])
    }

    // MARK: Paste and drop

    /// A private clipboard, so the tests never touch the user's own.
    private func clipboard(_ fill: (NSPasteboard) -> Void) -> NSPasteboard {
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        fill(pasteboard)
        addTeardownBlock { pasteboard.releaseGlobally() }
        return pasteboard
    }

    func testKeyboardPasteFillsTheSlotsInOrder() async throws {
        let studio = try makeStudio()
        let png = try ImageTools.png(Drawing.portrait(Drawing.casual))
        let photo = clipboard { $0.setData(png, forType: .png) }
        XCTAssertEqual(studio.pasteTarget(.studio), .subject)
        XCTAssertTrue(studio.paste(from: photo, into: .studio))
        try await eventually("subject") { studio.image(.subject, .studio) != nil }
        XCTAssertEqual(studio.pasteTarget(.studio), .reference(0))
        XCTAssertTrue(studio.paste(from: photo, into: .studio))
        try await eventually("reference 1") { studio.image(.reference(0), .studio) != nil }
        XCTAssertTrue(studio.paste(from: photo, into: .studio))
        try await eventually("reference 2") { studio.image(.reference(1), .studio) != nil }
        XCTAssertEqual(studio.pasteTarget(.studio), .subject, "with every slot full, a paste replaces the subject")
    }

    func testPasteTakesCopiedFilesButLeavesTextAndLinksAlone() async throws {
        let studio = try makeStudio()
        let file = FileManager.default.temporaryDirectory.appending(path: "stillroom-paste-\(UUID().uuidString).png")
        try ImageTools.png(Drawing.portrait(Drawing.suit)).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(studio.paste(from: clipboard { $0.writeObjects([file as NSURL]) }, into: .clothes))
        try await eventually("subject") { studio.image(.subject, .clothes) != nil }

        XCTAssertFalse(studio.paste(from: clipboard { $0.setString("a navy suit", forType: .string) }, into: .clothes), "text goes to the text field")
        XCTAssertFalse(studio.paste(from: clipboard { $0.writeObjects([URL(string: "https://example.com/a.png")! as NSURL]) }, into: .clothes), "a link must never be loaded")
        XCTAssertFalse(studio.paste(from: clipboard { _ in }, into: .clothes))
        XCTAssertFalse(studio.paste(from: clipboard { $0.writeObjects([file as NSURL]) }, into: .generate), "Create has no photo slots")
        XCTAssertNil(studio.image(.reference(0), .clothes))
    }

    /// The Paste buttons and drag and drop hand over the same kind of items.
    func testPasteButtonAndDropItems() async throws {
        let studio = try makeStudio()
        let png = try ImageTools.png(Drawing.portrait(Drawing.casual))
        let item = NSItemProvider(item: png as NSData, typeIdentifier: "public.png")
        XCTAssertTrue(studio.add([item], .reference(0), .pose))
        try await eventually("pose photo") { studio.image(.reference(0), .pose) != nil }
        XCTAssertNil(studio.image(.subject, .pose), "the photo goes to the slot whose button was used")
        XCTAssertFalse(studio.add([NSItemProvider(object: "text" as NSString)], .subject, .pose))
        XCTAssertFalse(studio.add([NSItemProvider(object: URL(string: "https://example.com/a.png")! as NSURL)], .subject, .pose), "a dragged link must never be loaded")
    }

    func testImageHoldsEveryModeAndAudioIsSeparate() throws {
        XCTAssertEqual(AppSection.allCases, [.image, .audio, .history, .models])
        let studio = try makeStudio()
        studio.section = .audio
        for workflow in Workflow.allCases {
            studio.open(workflow)
            XCTAssertEqual(studio.section, .image)
            XCTAssertEqual(studio.workflow, workflow)
        }
    }
}
