import StillroomCore
import SwiftUI

/// A titled block of settings.
struct Panel<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title).font(Theme.label).foregroundStyle(Theme.muted).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(15)
        .background(Theme.card, in: .rect(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line.opacity(0.7)) }
    }
}

struct InspectorView: View {
    let workflow: Workflow
    @Environment(StudioModel.self) private var studio
    @Environment(\.tincture) private var tincture
    @State private var showsAdvanced = false

    private var draft: Binding<Draft> { Binding(get: { studio.drafts[workflow]! }, set: { studio.drafts[workflow] = $0 }) }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                modelPanel
                shapePanel
                seedPanel
                promptPanel
                advancedPanel
            }
            .padding(.trailing, 20).padding(.bottom, 20)
        }
        .scrollIndicators(.never)
        .disabled(studio.isRunning)
        .opacity(studio.isRunning ? 0.6 : 1)
    }

    // MARK: Model

    private var modelPanel: some View {
        @Bindable var studio = studio
        return Panel(title: "Model") {
            Menu {
                Picker("Model", selection: $studio.modelID) { ForEach(studio.catalog.models) { Text($0.name).tag($0.id) } }.pickerStyle(.inline).labelsHidden()
            } label: {
                HStack {
                    Text(shortName(studio.model)).fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.muted)
                }
                .contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).accessibilityLabel("Model: \(studio.model.name)")
            if studio.model.license.commercialUse { Tag(text: "Commercial use allowed", symbol: "checkmark", color: Theme.safe) } else { Tag(text: "Research and evaluation only", symbol: "graduationcap.fill", color: Theme.caution) }
        }
    }

    private func shortName(_ model: ModelCatalog.Model) -> String { model.name.replacingOccurrences(of: " (4-bit)", with: "") }

    // MARK: Shape

    /// Without a subject there is nothing to match, so that choice shows what is used instead.
    private var sizeMode: SizeMode {
        let mode = studio.settings.sizeMode
        return mode == .matchSubject && !workflow.needsSubject ? .preset(studio.catalog.dimensionPresets[0].id) : mode
    }

    private var shapePanel: some View {
        @Bindable var studio = studio
        let size = studio.size(for: workflow)
        return Panel(title: "Shape") {
            HStack(spacing: 6) {
                if workflow.needsSubject { shape("Match", .matchSubject, 13, 17, symbol: "person.fill") }
                ForEach(studio.catalog.dimensionPresets) { preset in
                    let ratio = Double(preset.width) / Double(preset.height)
                    shape(preset.id == "portrait" ? "Tall" : preset.id == "landscape" ? "Wide" : preset.label, .preset(preset.id), ratio >= 1 ? 22 : 22 * ratio, ratio >= 1 ? 22 / ratio : 22)
                }
                shape("Custom", .custom, 20, 20, symbol: "ruler")
            }
            if studio.settings.sizeMode == .custom {
                HStack(spacing: 8) {
                    DimensionField(title: "Width", value: $studio.settings.customWidth)
                    Text("×").foregroundStyle(Theme.muted)
                    DimensionField(title: "Height", value: $studio.settings.customHeight)
                }
            }
            Text("\(String(size.width)) × \(String(size.height)) pixels").font(.callout).monospacedDigit().foregroundStyle(Theme.muted)
            if let warning = studio.sizeWarning(for: workflow) { Label(warning, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Theme.caution).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func shape(_ title: String, _ mode: SizeMode, _ width: Double, _ height: Double, symbol: String? = nil) -> some View {
        let isOn = sizeMode == mode
        return Button { studio.settings.sizeMode = mode } label: {
            VStack(spacing: 6) {
                Group {
                    if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .semibold)) } else { RoundedRectangle(cornerRadius: 3.5, style: .continuous).strokeBorder(lineWidth: 2).frame(width: width, height: height) }
                }
                .frame(height: 24)
                Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(isOn ? tincture.onFill : Theme.ink.opacity(0.8))
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background { let box = RoundedRectangle(cornerRadius: 12, style: .continuous); if isOn { box.fill(tincture.fill) } else { box.fill(Theme.well) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: Seed

    private var seedPanel: some View {
        @Bindable var studio = studio
        return Panel(title: "Seed") {
            Toggle(isOn: $studio.settings.randomSeed) { Text("New for each image").frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small)
            HStack {
                Image(systemName: "dice.fill").foregroundStyle(studio.settings.randomSeed ? Theme.muted : tincture.accent)
                TextField("Seed", value: $studio.settings.seed, format: .number.grouping(.never)).textFieldStyle(.plain).monospacedDigit().disabled(studio.settings.randomSeed).foregroundStyle(studio.settings.randomSeed ? Theme.muted : Theme.ink)
            }
            .padding(.horizontal, 11).frame(height: 34).background(Theme.well, in: .rect(cornerRadius: 10, style: .continuous))
        }
    }

    // MARK: Prompt

    private var promptPanel: some View {
        Panel(title: workflow.needsSubject ? "Instruction" : "Output") {
            if workflow.needsSubject {
                Toggle(isOn: draft.keepsIdentity) { Text("Keep identity and lighting").frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small).disabled(draft.wrappedValue.customPrompt != nil)
            }
            if studio.model.supportsTransparency {
                Toggle(isOn: draft.transparent) { Text("Transparent cutout (RGBA)").frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small)
            }
            if workflow.needsSubject { promptEditor }
        }
    }

    @ViewBuilder private var promptEditor: some View {
        let shown = draft.wrappedValue.customPrompt ?? studio.automaticPrompt(workflow)
        TextEditor(text: Binding(get: { shown }, set: { new in
            // Focusing the field writes the same text back; that is not an edit.
            if new != draft.wrappedValue.customPrompt ?? studio.automaticPrompt(workflow) { draft.wrappedValue.customPrompt = new }
        }))
        .font(.system(size: 12)).lineSpacing(2).scrollContentBackground(.hidden).frame(minHeight: 116, maxHeight: 170)
        .overlay(alignment: .topLeading) {
            if shown.isEmpty { Text("What the model is told appears here as you add photos and describe the change. You can edit it.").font(.system(size: 12)).foregroundStyle(Theme.muted).padding(.leading, 5).allowsHitTesting(false) }
        }
        .padding(8).background(Theme.well, in: .rect(cornerRadius: 12, style: .continuous))
        .accessibilityLabel("Prompt sent to the model").withoutWritingTools()
        if draft.wrappedValue.customPrompt != nil {
            HStack {
                Text("Edited by you").font(.callout).foregroundStyle(Theme.muted)
                Spacer()
                Button("Rebuild") { draft.wrappedValue.customPrompt = nil }.buttonStyle(QuietButton()).help("Discard your changes and build the instruction from the fields again")
            }
        }
    }

    // MARK: Advanced

    private var advancedPanel: some View {
        @Bindable var studio = studio
        let standard = studio.model.parameters
        return VStack(alignment: .leading, spacing: 12) {
            Button { withAnimation(.snappy(duration: 0.2)) { showsAdvanced.toggle() } } label: {
                HStack {
                    Text("Advanced").font(Theme.label).foregroundStyle(Theme.muted)
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.muted).rotationEffect(.degrees(showsAdvanced ? 180 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityValue(showsAdvanced ? "expanded" : "collapsed")
            if showsAdvanced {
                Toggle(isOn: Binding(get: { studio.settings.advanced }, set: { if $0 { studio.settings.advanced = true } else { studio.resetAdvanced() } })) { Text("Override model settings").frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small)
                Group {
                    Stepper(value: $studio.settings.steps, in: 1...50) { HStack { Text("Steps"); Spacer(); Text("\(studio.settings.steps)").monospacedDigit().foregroundStyle(Theme.muted) } }
                    HStack {
                        Text("CFG")
                        Slider(value: $studio.settings.cfgScale, in: 1...8, step: 0.5) { Text("CFG scale") }.labelsHidden().controlSize(.small)
                        Text(studio.settings.cfgScale, format: .number.precision(.fractionLength(1))).monospacedDigit().foregroundStyle(Theme.muted).frame(width: 26, alignment: .trailing)
                    }
                    Picker("Sampler", selection: $studio.settings.sampler) { ForEach(["euler", "euler_a", "heun", "dpm++2m", "lcm", "res_multistep"], id: \.self) { Text($0) } }
                    // At CFG 1 the model never looks at a negative prompt.
                    if studio.settings.cfgScale != 1 {
                        TextField("Negative prompt", text: $studio.settings.negativePrompt, axis: .vertical).lineLimit(2...4).textFieldStyle(.plain)
                            .padding(9).background(Theme.well, in: .rect(cornerRadius: 10, style: .continuous)).withoutWritingTools()
                    }
                }
                .disabled(!studio.settings.advanced)
                if studio.settings.steps != standard.steps || studio.settings.cfgScale != standard.cfgScale || studio.settings.sampler != standard.sampler {
                    Text("This model was made for \(standard.steps) steps, CFG \(standard.cfgScale.formatted()) and \(standard.sampler). Other values are usually slower and look worse.")
                        .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(15)
        .background(Theme.card, in: .rect(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line.opacity(0.7)) }
    }
}

/// Shows what the user types and snaps it to a multiple of 32 when they are done.
private struct DimensionField: View {
    let title: String
    @Binding var value: Int

    var body: some View {
        TextField(title, value: Binding(get: { value }, set: { value = ImageSize.snap($0) }), format: .number.grouping(.never))
            .textFieldStyle(.plain).multilineTextAlignment(.center).monospacedDigit()
            .frame(maxWidth: .infinity).frame(height: 34).background(Theme.well, in: .rect(cornerRadius: 10, style: .continuous))
            .accessibilityLabel(title)
    }
}
