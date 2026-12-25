import AppKit
import SwiftUI
import XCTest
@testable import Stillroom

/// Colourful backgrounds are where text quietly becomes unreadable, so every pair is measured.
/// Limits from WCAG 2.2: 4.5 to 1 for text, 3 to 1 for large or bold text.
@MainActor
final class ContrastTests: XCTestCase {
    private typealias RGB = SIMD3<Double>
    private let tinctures: [(String, Tincture)] = [("amber", .amber), ("rose", .rose), ("teal", .teal), ("iris", .iris), ("lime", .lime), ("bottle", .bottle)]

    private func rgb(_ color: Color, dark: Bool) -> RGB {
        var result = RGB()
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            let value = NSColor(color).usingColorSpace(.sRGB)!
            result = RGB(value.redComponent, value.greenComponent, value.blueComponent)
        }
        return result
    }

    private func luminance(_ color: RGB) -> Double {
        let linear = { (x: Double) in x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(color.x) + 0.7152 * linear(color.y) + 0.0722 * linear(color.z)
    }

    private func check(_ what: String, _ text: RGB, on background: RGB, atLeast limit: Double) {
        let a = luminance(text), b = luminance(background), ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
        XCTAssertGreaterThanOrEqual(ratio, limit, "\(what): \(String(format: "%.2f", ratio))")
    }

    private func mix(_ a: RGB, _ b: RGB, _ amount: Double) -> RGB { a * (1 - amount) + b * amount }

    func testTextIsReadableEverywhere() {
        for dark in [false, true] {
            let mode = dark ? "dark" : "light", light = RoomLight.strength(dark: dark), canvas = rgb(Theme.canvas, dark: dark)
            let cards = [("card", Theme.card), ("well", Theme.well), ("panel", Theme.panel)].map { ($0.0, rgb($0.1, dark: dark)) }
            for (name, color) in [("ink", Theme.ink), ("muted", Theme.muted), ("safe", Theme.safe), ("caution", Theme.caution), ("danger", Theme.danger)] {
                let text = rgb(color, dark: dark)
                for (surface, background) in cards { check("\(mode) \(name) on \(surface)", text, on: background, atLeast: 4.5) }
                check("\(mode) \(name) tag", text, on: mix(cards[0].1, text, 0.13), atLeast: 4.5)
            }
            for (name, tincture) in tinctures {
                let top = rgb(tincture.top, dark: dark), bottom = rgb(tincture.bottom, dark: dark), onFill = rgb(tincture.onFill, dark: dark)
                check("\(name) button, lightest part", onFill, on: top, atLeast: 3)
                check("\(name) button, middle", onFill, on: mix(top, bottom, 0.5), atLeast: 4.5)
                for (surface, background) in cards { check("\(mode) \(name) accent on \(surface)", rgb(tincture.accent, dark: dark), on: background, atLeast: 4.5) }
                for (place, lit) in [("glow", mix(canvas, rgb(tincture.glow, dark: dark), light.glow)), ("ember", mix(canvas, rgb(tincture.ember, dark: dark), light.ember))] {
                    check("\(mode) \(name) headline on \(place)", rgb(Theme.ink, dark: dark), on: lit, atLeast: 4.5)
                    check("\(mode) \(name) small text on \(place)", rgb(Theme.onRoom, dark: dark), on: lit, atLeast: 4.5)
                }
            }
        }
    }
}
