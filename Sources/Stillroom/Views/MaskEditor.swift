import StillroomCore
import SwiftUI

struct Brush: Equatable {
    var width = 0.08
    var erases = false
}

/// The painted area, drawn the same way as `MaskRenderer` does it for the engine.
struct MaskPaint: View {
    let strokes: [MaskStroke]

    var body: some View {
        Canvas { context, size in
            func place(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * size.width, y: point.y * size.height) }
            context.drawLayer { layer in
                for stroke in strokes {
                    guard let first = stroke.points.first else { continue }
                    var path = Path()
                    path.move(to: place(first))
                    for point in stroke.points.count > 1 ? stroke.points[1...] : [first] { path.addLine(to: place(point)) }
                    layer.blendMode = stroke.erases ? .clear : .normal
                    layer.stroke(path, with: .color(.red), style: StrokeStyle(lineWidth: stroke.width * size.width, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Paints the area that may change. The photo is shown exactly as it will be sent, so
/// what the user paints is what the engine gets.
struct MaskEditor: View {
    let image: CGImage
    let size: ImageSize
    @Binding var brush: Brush
    @Binding var strokes: [MaskStroke]
    let done: () -> Void
    @State private var current: MaskStroke?
    @State private var pointer: CGPoint?

    var body: some View {
        VStack(spacing: 0) {
            tools
            GeometryReader { area in
                let ratio = Double(size.width) / Double(size.height)
                let width = min(area.size.width, area.size.height * ratio), height = width / ratio
                Image(decorative: image, scale: 1).resizable().scaledToFill()
                    .frame(width: width, height: height)
                    .clipShape(.rect(cornerRadius: 14, style: .continuous))
                    .overlay { MaskPaint(strokes: strokes + (current.map { [$0] } ?? [])).opacity(0.5) }
                    .overlay { cursor(width) }
                    .contentShape(.rect)
                    .gesture(draw(width, height))
                    .onContinuousHover { phase in if case .active(let point) = phase { pointer = point } else { pointer = nil } }
                    .position(x: area.size.width / 2, y: area.size.height / 2)
            }
            .padding(16)
        }
        .accessibilityLabel("Mask editor")
    }

    private var tools: some View {
        HStack(spacing: 14) {
            Picker("Tool", selection: $brush.erases) {
                Label("Paint", systemImage: "paintbrush.fill").tag(false)
                Label("Erase", systemImage: "eraser.fill").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Slider(value: $brush.width, in: 0.01...0.3) { Text("Size") }.frame(maxWidth: 220)
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward") { strokes.removeLast() }.buttonStyle(QuietButton(round: true)).labelStyle(.iconOnly).help("Undo the last stroke").disabled(strokes.isEmpty)
            Button("Clear") { strokes = [] }.buttonStyle(QuietButton()).disabled(strokes.isEmpty)
            Button("Done", action: done).buttonStyle(FilledButton()).keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .cardSurface(radius: 26)
        .padding(.horizontal, 20)
    }

    @ViewBuilder private func cursor(_ width: Double) -> some View {
        if let pointer {
            Circle().strokeBorder(.white, lineWidth: 1.5).shadow(color: .black, radius: 1)
                .frame(width: brush.width * width, height: brush.width * width).position(pointer).allowsHitTesting(false)
        }
    }

    private func draw(_ width: Double, _ height: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                pointer = value.location
                let point = CGPoint(x: value.location.x / width, y: value.location.y / height)
                if current == nil { current = MaskStroke(points: [], width: brush.width, erases: brush.erases) }
                current?.points.append(point)
            }
            .onEnded { _ in
                if let current { strokes.append(current) }
                current = nil
            }
    }
}
