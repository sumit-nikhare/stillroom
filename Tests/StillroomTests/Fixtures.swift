import AppKit
import StillroomCore
import XCTest
@testable import Stillroom

let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// A studio in its own folder, with stand-in model files and a fake engine that returns a picture.
@MainActor
class StudioTestCase: XCTestCase {
    nonisolated(unsafe) private var cleanUp: [() -> Void] = []

    override func tearDown() async throws {
        cleanUp.reversed().forEach { $0() }
        cleanUp = []
    }

    func makeStudio(installed: Bool = true, engineArguments: [String] = [], result: CGImage? = nil) throws -> StudioModel {
        let folder = FileManager.default.temporaryDirectory.appending(path: "stillroom-app-tests-\(UUID().uuidString)")
        let resources = folder.appending(path: "resources"), suite = folder.lastPathComponent
        try FileManager.default.createDirectory(at: resources.appending(path: "bin"), withIntermediateDirectories: true)
        for item in ["models.json", "sandbox"] {
            try FileManager.default.copyItem(at: repository.appending(path: "App/Resources/\(item)"), to: resources.appending(path: item))
        }
        let compiler = try Process.run(URL(filePath: "/usr/bin/clang"), arguments: [
            repository.appending(path: "Tests/StillroomCoreTests/FakeEngine.c").path, "-o", resources.appending(path: "bin/sd-server").path])
        compiler.waitUntilExit()
        XCTAssertEqual(compiler.terminationStatus, 0)
        if let result { try Data(ImageTools.png(result).base64EncodedData()).write(to: resources.appending(path: "bin/result.b64")) }

        let vault = try StorageVault(root: folder.appending(path: "Stillroom.noindex"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let catalog = try ModelCatalog(contentsOf: resources.appending(path: "models.json"))
        if installed {
            for component in catalog.defaultModel.components { try Data("GGUF stand-in".utf8).write(to: vault.url(for: component)) }
            LicenseStore(defaults: defaults).accept(catalog.defaultModel.license)
        }
        let studio = try StudioModel(resources: resources, vault: vault, defaults: defaults, enginePort: UInt16.random(in: 20_000...40_000))
        studio.engine.arguments += engineArguments
        cleanUp.append { MainActor.assumeIsolated {
            studio.shutDown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        } }
        return studio
    }

    func eventually(_ what: String, within seconds: Double = 10, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out: \(what)", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Drawn figures, so that no real photo of anyone is needed.
enum Drawing {
    struct Look { var coat: NSColor; var skin = NSColor(srgbRed: 0.80, green: 0.60, blue: 0.48, alpha: 1); var hair = NSColor(srgbRed: 0.17, green: 0.12, blue: 0.11, alpha: 1); var top: NSColor; var bottom: NSColor; var lean = 0.0 }

    static let casual = Look(coat: NSColor(srgbRed: 0.72, green: 0.75, blue: 0.70, alpha: 1), top: NSColor(srgbRed: 0.93, green: 0.88, blue: 0.80, alpha: 1), bottom: NSColor(srgbRed: 0.80, green: 0.70, blue: 0.60, alpha: 1))
    static let suit = Look(coat: NSColor(srgbRed: 0.13, green: 0.19, blue: 0.36, alpha: 1), top: casual.top, bottom: casual.bottom)
    static let outfit = Look(coat: NSColor(srgbRed: 0.13, green: 0.19, blue: 0.36, alpha: 1), hair: NSColor(srgbRed: 0.62, green: 0.40, blue: 0.22, alpha: 1), top: NSColor(srgbRed: 0.88, green: 0.90, blue: 0.93, alpha: 1), bottom: NSColor(srgbRed: 0.70, green: 0.74, blue: 0.80, alpha: 1))
    static let walk = Look(coat: NSColor(srgbRed: 0.70, green: 0.28, blue: 0.20, alpha: 1), top: NSColor(srgbRed: 0.78, green: 0.86, blue: 0.84, alpha: 1), bottom: NSColor(srgbRed: 0.42, green: 0.56, blue: 0.55, alpha: 1), lean: 0.12)
    static let green = Look(coat: NSColor(srgbRed: 0.20, green: 0.38, blue: 0.29, alpha: 1), top: NSColor(srgbRed: 0.96, green: 0.80, blue: 0.62, alpha: 1), bottom: NSColor(srgbRed: 0.86, green: 0.52, blue: 0.38, alpha: 1), lean: -0.08)

    static func portrait(_ look: Look, width: Int = 768, height: Int = 1024, transparent: Bool = false) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let w = Double(width), h = Double(height), unit = min(w, h)
        if !transparent { NSGradient(starting: look.bottom, ending: look.top)!.draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: 80) }
        let tilt = NSAffineTransform()
        tilt.translateX(by: w / 2, yBy: 0); tilt.rotate(byRadians: look.lean); tilt.translateX(by: -w / 2, yBy: 0); tilt.concat()
        let x = w / 2, shoulders = h * 0.42
        look.hair.setFill()
        NSBezierPath(ovalIn: NSRect(x: x - unit * 0.17, y: shoulders + unit * 0.10, width: unit * 0.34, height: unit * 0.42)).fill()
        look.skin.blended(withFraction: 0.18, of: .black)!.setFill()
        NSBezierPath(rect: NSRect(x: x - unit * 0.06, y: shoulders - unit * 0.04, width: unit * 0.12, height: unit * 0.2)).fill()
        let body = NSBezierPath()
        body.move(to: NSPoint(x: x - unit * 0.40, y: -h * 0.1))
        body.curve(to: NSPoint(x: x - unit * 0.07, y: shoulders + unit * 0.02), controlPoint1: NSPoint(x: x - unit * 0.38, y: shoulders - unit * 0.02), controlPoint2: NSPoint(x: x - unit * 0.22, y: shoulders - unit * 0.01))
        body.line(to: NSPoint(x: x, y: shoulders - unit * 0.14)); body.line(to: NSPoint(x: x + unit * 0.07, y: shoulders + unit * 0.02))
        body.curve(to: NSPoint(x: x + unit * 0.40, y: -h * 0.1), controlPoint1: NSPoint(x: x + unit * 0.22, y: shoulders - unit * 0.01), controlPoint2: NSPoint(x: x + unit * 0.38, y: shoulders - unit * 0.02))
        body.close()
        NSGradient(starting: look.coat.blended(withFraction: 0.25, of: .black)!, ending: look.coat.blended(withFraction: 0.12, of: .white)!)!.draw(in: body, angle: 60)
        look.skin.setFill()
        NSBezierPath(ovalIn: NSRect(x: x - unit * 0.125, y: shoulders + unit * 0.09, width: unit * 0.25, height: unit * 0.32)).fill()
        look.hair.setFill()
        let fringe = NSBezierPath()
        fringe.move(to: NSPoint(x: x - unit * 0.14, y: shoulders + unit * 0.29))
        fringe.curve(to: NSPoint(x: x + unit * 0.14, y: shoulders + unit * 0.31), controlPoint1: NSPoint(x: x - unit * 0.10, y: shoulders + unit * 0.52), controlPoint2: NSPoint(x: x + unit * 0.13, y: shoulders + unit * 0.52))
        fringe.curve(to: NSPoint(x: x - unit * 0.14, y: shoulders + unit * 0.29), controlPoint1: NSPoint(x: x + unit * 0.05, y: shoulders + unit * 0.39), controlPoint2: NSPoint(x: x - unit * 0.05, y: shoulders + unit * 0.39))
        fringe.fill()
        return context.makeImage()!
    }

    static func imported(_ look: Look) throws -> ImportedImage { try ImportedImage(data: ImageTools.png(portrait(look))) }
}
