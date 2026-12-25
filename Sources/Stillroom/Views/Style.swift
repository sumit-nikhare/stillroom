import StillroomCore
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { NSColor(Color(hex: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)) })
    }
}

/// The room: bottle-green glass, pale by day and nearly black by night.
enum Theme {
    static let canvas = Color.adaptive(light: 0xF2F7F4, dark: 0x08110E)
    static let panel = Color.adaptive(light: 0xF4F9F6, dark: 0x101C18)
    static let card = Color.adaptive(light: 0xFFFFFF, dark: 0x182822)
    static let well = Color.adaptive(light: 0xE9F1ED, dark: 0x22352E)
    static let ink = Color.adaptive(light: 0x0D211A, dark: 0xF0F6F2)
    static let muted = Color.adaptive(light: 0x496158, dark: 0x9FB6AC)
    /// Small text straight on the coloured background. `muted` is only readable on cards.
    static let onRoom = Color.adaptive(light: 0x1E342B, dark: 0xE9F3EE)
    static let line = Color.adaptive(light: 0xC9D8D1, dark: 0x2A3F37)
    static let safe = Color.adaptive(light: 0x0A7A45, dark: 0x5BE59A)
    static let caution = Color.adaptive(light: 0xA64B00, dark: 0xFFB45C)
    static let danger = Color.adaptive(light: 0xB3202C, dark: 0xFF8A8F)

    /// Headlines: wide and heavy, so the app has a voice of its own without a custom font.
    static func display(_ size: Double) -> Font { .system(size: size, weight: .bold).width(.expanded) }
    static let label = Font.system(size: 11, weight: .semibold).width(.expanded)
}

/// What is in the bottle. Every mode has its own colour, and it lights the whole room.
struct Tincture: Equatable {
    /// Light thrown into the room.
    let glow: Color
    /// A second light from the other side, in a neighbouring colour, so the room never looks flat.
    let ember: Color
    let top: Color
    let bottom: Color
    /// Text and symbols on `fill`.
    let onFill: Color
    /// Text and symbols on panels.
    let accent: Color

    var fill: LinearGradient { LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing) }

    static let amber = Tincture(glow: Color(hex: 0xFFB02E), ember: Color(hex: 0xFF6A4D), top: Color(hex: 0xFFC24A), bottom: Color(hex: 0xF5822A), onFill: Color(hex: 0x2B1203), accent: .adaptive(light: 0x9A4300, dark: 0xFFC05C))
    static let rose = Tincture(glow: Color(hex: 0xFF5C86), ember: Color(hex: 0xFFA45C), top: Color(hex: 0xE43C72), bottom: Color(hex: 0xA9134F), onFill: .white, accent: .adaptive(light: 0xAE1650, dark: 0xFF8DAA))
    static let teal = Tincture(glow: Color(hex: 0x24D3C2), ember: Color(hex: 0x4C9DFF), top: Color(hex: 0x0B8A84), bottom: Color(hex: 0x075A70), onFill: .white, accent: .adaptive(light: 0x066A6B, dark: 0x5DE3D4))
    static let iris = Tincture(glow: Color(hex: 0x7C86FF), ember: Color(hex: 0xE57BFF), top: Color(hex: 0x5F63F2), bottom: Color(hex: 0x3A2BB0), onFill: .white, accent: .adaptive(light: 0x4138C2, dark: 0xA9B1FF))
    static let lime = Tincture(glow: Color(hex: 0xB9E63C), ember: Color(hex: 0x2FD39A), top: Color(hex: 0xD3EC5A), bottom: Color(hex: 0x7DBB33), onFill: Color(hex: 0x16240A), accent: .adaptive(light: 0x436B0B, dark: 0xC8E95A))
    static let bottle = Tincture(glow: Color(hex: 0x4CC79A), ember: Color(hex: 0xFFC25E), top: Color(hex: 0x23705A), bottom: Color(hex: 0x0F3B2F), onFill: .white, accent: .adaptive(light: 0x176048, dark: 0x86DDBB))
}

extension Workflow {
    var tincture: Tincture {
        switch self {
        case .generate: .amber
        case .clothes: .rose
        case .pose: .teal
        case .studio: .iris
        }
    }
}

extension AppSection {
    func tincture(_ workflow: Workflow) -> Tincture {
        switch self {
        case .image: workflow.tincture
        case .audio: .lime
        case .history, .models: .bottle
        }
    }
}

private struct TinctureKey: EnvironmentKey { static let defaultValue = Tincture.bottle }
extension EnvironmentValues {
    var tincture: Tincture {
        get { self[TinctureKey.self] }
        set { self[TinctureKey.self] = newValue }
    }
}

