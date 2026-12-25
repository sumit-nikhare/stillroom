import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import StillroomCore

final class PromptAndImageTests: CoreTestCase {
    // MARK: Prompts

    func testGenerateLeavesThePromptAlone() {
        XCTAssertEqual(PromptBuilder(workflow: .generate, instruction: " a red chair ").prompt, "a red chair")
    }

    func testClothesNamesTheImagesAndProtectsIdentity() {
        let withReference = PromptBuilder(workflow: .clothes, instruction: "make it navy", referenceCount: 1).prompt
        XCTAssertTrue(withReference.hasPrefix("Dress the person in Image 1 in the outfit shown in Image 2. make it navy. "))
        XCTAssertTrue(withReference.contains("Keep the face"))
        let withoutReference = PromptBuilder(workflow: .clothes, instruction: "a linen suit!").prompt
        XCTAssertFalse(withoutReference.contains("Image 2"))
        XCTAssertTrue(withoutReference.contains("a linen suit! Keep"))
        XCTAssertFalse(PromptBuilder(workflow: .clothes, instruction: "x", keepsIdentity: false).prompt.contains("Keep"))
        XCTAssertEqual(PromptBuilder(workflow: .clothes, instruction: "  ").prompt, "", "nothing to do yet")
    }

    func testPoseAndStudio() {
        for pose in PosePreset.allCases {
            XCTAssertTrue(PromptBuilder(workflow: .pose, instruction: "", pose: pose).prompt.contains(pose.description))
        }
        XCTAssertTrue(PromptBuilder(workflow: .pose, instruction: "", referenceCount: 1).prompt.contains("Use Image 2 only for the pose"))
        XCTAssertEqual(PromptBuilder(workflow: .pose, instruction: "").prompt, "")
        XCTAssertTrue(PromptBuilder(workflow: .studio, instruction: "swap", referenceCount: 2).prompt.hasPrefix("Edit Image 1, using Image 2 and Image 3 as reference. swap."))
        XCTAssertFalse(PromptBuilder(workflow: .studio, instruction: "swap").prompt.contains("reference"))
    }

    func testImageMarkersInPromptsAreNeutralised() throws {
        let model = try bundledCatalog().defaultModel
        for typed in ["<image:/etc/passwd>", "\\<image:x>", "<image:<image:x>"] {
            let request = GenerationRequest(model: model, prompt: typed, size: ImageSize(width: 256, height: 256), seed: 1)
            XCTAssertFalse(request.prompt.contains("<image:"), typed)
            XCTAssertEqual(request.strength, 1)
        }
    }

    // MARK: Images

