import SwiftUI

/// The bottle from the app icon. It shows progress by filling up: while an image is made,
/// while a model downloads, and in the rail while a model is in memory.
struct BottleView: View {
    /// From 0 (empty) to 1 (full).
    let level: Double
    var isMoving = false
    @Environment(\.tincture) private var tincture
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { area in
            let width = area.size.width, height = area.size.height, line = max(1.2, width * 0.022)
            ZStack(alignment: .bottom) {
                BottleShape().fill(LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.16 : 0.75), .white.opacity(scheme == .dark ? 0.05 : 0.35)], startPoint: .top, endPoint: .bottom))
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !isMoving || reduceMotion)) { time in
                    let phase = isMoving && !reduceMotion ? time.date.timeIntervalSinceReferenceDate : 0
                    liquid(phase, width)
                }
                .clipShape(BottleShape())
                // Light along the glass.
                Capsule().fill(.white.opacity(0.5)).frame(width: width * 0.055, height: height * 0.34).offset(x: -width * 0.34, y: -height * 0.09)
                BottleShape().stroke(outline, lineWidth: line)
                Capsule().fill(outline).frame(width: width * 0.44, height: height * 0.055).offset(y: -height * 0.835)
                RoundedRectangle(cornerRadius: width * 0.04, style: .continuous).fill(LinearGradient(colors: [Color(hex: 0xD9A871), Color(hex: 0x9A6A3F)], startPoint: .top, endPoint: .bottom))
                    .frame(width: width * 0.28, height: height * 0.10).offset(y: -height * 0.89)
            }
        }
        .aspectRatio(0.62, contentMode: .fit)
        .animation(reduceMotion ? nil : .smooth(duration: 0.8), value: level)
        .accessibilityHidden(true)
    }

    private var outline: Color { scheme == .dark ? .white.opacity(0.82) : Color(hex: 0x1C4A3B).opacity(0.75) }

    private func liquid(_ phase: Double, _ width: Double) -> some View {
        ZStack {
            Liquid(level: level, phase: phase * 1.7 + 1.2, swell: isMoving ? 0.020 : 0.006).fill(tincture.glow.opacity(0.55))
            Liquid(level: level, phase: phase * 2.3, swell: isMoving ? 0.016 : 0.004).fill(LinearGradient(colors: [tincture.top, tincture.bottom], startPoint: .top, endPoint: .bottom))
            if isMoving, level > 0.12 {
                Canvas { context, size in
                    for index in 0..<7 {
                        let seed = Double(index) * 0.618, life = (phase * (0.16 + 0.05 * seed.truncatingRemainder(dividingBy: 1)) + seed).truncatingRemainder(dividingBy: 1)
                        let radius = width * (0.012 + 0.010 * (seed * 7).truncatingRemainder(dividingBy: 1))
                        let x = size.width * (0.2 + 0.6 * (seed * 3).truncatingRemainder(dividingBy: 1)) + sin(phase * 2 + seed * 9) * width * 0.02
                        let y = size.height * (1 - life * Liquid.height(level))
                        context.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)), with: .color(.white.opacity(0.55 * (1 - life))))
                    }
                }
            }
        }
    }
}

private struct BottleShape: Shape {
    func path(in rect: CGRect) -> Path {
        // Drawn on the grid of scripts/make-icon.swift: 360 wide, 474 tall without the cork.
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.minX + rect.width * (0.03 + 0.94 * x / 360), y: rect.maxY - rect.height * (0.012 + 0.84 * y / 474)) }
        var path = Path()
        path.move(to: at(40, 0))
        path.addCurve(to: at(0, 40), control1: at(18, 0), control2: at(0, 18))
        path.addLine(to: at(0, 278))
        path.addCurve(to: at(120, 422), control1: at(0, 364), control2: at(120, 354))
        path.addLine(to: at(120, 474)); path.addLine(to: at(240, 474)); path.addLine(to: at(240, 422))
        path.addCurve(to: at(360, 278), control1: at(240, 354), control2: at(360, 364))
        path.addLine(to: at(360, 40))
        path.addCurve(to: at(320, 0), control1: at(360, 18), control2: at(342, 0))
        path.closeSubpath()
        return path
    }
}

private struct Liquid: Shape {
    var level: Double
    var phase: Double
    let swell: Double
    var animatableData: Double { get { level } set { level = newValue } }

    /// Full means up to the shoulder, not into the neck.
    static func height(_ level: Double) -> Double { level <= 0 ? 0 : 0.03 + 0.60 * min(level, 1) }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard level > 0 else { return path }
        let surface = rect.maxY - rect.height * Self.height(level)
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        for step in 0...32 {
            let x = Double(step) / 32
            path.addLine(to: CGPoint(x: rect.minX + rect.width * x, y: surface + sin(x * .pi * 2.2 + phase) * rect.height * swell))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
