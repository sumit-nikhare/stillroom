import SwiftUI

/// Starting points for an empty prompt, as small drawn posters.
struct IdeaCards: View {
    @Environment(StudioModel.self) private var studio

    var body: some View {
        VStack(spacing: 30) {
            VStack(spacing: 8) {
                Text("What will you make?").font(Theme.display(38)).multilineTextAlignment(.center)
                Text("Describe it below, or start from one of these.").font(.title3).foregroundStyle(Theme.onRoom)
            }
            ViewThatFits {
                row(168); row(148); row(126); row(104)
            }
        }
        .padding(24)
    }

    private func row(_ width: Double) -> some View {
        HStack(spacing: 14) { ForEach(Idea.allCases, id: \.self) { IdeaCard(idea: $0, width: width) } }
    }
}

private enum Idea: CaseIterable {
    case vase, coat, bookshop, shirt

    var title: String {
        switch self {
        case .vase: "Flowers in window light"
        case .coat: "Portrait in a green coat"
        case .bookshop: "A bookshop at night"
        case .shirt: "A folded linen shirt"
        }
    }

    var prompt: String {
        switch self {
        case .vase: "A ceramic vase of dried flowers on a sunlit windowsill, long soft shadows"
        case .coat: "Portrait in a dark green wool coat, warm evening light, shallow depth of field"
        case .bookshop: "Isometric illustration of a small bookshop at night, warm light in the windows"
        case .shirt: "A folded linen shirt, product photo on pale grey, soft studio light"
        }
    }

    var colors: [Color] {
        switch self {
        case .vase: [Color(hex: 0xFFD36B), Color(hex: 0xF27D3B)]
        case .coat: [Color(hex: 0xF6A4A0), Color(hex: 0xC2385F)]
        case .bookshop: [Color(hex: 0x3E3CA8), Color(hex: 0x141238)]
        case .shirt: [Color(hex: 0x9FE3DA), Color(hex: 0x2C8F92)]
        }
    }