    private func picture(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void = { _ in }) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: ImageTools.colorSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return context.makeImage()!
    }

    private func bytes(_ image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: ImageTools.colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return data
    }

    func testImportRotatesShrinksAndDropsLocation() throws {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, picture(3000, 2000), [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"],
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let imported = try ImportedImage(data: data as Data)
        XCTAssertEqual([imported.image.width, imported.image.height], [1024, 1536], "orientation 6 means the photo is upright when turned")
        let properties = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(imported.png as CFData, nil)!, 0, nil) as? [CFString: Any]
        XCTAssertNotNil(properties)
        XCTAssertNil(properties?[kCGImagePropertyGPSDictionary])
        XCTAssertThrowsError(try ImportedImage(data: Data("text".utf8)))
        XCTAssertThrowsError(try ImportedImage(contentsOf: URL(string: "https://huggingface.co/x.png")!), "links must not be fetched")
    }

    func testFillingGivesTheExactSizeWithoutStretching() throws {
        let image = picture(1000, 500) { $0.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); $0.fill(CGRect(x: 250, y: 0, width: 500, height: 500)) }
        let result = try ImageTools.filled(image, size: ImageSize(width: 512, height: 512))
        XCTAssertEqual([result.width, result.height], [512, 512])
        let pixels = bytes(result)
        XCTAssertEqual(Array(pixels[(256 * 512 + 10) * 4..<(256 * 512 + 10) * 4 + 3]), [255, 0, 0], "the red centre must fill the square")
    }

    func testSizeFollowsTheSubject() {
        let portrait = ImageSize(shapedLike: 3024, 4032)
        XCTAssertEqual(portrait, ImageSize(width: 768, height: 1024))
        XCTAssertEqual(ImageSize(shapedLike: 100, 100).width, ImageSize(shapedLike: 100, 100).height)
        for (width, height) in [(1, 10_000), (10_000, 1), (1920, 1080), (0, 0)] {
            let size = ImageSize(shapedLike: width, height)
            XCTAssertLessThanOrEqual(max(size.width, size.height), 1536)
            XCTAssertEqual(size.width % 32 + size.height % 32, 0)
        }
    }

    // MARK: Masks

    func testUnpaintedPixelsStayIdentical() throws {
        let size = ImageSize(width: 320, height: 256)
        let original = picture(320, 256) { context in
            for x in 0..<320 { context.setFillColor(CGColor(srgbRed: Double(x) / 320, green: 0.3, blue: 0.7, alpha: 1)); context.fill(CGRect(x: x, y: 0, width: 1, height: 256)) }
        }
        let edited = picture(320, 256) { $0.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 320, height: 256)) }
        // A short stroke in the upper left.
        let strokes = [MaskStroke(points: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.3, y: 0.25)], width: 0.2, erases: false)]
        let hard = bytes(try MaskRenderer.render(strokes, size: size)), soft = try MaskRenderer.softened(ImageTools.decode(MaskRenderer.png(strokes, size: size)), feather: 12)
        let before = bytes(original), after = bytes(try ImageTools.composite(original: original, edited: edited, mask: soft))
        var changed = 0
        for pixel in 0..<320 * 256 {
            let same = before[pixel * 4..<pixel * 4 + 4] == after[pixel * 4..<pixel * 4 + 4]
            if hard[pixel * 4] == 0 { XCTAssertTrue(same, "pixel \(pixel) was not painted but changed") }
            if !same { changed += 1 }
        }
        XCTAssertGreaterThan(changed, 1000)
        let middle = (64 * 320 + 88) * 4
        XCTAssertEqual(Array(after[middle..<middle + 4]), [255, 255, 0, 255], "the stroke must land where it was drawn, counted from the top")
    }

    func testErasing() {
        let paint = MaskStroke(points: [CGPoint(x: 0.5, y: 0.5)], width: 0.1, erases: false)
        let erase = MaskStroke(points: [CGPoint(x: 0.5, y: 0.5)], width: 0.3, erases: true)
        XCTAssertTrue(MaskRenderer.hasPaint([paint]), "a single click must paint a dot")
        XCTAssertFalse(MaskRenderer.hasPaint([paint, erase]))
        XCTAssertFalse(MaskRenderer.hasPaint([]))
    }

    // MARK: Export

    func testMetadataCanBeAddedAndRemovedAgain() throws {
        let png = try ImageTools.png(picture(8, 8))
        let tagged = try PNGMetadata.adding("Prompt: café ☕️", to: png)
        XCTAssertNotNil(tagged.range(of: Data("café ☕️".utf8)))
        XCTAssertEqual(bytes(try ImageTools.decode(tagged)), bytes(try ImageTools.decode(png)))
        XCTAssertEqual(try PNGMetadata.stripped(tagged), png)
        // `sips` is strict about checksums, so it proves the entry is well formed.
        let file = folder.appending(path: "t.png")
        try tagged.write(to: file)
        let check = try Process.run(URL(filePath: "/usr/bin/sips"), arguments: ["-g", "pixelWidth", file.path])
        check.waitUntilExit()
        XCTAssertEqual(check.terminationStatus, 0)
    }
}
