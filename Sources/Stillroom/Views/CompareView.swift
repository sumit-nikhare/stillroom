import SwiftUI

/// Before and after, divided by a line the user can drag or move with the arrow keys.
struct CompareView: View {
    let before: CGImage
    let after: CGImage
    @State private var position = 1.0
    @Environment(\.tincture) private var tincture
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { area in
            let ratio = Double(after.width) / Double(max(1, after.height))
            let width = min(area.size.width, area.size.height * ratio), height = width / ratio
            ZStack(alignment: .leading) {
                PhotoView(image: after)
                Image(decorative: before, scale: 1).resizable()
                    .mask(alignment: .leading) { Rectangle().frame(width: width * position) }
                    .clipShape(.rect(cornerRadius: 14, style: .continuous))
                Rectangle().fill(.white).frame(width: 3).shadow(radius: 2).offset(x: width * position - 1.5)
                Image(systemName: "arrow.left.and.right").font(.system(size: 13, weight: .black)).foregroundStyle(tincture.onFill)
                    .frame(width: 38, height: 38).background(tincture.fill, in: .circle).overlay { Circle().strokeBorder(.white, lineWidth: 2.5) }.shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                    .offset(x: width * position - 19)
            }
            .overlay(alignment: .topLeading) { label("Before").opacity(position > 0.15 ? 1 : 0) }
            .overlay(alignment: .topTrailing) { label("After").opacity(position < 0.85 ? 1 : 0) }
            .frame(width: width, height: height)
            .photoShadow()
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { position = min(max($0.location.x / width, 0), 1) })
            .position(x: area.size.width / 2, y: area.size.height / 2)
        }
        .onAppear {
            // Opens on the old photo and wipes to the middle, which shows what the line is for.
            guard !reduceMotion else { position = 0.5; return }
            withAnimation(.smooth(duration: 0.9).delay(0.15)) { position = 0.5 }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { position = max(0, position - 0.05); return .handled }
        .onKeyPress(.rightArrow) { position = min(1, position + 0.05); return .handled }
        .accessibilityElement()
        .accessibilityLabel("Before and after comparison")
        .accessibilityValue("\(Int(position * 100)) percent before")
        .accessibilityAdjustableAction { position = min(max(position + ($0 == .increment ? 0.1 : -0.1), 0), 1) }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 11).padding(.vertical, 5)
            .background(.black.opacity(0.55), in: .capsule).padding(12)
    }
}
