import StillroomCore
import SwiftUI
import UniformTypeIdentifiers

/// Takes a photo by drag and drop, from a file, or from the clipboard.
struct ImageWell: View {
    let title: String
    let isRequired: Bool
    let well: StudioModel.Well
    let workflow: Workflow
    let height: Double

    @Environment(StudioModel.self) private var studio
    @Environment(\.tincture) private var tincture
    @State private var isTargeted = false
    @State private var isHovered = false
    @State private var choosesFile = false

    private var isLarge: Bool { height > 170 }
    private var width: Double { (height * 0.8).rounded() }

    var body: some View {
        let photo = studio.image(well, workflow), radius = isLarge ? 24.0 : 14.0
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(isLarge ? Theme.card : Theme.well)
                if let photo {
                    Button { choosesFile = true } label: { Image(decorative: photo.image, scale: 1).resizable().scaledToFill().frame(width: width, height: height).contentShape(.rect) }
                        .buttonStyle(.plain).help("Click to replace, or drop another photo").accessibilityLabel("Replace \(title) photo")
                } else if isLarge { largeEmpty } else { smallEmpty }
            }
            .frame(width: width, height: height)
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .overlay {
                let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                if isTargeted { shape.strokeBorder(tincture.fill, lineWidth: 4) } else if photo == nil { shape.strokeBorder(tincture.accent.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])) } else { shape.strokeBorder(.white.opacity(0.35)) }
            }
            .overlay(alignment: .topTrailing) { if photo != nil { remove } }
            .overlay(alignment: .bottomTrailing) { if photo != nil { replaceByPasting } }
            .shadow(color: isLarge ? tincture.bottom.opacity(isTargeted ? 0.5 : 0.2) : .clear, radius: 22, y: 12)
            .scaleEffect(isTargeted ? 1.03 : 1)
            if !isLarge { Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted).lineLimit(1) }
        }
        .animation(.snappy(duration: 0.18), value: isTargeted)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title) photo, \(photo == nil ? "empty" : "added")")
        .contextMenu {
            Button("Choose…") { choosesFile = true }
            if photo != nil { Button("Remove", role: .destructive) { studio.set(nil, well, workflow) } }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $isTargeted) { studio.add($0, well, workflow) }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result { Task { await studio.add(url, well, workflow) } }
        }
    }

    private var largeEmpty: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            Image(systemName: symbol).font(.system(size: height * 0.12, weight: .semibold)).foregroundStyle(tincture.onFill)
                .frame(width: height * 0.27, height: height * 0.27).background(tincture.fill, in: .circle)
            Text(title).font(Theme.display(16)).padding(.top, 14)
            Text(isRequired ? "Drop a photo" : "Optional").font(.callout).foregroundStyle(Theme.muted).padding(.top, 3)
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                Button("Choose") { choosesFile = true }.buttonStyle(QuietButton())
                pasteButton.labelStyle(.titleAndIcon).controlSize(.large)
            }
            .fixedSize().padding(.bottom, 16)
        }
    }

    private var smallEmpty: some View {
        VStack(spacing: 7) {
            Button { choosesFile = true } label: {
                Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(tincture.accent).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
            }
            .buttonStyle(.plain).help("Drop a photo here, or click to choose one").accessibilityLabel("Choose \(title) photo")
            pasteButton.labelStyle(.titleAndIcon).controlSize(.small).padding(.bottom, 8)
        }
    }

    /// The system's own paste button. It turns itself off when the clipboard has no picture,
    /// and macOS never asks for permission when it is used.
    private var pasteButton: some View {
        PasteButton(supportedContentTypes: [.image, .fileURL]) { studio.add($0, well, workflow) }
            .buttonBorderShape(.capsule).tint(tincture.accent)
    }

    private var remove: some View {
        Button("Remove \(title) photo", systemImage: "xmark") { studio.set(nil, well, workflow) }
            .labelStyle(.iconOnly).font(.system(size: 9, weight: .black)).foregroundStyle(.white).frame(width: 20, height: 20)
            .background(.black.opacity(0.6), in: .circle).buttonStyle(.plain).padding(6).help("Remove this photo")
    }

    @ViewBuilder private var replaceByPasting: some View {
        if isHovered { pasteButton.labelStyle(.iconOnly).controlSize(.small).padding(6).help("Replace with the photo on the clipboard") }
    }

    private var symbol: String {
        switch (well, workflow) {
        case (.subject, _): "person.fill"
        case (.reference, .clothes): "tshirt.fill"
        case (.reference, .pose): "figure.walk"
        default: "photo.fill"
        }
    }
}
