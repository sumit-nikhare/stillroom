import SwiftUI

/// A preview of the next part of the app. Nothing here works yet, and it says so.
struct AudioView: View {
    @Environment(StudioModel.self) private var studio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 30) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { time in
                Waveform(phase: reduceMotion ? 0 : time.date.timeIntervalSinceReferenceDate)
            }
            .frame(maxWidth: 620).frame(height: 190)
            VStack(spacing: 12) {
                Text("Coming soon").font(Theme.label).foregroundStyle(Tincture.lime.onFill).padding(.horizontal, 12).padding(.vertical, 6).background(Tincture.lime.fill, in: .capsule)
                Text("Next in the stillroom: audio").font(Theme.display(32)).multilineTextAlignment(.center)
                Text("Sound, made the way your images are: on this Mac, with nothing sent anywhere.").font(.title3).foregroundStyle(Theme.onRoom).multilineTextAlignment(.center)
            }
            Button("Make an Image") { studio.section = .image }.buttonStyle(QuietButton())
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct Waveform: View {
    let phase: Double

    var body: some View {
        Canvas { context, size in
            let count = Int(size.width / 11), width = 6.0
            for index in 0..<count {
                let x = Double(index) / Double(max(1, count - 1))
                // Three slow waves under an arch: lively in the middle, quiet at the ends.
                let wave = 0.5 + 0.28 * sin(x * 17 + phase * 1.6) + 0.16 * sin(x * 41 - phase * 2.1) + 0.06 * sin(x * 83 + phase * 3)
                let height = max(width, size.height * abs(wave) * pow(sin(x * .pi), 0.8))
                let bar = CGRect(x: x * (size.width - width), y: (size.height - height) / 2, width: width, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: width / 2), with: .linearGradient(Gradient(colors: [Tincture.lime.top, Tincture.lime.bottom]), startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
            }
        }
        .accessibilityHidden(true)
    }
}
