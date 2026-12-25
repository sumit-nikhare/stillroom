import StillroomCore
import SwiftUI

/// Photos, instruction and the Generate button, on one card.
struct ComposerView: View {
    let workflow: Workflow
    let showsWells: Bool
    let photos: Namespace.ID
    @Binding var showsMask: Bool
    @Environment(StudioModel.self) private var studio

    private var instruction: Binding<String> { Binding(get: { studio.drafts[workflow]!.instruction }, set: { studio.drafts[workflow]!.instruction = $0 }) }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            if workflow.needsSubject, showsWells { wells }
            VStack(alignment: .leading, spacing: 10) {
                if workflow == .pose { PoseChips() }
                PromptField(text: instruction, placeholder: workflow.placeholder)
                HStack(spacing: 10) {
                    PasteButton(payloadType: String.self) { texts in
                        // Added to what is there, so that a paste never wipes out typed text.
                        let old = instruction.wrappedValue, new = texts.joined(separator: " ")
                        instruction.wrappedValue = old.isEmpty ? new : old + (old.last?.isWhitespace == true ? "" : " ") + new
                    }
                    .labelStyle(.titleAndIcon).buttonBorderShape(.capsule).help("Paste text into the description")
                    if workflow == .studio { maskButton }
                    Spacer(minLength: 0)
                    if let missing = studio.missingInput(workflow), !studio.isRunning {
                        Text(missing).font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    Button { studio.generate(workflow) } label: { HStack(spacing: 8) { Text("Generate"); Image(systemName: "arrow.up").font(.system(size: 12, weight: .black)) } }
                        .buttonStyle(FilledButton(large: true))
                        .disabled(studio.isRunning || studio.missingInput(workflow) != nil)
                        .help("Generate (⌘↩)")
                }
            }
        }
        .padding(16)
        .fixedSize(horizontal: false, vertical: true)
        .cardSurface(radius: 26)
    }

    private var wells: some View {
        HStack(alignment: .top, spacing: 8) {
            ImageWell(title: "Subject", isRequired: true, well: .subject, workflow: workflow, height: 116).matchedGeometryEffect(id: 0, in: photos)
            if workflow == .clothes || workflow == .pose {
                Button("Swap photos", systemImage: "arrow.left.arrow.right") { studio.swapImages(workflow) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).frame(height: 116).help("Swap the two photos")
                    .disabled(studio.image(.subject, workflow) == nil || studio.image(.reference(0), workflow) == nil)
            }
            ForEach(Array(workflow.referenceTitles.enumerated()), id: \.offset) { index, title in
                ImageWell(title: title, isRequired: false, well: .reference(index), workflow: workflow, height: 116).matchedGeometryEffect(id: index + 1, in: photos)
            }
        }
        .disabled(studio.isRunning)
    }

    private var maskButton: some View {
        let painted = MaskRenderer.hasPaint(studio.drafts[workflow]!.strokes)
        return Button { showsMask.toggle() } label: { Label(painted ? "Edit Mask" : "Paint Mask", systemImage: "paintbrush.pointed.fill").labelStyle(.titleAndIcon).fixedSize() }
            .buttonStyle(QuietButton(isOn: showsMask || painted))
            .disabled(studio.image(.subject, workflow) == nil || studio.isRunning)
            .help("Paint the area that may change. Everything else stays exactly the same.")
    }
}

private struct PoseChips: View {
    @Environment(StudioModel.self) private var studio
    @Environment(\.tincture) private var tincture

    var body: some View {
        // Wraps instead of scrolling, so no pose is ever hidden.
        WrappingRow(spacing: 6) {
            ForEach(PosePreset.allCases) { pose in
                let isOn = studio.drafts[.pose]!.pose == pose
                Button { studio.drafts[.pose]!.pose = isOn ? nil : pose } label: {
                    Text(pose.label).font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .foregroundStyle(isOn ? tincture.onFill : Theme.ink)
                        .background { if isOn { Capsule().fill(tincture.fill) } else { Capsule().fill(Theme.well) } }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }
}

struct WrappingRow: Layout {
    let spacing: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, origin) in zip(subviews, arrange(subviews, width: bounds.width).origins) {
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: Double) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = [], x = 0.0, y = 0.0, rowHeight = 0.0, widest = 0.0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (origins, CGSize(width: widest, height: y + rowHeight))
    }
}

private struct PromptField: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 15))
            .scrollContentBackground(.hidden)
            .frame(minHeight: 50, maxHeight: 96)
            .padding(.leading, -5) // The text view insets its text; this lines it up with the row below.
            .overlay(alignment: .topLeading) {
                if text.isEmpty { Text(placeholder).font(.system(size: 15)).foregroundStyle(Theme.muted).padding(.leading, 1).allowsHitTesting(false).accessibilityHidden(true) }
            }
            .accessibilityLabel(placeholder)
            .withoutWritingTools()
    }
}