    func draw(_ context: GraphicsContext, _ size: CGSize) {
        // Every poster is drawn on a grid of 100 x 130.
        let k = size.width / 100
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * k, y: y * k) }
        func oval(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Path { Path(ellipseIn: CGRect(x: x * k, y: y * k, width: w * k, height: h * k)) }
        func shape(_ points: [(Double, Double)]) -> Path { Path { path in path.addLines(points.map { at($0.0, $0.1) }); path.closeSubpath() } }
        switch self {
        case .vase:
            for x in [8.0, 37, 66] { context.fill(shape([(x, 0), (x + 23, 0), (x + 5, 88), (x - 18, 88)]), with: .color(.white.opacity(0.24))) }
            context.fill(Path(CGRect(x: 0, y: 88 * k, width: size.width, height: size.height)), with: .color(Color(hex: 0x8C2F1B).opacity(0.55)))
            for (x, y, r) in [(30.0, 26.0, 7.0), (44, 14, 8.5), (58, 22, 7.5), (69, 35, 6), (38, 36, 5.5)] {
                context.stroke(Path { $0.move(to: at(50, 60)); $0.addQuadCurve(to: at(x, y), control: at((x + 50) / 2 + 4, 44)) }, with: .color(Color(hex: 0x5B2414)), lineWidth: 1.3 * k)
                context.fill(oval(x - r, y - r, r * 2, r * 2), with: .color(Color(hex: 0xFFF4D6))); context.fill(oval(x - r * 0.38, y - r * 0.38, r * 0.76, r * 0.76), with: .color(Color(hex: 0xC8452A)))
            }
            context.fill(Path { path in
                path.move(to: at(43, 56)); path.addLine(to: at(57, 56)); path.addCurve(to: at(66, 80), control1: at(57, 64), control2: at(66, 68))
                path.addCurve(to: at(56, 96), control1: at(66, 90), control2: at(62, 96)); path.addLine(to: at(44, 96))
                path.addCurve(to: at(34, 80), control1: at(38, 96), control2: at(34, 90)); path.addCurve(to: at(43, 56), control1: at(34, 68), control2: at(43, 64))
            }, with: .linearGradient(Gradient(colors: [Color(hex: 0xFFF9EA), Color(hex: 0xE2A777)]), startPoint: at(34, 60), endPoint: at(66, 90)))
        case .coat:
            context.fill(oval(24, 8, 70, 70), with: .color(Color(hex: 0xFFE0B0).opacity(0.75)))
            context.fill(oval(34, 20, 33, 42), with: .color(Color(hex: 0x3A1420)))
            context.fill(Path { path in
                path.move(to: at(6, 131)); path.addCurve(to: at(42, 68), control1: at(8, 86), control2: at(24, 72)); path.addLine(to: at(58, 68)); path.addCurve(to: at(94, 131), control1: at(76, 72), control2: at(92, 86))
            }, with: .linearGradient(Gradient(colors: [Color(hex: 0x1F6B4F), Color(hex: 0x0B3527)]), startPoint: at(20, 60), endPoint: at(80, 130)))
            context.fill(shape([(42, 54), (58, 54), (59, 72), (50, 84), (41, 72)]), with: .color(Color(hex: 0xC98768)))
            context.fill(oval(37.5, 27, 25, 34), with: .color(Color(hex: 0xE8AA88)))
            context.fill(Path { path in path.move(to: at(36, 44)); path.addCurve(to: at(64, 44), control1: at(36, 18), control2: at(64, 18)); path.addCurve(to: at(36, 44), control1: at(56, 32), control2: at(46, 32)) }, with: .color(Color(hex: 0x3A1420)))
            context.fill(shape([(42, 66), (50, 84), (40, 100), (29, 74)]), with: .color(Color(hex: 0x2C8763))); context.fill(shape([(58, 66), (50, 84), (60, 100), (71, 74)]), with: .color(Color(hex: 0x2C8763)))
        case .bookshop:
            for (x, y) in [(14.0, 16.0), (30, 30), (78, 14), (88, 34), (56, 10), (10, 44)] { context.fill(oval(x, y, 1.6, 1.6), with: .color(.white.opacity(0.9))) }
            context.fill(oval(66, 20, 15, 15), with: .color(Color(hex: 0xFFE7A8)))
            context.fill(shape([(50, 46), (88, 65), (50, 84), (12, 65)]), with: .color(Color(hex: 0xF2646E)))
            context.fill(shape([(12, 65), (50, 84), (50, 118), (12, 99)]), with: .color(Color(hex: 0x6C5CE0))); context.fill(shape([(50, 84), (88, 65), (88, 99), (50, 118)]), with: .color(Color(hex: 0x4A3DB4)))
            let light = GraphicsContext.Shading.color(Color(hex: 0xFFD15C))
            context.fill(shape([(17, 74), (31, 81), (31, 97), (17, 90)]), with: light); context.fill(shape([(35, 83), (46, 88.5), (46, 104.5), (35, 99)]), with: light)
            context.fill(shape([(55, 88), (65, 83), (65, 110), (55, 115)]), with: .color(Color(hex: 0xFFB347))); context.fill(shape([(70, 80.5), (83, 74), (83, 89), (70, 95.5)]), with: light)
            for x in [20.0, 23, 26] { context.fill(shape([(x, 84 + (x - 17) / 2), (x + 1.8, 85 + (x - 17) / 2), (x + 1.8, 91 + (x - 17) / 2), (x, 90 + (x - 17) / 2)]), with: .color(Color(hex: 0xC43D5B))) }
        case .shirt:
            context.fill(oval(14, 98, 72, 12), with: .color(.black.opacity(0.14)))
            context.fill(Path(roundedRect: CGRect(x: 20 * k, y: 38 * k, width: 60 * k, height: 66 * k), cornerRadius: 5 * k), with: .linearGradient(Gradient(colors: [.white, Color(hex: 0xD5ECE7)]), startPoint: at(20, 38), endPoint: at(80, 104)))
            context.fill(shape([(34, 32), (66, 32), (72, 42), (50, 54), (28, 42)]), with: .color(Color(hex: 0xEAF7F4)))
            context.fill(shape([(36, 32), (50, 50), (40, 60), (26, 40)]), with: .color(.white)); context.fill(shape([(64, 32), (50, 50), (60, 60), (74, 40)]), with: .color(.white))
            context.stroke(Path { $0.move(to: at(50, 52)); $0.addLine(to: at(50, 104)) }, with: .color(Color(hex: 0x9CC9C2)), lineWidth: 0.9 * k)
            for y in [64.0, 77, 90] { context.fill(oval(48.4, y, 3.2, 3.2), with: .color(Color(hex: 0x2C8F92))) }
        }
    }
}

private struct IdeaCard: View {
    let idea: Idea
    let width: Double
    @Environment(StudioModel.self) private var studio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button { studio.drafts[.generate]?.instruction = idea.prompt } label: {
            VStack(alignment: .leading, spacing: 9) {
                Canvas { idea.draw($0, $1) }
                    .frame(width: width, height: width * 1.3)
                    .background(LinearGradient(colors: idea.colors, startPoint: .top, endPoint: .bottom))
                    .clipShape(.rect(cornerRadius: 18, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.35)) }
                    .shadow(color: idea.colors[1].opacity(isHovered ? 0.55 : 0.35), radius: isHovered ? 20 : 12, y: isHovered ? 12 : 7)
                Text(idea.title).font(.system(size: 12, weight: .semibold)).lineLimit(2).frame(width: width, alignment: .leading)
            }
            .offset(y: isHovered && !reduceMotion ? -5 : 0)
            .animation(.snappy(duration: 0.22), value: isHovered)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(idea.prompt)
    }
}
