import AppKit
import StillroomCore
import SwiftUI
import XCTest
@testable import Stillroom

/// Renders every screen to a PNG for design review. Off by default:
///   STILLROOM_SNAPSHOTS=/some/folder swift test --filter SnapshotTests
@MainActor
final class SnapshotTests: StudioTestCase {
    /// May sit outside every display, so nothing appears in front of the user.
    private final class OffscreenWindow: NSWindow {
        override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
        // Draws controls as in the front window, which is what people see.
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }

    private var windows: [NSWindow] = []

    private func snap(_ name: String, dark: Bool = false, size: NSSize = NSSize(width: 1280, height: 820), _ view: some View) async throws {
        let folder = try XCTUnwrap(ProcessInfo.processInfo.environment["STILLROOM_SNAPSHOTS"].map { URL(filePath: $0) })
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -9000, y: -9000), size: size),
                                     styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // As with .windowStyle(.hiddenTitleBar) in the app.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentViewController = NSHostingController(rootView: view.environment(\.controlActiveState, .key))
        window.setFrame(NSRect(origin: NSPoint(x: -9000, y: -9000), size: size), display: true)
        window.orderFrontRegardless()
        // Kept until the process ends: closing a split view window during a test makes AppKit throw.
        windows.append(window)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(1300))
        // Reading a window of our own process needs no screen recording permission.
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let symbol = try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"))
        let captured = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue()
        if size.width > 600 {
            XCTAssertEqual(window.frame.size, size, "\(name): the content stretched the window")
        }
        let image: CGImage
        if let captured, captured.width > 100 { image = captured } else {
            let frame = try XCTUnwrap(window.contentView?.superview)
            let bitmap = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            image = try XCTUnwrap(bitmap.cgImage)
            print("snapshot \(name): fallback renderer")
        }
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: folder.appending(path: "\(name).png"))
    }

    private func root(_ studio: StudioModel) -> some View { RootView().environment(studio) }

    private func fill(_ studio: StudioModel) throws {
        let looks: [(Drawing.Look, Workflow, String)] = [
            (Drawing.suit, .clothes, "Dress the person in Image 1 in the outfit shown in Image 2. Keep the face, hair, skin tone, body shape and pose of the person in Image 1 exactly the same."),
            (Drawing.walk, .pose, "Change the pose of the person in Image 1. The person is walking naturally mid-stride, arms swinging slightly."),
            (Drawing.green, .generate, "Portrait of a woman in a dark green wool coat, warm evening light"),
            (Drawing.outfit, .studio, "Replace the background with a pale studio wall"),
            (Drawing.casual, .generate, "Portrait in soft window light, linen shirt, muted colours")]
        for (index, (look, workflow, prompt)) in looks.enumerated() {
            let inputs = workflow.needsSubject ? [try ImageTools.png(Drawing.portrait(Drawing.casual))] : []
            let record = OutputRecord(created: .now.addingTimeInterval(Double(-index) * 5000), workflow: workflow, modelID: studio.model.id, prompt: prompt,
                                      seed: 1_482_093_117 &+ UInt32(index) * 77_123, width: 768, height: 1024, steps: 8, cfgScale: 1, sampler: "euler", inputCount: inputs.count)
            try studio.vault.save(ImageTools.png(Drawing.portrait(look)), record: record, inputs: inputs)
        }
        studio.reloadHistory()
    }

    func testRenderEveryScreen() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["STILLROOM_SNAPSHOTS"] == nil, "set STILLROOM_SNAPSHOTS to a folder to render")
        NSApplication.shared.setActivationPolicy(.accessory)

        let fresh = try makeStudio(installed: false)
        try await snap("01-models-first-run", root(fresh))
        fresh.open(.generate)
        try await snap("02-generate-no-model", dark: true, root(fresh))

        let studio = try makeStudio()
        studio.open(.generate)
        try await snap("03-generate-empty", root(studio))
        try await snap("03b-generate-empty-dark", dark: true, root(studio))
        studio.section = .history
        try await snap("04-history-empty", dark: true, root(studio))
        try fill(studio)

        studio.open(.clothes)
        try await snap("04b-clothes-start", root(studio))
        studio.open(.pose)
        try await snap("04c-pose-start-dark", dark: true, root(studio))
        studio.open(.clothes)
        studio.set(try Drawing.imported(Drawing.casual), .subject, .clothes)
        studio.set(try Drawing.imported(Drawing.outfit), .reference(0), .clothes)
        studio.drafts[.clothes]?.instruction = "Navy wool suit, open collar"
        studio.open(.clothes)
        try await snap("05-clothes-ready", root(studio))
        studio.show(result: try XCTUnwrap(studio.history.first { $0.workflow == .clothes }))
        try await snap("06-clothes-result", root(studio))
        try await snap("07-clothes-result-dark", dark: true, root(studio))

        studio.set(try Drawing.imported(Drawing.casual), .subject, .pose)
        studio.drafts[.pose]?.pose = .walking
        studio.open(.pose)
        try await snap("08-pose", dark: true, root(studio))

        studio.set(try Drawing.imported(Drawing.casual), .subject, .studio)
        studio.drafts[.studio]?.instruction = "Replace the shirt with a knitted sweater"
        studio.drafts[.studio]?.strokes = [MaskStroke(points: [CGPoint(x: 0.3, y: 0.75), CGPoint(x: 0.5, y: 0.85), CGPoint(x: 0.7, y: 0.75)], width: 0.25, erases: false)]
        studio.open(.studio)
        try await snap("09-studio", root(studio))
        try await snap("10-mask", dark: true, MaskEditor(image: Drawing.portrait(Drawing.casual), size: ImageSize(width: 768, height: 1024), brush: .constant(Brush()),
                                              strokes: .constant(studio.drafts[.studio]!.strokes)) {})
        studio.section = .history
        studio.selectedRecordID = studio.history[1].id
        try await snap("11-history", root(studio))
        studio.section = .audio
        try await snap("16-audio", dark: true, root(studio))
        try await snap("17-audio-light", root(studio))
        studio.section = .models
        studio.showsLogs = true
        try await snap("12-models-logs", dark: true, root(studio))
        studio.showsLogs = false
        studio.open(.generate)
        try await snap("13-small-window", size: NSSize(width: 980, height: 640), root(studio))
        let cramped = try makeStudio()
        cramped.open(.studio)
        cramped.showsLogs = true
        cramped.lockOffline()
        try await snap("13b-small-window-logs", dark: true, size: NSSize(width: 980, height: 640), root(cramped))
        try await snap("14-settings", size: NSSize(width: 520, height: 560), SettingsView(launcher: Launcher(studio: studio)))

        studio.open(.clothes)
        studio.generate(.clothes)
        try await eventually("engine working") { if case .running(_, .some, _, _) = studio.run { true } else { false } }
        try await snap("15-running", dark: true, root(studio))
        studio.cancel()
        try await eventually("cancelled") { !studio.isRunning }
    }
}