/// Light falling through a coloured bottle onto the wall.
struct RoomLight: View {
    let tincture: Tincture
    /// How strong the light is where it is brightest. The contrast test uses the same values.
    static func strength(dark: Bool) -> (glow: Double, ember: Double) { dark ? (0.42, 0.34) : (0.72, 0.62) }
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let isDark = scheme == .dark, strength = Self.strength(dark: scheme == .dark)
        GeometryReader { area in
            let reach = max(area.size.width, area.size.height)
            ZStack {
                Theme.canvas
                // Ends in the same colour at zero opacity. Fading to `.clear` would pass through grey.
                RadialGradient(colors: [tincture.glow.opacity(strength.glow), tincture.glow.opacity(isDark ? 0.15 : 0.34), tincture.glow.opacity(0)], center: UnitPoint(x: 0.12, y: -0.05), startRadius: 0, endRadius: reach * 0.85)
                RadialGradient(colors: [tincture.ember.opacity(strength.ember), tincture.ember.opacity(isDark ? 0.10 : 0.22), tincture.ember.opacity(0)], center: UnitPoint(x: 1.02, y: 1.0), startRadius: 0, endRadius: reach * 0.72)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

// MARK: Surfaces and controls

extension View {
    func cardSurface(radius: Double = 20, color: Color = Theme.card) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // The shadow belongs to the card. On the whole view it would also fall from the text on it.
        return background { shape.fill(color).shadow(color: .black.opacity(0.14), radius: 22, y: 10) }
            .overlay { shape.strokeBorder(Theme.line.opacity(0.7)).allowsHitTesting(false) }
    }

    /// Writing Tools can send text to Apple's servers or to ChatGPT, so prompts opt out.
    @ViewBuilder func withoutWritingTools() -> some View {
        if #available(macOS 15, *) { writingToolsBehavior(.disabled) } else { self }
    }
}

/// The one main action on a screen, filled with the colour of the mode.
struct FilledButton: ButtonStyle {
    var large = false
    @Environment(\.tincture) private var tincture
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 15 : 13, weight: .bold))
            .foregroundStyle(isEnabled ? tincture.onFill : Theme.muted)
            .padding(.horizontal, large ? 22 : 15).frame(height: large ? 42 : 32)
            .background {
                if isEnabled { Capsule().fill(tincture.fill).shadow(color: tincture.bottom.opacity(0.45), radius: configuration.isPressed ? 3 : 10, y: configuration.isPressed ? 1 : 5) } else { Capsule().fill(Theme.well) }
            }
            .overlay { if isEnabled { Capsule().strokeBorder(.white.opacity(0.28)) } }
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
            .contentShape(.capsule)
    }
}

struct QuietButton: ButtonStyle {
    var round = false
    var isOn = false
    @Environment(\.tincture) private var tincture
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isOn ? tincture.accent : Theme.ink)
            .padding(.horizontal, round ? 0 : 13).frame(width: round ? 32 : nil, height: 32)
            .background(isHovered && isEnabled || configuration.isPressed ? Theme.well : Theme.card, in: .capsule)
            .overlay { Capsule().strokeBorder(isOn ? tincture.accent.opacity(0.7) : Theme.line) }
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .onHover { isHovered = $0 }
            .contentShape(.capsule)
    }
}

/// Opens a web page in the browser, so it looks like a link and says so.
struct WebLink: View {
    let title: String
    let action: () -> Void
    @Environment(\.tincture) private var tincture

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).underline()
                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(tincture.accent).contentShape(.rect)
        }
        .buttonStyle(.plain).help("Opens in your browser")
    }
}

/// A small coloured fact, such as "Recommended".
struct Tag: View {
    let text: String
    var symbol: String?
    var color = Theme.muted

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .bold)) }
            Text(text).font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(color).padding(.horizontal, 9).padding(.vertical, 4)
        .background(color.opacity(0.13), in: .capsule)
    }
}

extension OutputRecord {
    /// `String` keeps digits together: a pixel size is not "1,024".
    var sizeText: String { "\(String(width)) × \(String(height))" }
}

/// Lets the user move the window by an empty part of the header, and zoom it with a double click.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseUp(with event: NSEvent) { if event.clickCount == 2 { window?.performZoom(nil) } }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}

/// Shows transparency as a checkerboard.
struct PhotoView: View {
    let image: CGImage
    var radius = 14.0

    var body: some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .background { if ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) { Checkerboard() } }
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
    }
}

private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            let side = 10.0
            for row in 0...Int(size.height / side) {
                for column in 0...Int(size.width / side) where (row + column).isMultiple(of: 2) {
                    context.fill(Path(CGRect(x: Double(column) * side, y: Double(row) * side, width: side, height: side)), with: .color(Color(white: 0.88)))
                }
            }
        }
    }
}
