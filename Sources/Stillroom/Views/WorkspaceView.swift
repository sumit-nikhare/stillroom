import StillroomCore
import SwiftUI

/// The stage with the photo on it, and the composer below.
struct WorkspaceView: View {
    let workflow: Workflow
    @Environment(StudioModel.self) private var studio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var photos
    @State private var showsMask = false
    @State private var brush = Brush()

    private var draft: Draft { studio.drafts[workflow]! }
    private var isRunningHere: Bool { studio.runningWorkflow == workflow }
    private var result: OutputRecord? { studio.results[workflow] }
    /// Until there is a subject, the photo wells are the stage.
    private var startsWithWells: Bool { workflow.needsSubject && draft.subject == nil && result == nil && !isRunningHere && studio.isModelReady }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if !showsMask, !isRunningHere { Filmstrip(workflow: workflow) }
                // The zero minimum matters: measured at no width, wrapped text is endlessly
                // tall, and the window would grow to fit it.
                stage.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            }
            ComposerView(workflow: workflow, showsWells: !startsWithWells, photos: photos, showsMask: $showsMask)
                .padding([.horizontal, .bottom], 20)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: startsWithWells)
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: result)
        .animation(.easeOut(duration: 0.25), value: isRunningHere)
        .onChange(of: studio.isRunning) { if studio.isRunning { showsMask = false } }
        .onChange(of: draft.subject == nil) { if draft.subject == nil { showsMask = false } }
    }

    /// With a mask, shows the crop that will be sent and what may change in it.
    @ViewBuilder private func subjectPhoto(_ image: CGImage) -> some View {
        if workflow == .studio, MaskRenderer.hasPaint(draft.strokes) {
            let size = studio.size(for: workflow)
            Color.clear.aspectRatio(Double(size.width) / Double(size.height), contentMode: .fit)
                .overlay { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                .overlay { MaskPaint(strokes: draft.strokes).opacity(0.4) }
                .clipShape(.rect(cornerRadius: 14, style: .continuous))
        } else {
            PhotoView(image: image)
        }
    }

    @ViewBuilder private var stage: some View {
        if isRunningHere {
            RunningStage()
        } else if showsMask, let subject = draft.subject {
            MaskEditor(image: subject.image, size: studio.size(for: workflow), brush: $brush,
                       strokes: Binding(get: { studio.drafts[workflow]!.strokes }, set: { studio.drafts[workflow]!.strokes = $0 })) { showsMask = false }
        } else if case .failed(let message) = studio.run {
            Message(title: "The image was not made", text: message) {
                Button("Show Logs") { studio.showsLogs = true }.buttonStyle(QuietButton())
                Button("OK") { studio.dismissError() }.buttonStyle(FilledButton())
            }
        } else if let result, let image = studio.image(for: result) {
            ResultStage(record: result, image: image).id(result.id).transition(.opacity)
        } else if let subject = draft.subject {
            subjectPhoto(subject.image).photoShadow().padding(24)
        } else if !studio.isModelReady {
            Message(title: "Fill the first bottle", text: "\(studio.model.name) runs entirely on this Mac. Download it once, or import files you already have.", showsBottle: true) {
                Button("Set Up a Model") { studio.section = .models }.buttonStyle(FilledButton(large: true))
            }
        } else if startsWithWells {
            StartingWells(workflow: workflow, photos: photos)
        } else {
            IdeaCards()
        }
    }
}

extension View {
    func photoShadow() -> some View { shadow(color: .black.opacity(0.32), radius: 28, y: 14) }
}

private struct Message<Actions: View>: View {
    let title: String
    let text: String
    var showsBottle = false
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 16) {
            if showsBottle { BottleView(level: 0.16).frame(height: 150).padding(.bottom, 6) }
            Text(title).font(Theme.display(28)).multilineTextAlignment(.center)
            Text(text).font(.title3).foregroundStyle(Theme.onRoom).multilineTextAlignment(.center).textSelection(.enabled).frame(maxWidth: 440)
            HStack(spacing: 10) { actions }.padding(.top, 6)
        }
        .padding(24)
    }
}

/// Large photo wells in the middle of the stage. They move into the composer once used.
private struct StartingWells: View {
    let workflow: Workflow
    let photos: Namespace.ID

    var body: some View {
        // Smaller in a short or narrow window, for example with the logs open.
        ViewThatFits {
            layout(290, headline: 38)
            layout(230, headline: 32)
            layout(180, headline: 26)
            layout(116, headline: 22)
        }
        .padding(20)
    }

    private func layout(_ height: Double, headline size: Double) -> some View {
        VStack(spacing: height * 0.11) {
            VStack(spacing: 8) {
                Text(headline).font(Theme.display(size)).multilineTextAlignment(.center)
                Text("Drop, choose or paste a photo. It never leaves this Mac.").font(size > 30 ? .title3 : .body).foregroundStyle(Theme.onRoom)
            }
            HStack(alignment: .top, spacing: 18) {
                ImageWell(title: "Subject", isRequired: true, well: .subject, workflow: workflow, height: height).matchedGeometryEffect(id: 0, in: photos)
                ForEach(Array(workflow.referenceTitles.enumerated()), id: \.offset) { index, title in
                    ImageWell(title: title, isRequired: false, well: .reference(index), workflow: workflow, height: height).matchedGeometryEffect(id: index + 1, in: photos)
                }
            }
        }
        .fixedSize()
    }

    private var headline: String {
        switch workflow {
        case .generate: ""
        case .clothes: "Who gets new clothes?"
        case .pose: "Who strikes a pose?"
        case .studio: "What needs a touch-up?"
        }
    }
}

// MARK: Running

/// The bottle fills as the image takes shape.
private struct RunningStage: View {
    @Environment(StudioModel.self) private var studio
    @Environment(\.tincture) private var tincture

    var body: some View {
        ZStack {
            // The bottle lights the wall behind it.
            RadialGradient(colors: [tincture.glow.opacity(0.42), tincture.glow.opacity(0)], center: UnitPoint(x: 0.5, y: 0.4), startRadius: 0, endRadius: 330).accessibilityHidden(true)
            if case .running(let text, let fraction, let since, let finish) = studio.run {
                VStack(spacing: 0) {
                    BottleView(level: fraction.map { 0.08 + 0.92 * $0 } ?? 0.08, isMoving: true).frame(minHeight: 90, maxHeight: 270).photoShadow()
                    Text(text).font(Theme.display(24)).monospacedDigit().contentTransition(.numericText()).padding(.top, 24)
                    HStack(spacing: 6) {
                        Text(since, style: .timer).monospacedDigit().accessibilityLabel("Elapsed time")
                        if let finish { Text("·"); Text(Self.remaining(finish)) }
                    }
                    .font(.title3).foregroundStyle(Theme.onRoom).padding(.top, 6)
                    Button("Cancel", role: .cancel) { studio.cancel() }.buttonStyle(QuietButton()).disabled(text == "Cancelling…").help("Cancel (⌘.)").padding(.top, 18)
                }
                .padding(20)
                .accessibilityElement(children: .contain)
                .accessibilityValue(fraction.map { "\(Int($0 * 100)) percent" } ?? "")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static func remaining(_ finish: Date) -> String {
        let seconds = max(1, finish.timeIntervalSinceNow)
        return seconds < 50 ? "Less than a minute left" : "About \(Int((seconds / 60).rounded(.up))) min left"
    }
}

// MARK: Results

private struct ResultStage: View {
    let record: OutputRecord
    let image: CGImage
    @Environment(StudioModel.self) private var studio

    var body: some View {
        VStack(spacing: 16) {
            if let before = studio.before(record) { CompareView(before: before, after: image) } else {
                PhotoView(image: image).photoShadow().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 12) {
                Text("\(record.sizeText)   Seed \(String(record.seed))").font(.callout).monospacedDigit().foregroundStyle(Theme.onRoom).textSelection(.enabled).lineLimit(1)
                Spacer(minLength: 0)
                RecordActions(record: record)
            }
        }
        .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 16)
    }
}

/// Earlier results of this mode, for flipping between variations.
private struct Filmstrip: View {
    let workflow: Workflow
    @Environment(StudioModel.self) private var studio
    @Environment(\.tincture) private var tincture

    private var records: [OutputRecord] { Array(studio.history.lazy.filter { $0.workflow == workflow }.prefix(20)) }

    var body: some View {
        if !records.isEmpty, studio.results[workflow] != nil || records.count > 1 {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(records) { record in
                        let isShown = studio.results[workflow]?.id == record.id
                        Button { studio.show(result: record) } label: {
                            Color.clear.frame(width: 50, height: 62)
                                .overlay { if let image = studio.image(for: record, maxSide: 440) { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                                .clipShape(.rect(cornerRadius: 11, style: .continuous))
                                .padding(3)
                                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(isShown ? AnyShapeStyle(tincture.fill) : AnyShapeStyle(.clear), lineWidth: 2.5) }
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help(record.prompt)
                        .accessibilityLabel("Result, seed \(String(record.seed))")
                        .accessibilityAddTraits(isShown ? .isSelected : [])
                        .contextMenu { RecordMenu(record: record) }
                    }
                }
                .padding(.vertical, 10).padding(.leading, 20)
            }
            .scrollIndicators(.never)
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

/// The main actions for a result, as buttons.
struct RecordActions: View {
    let record: OutputRecord
    @Environment(StudioModel.self) private var studio

    var body: some View {
        HStack(spacing: 8) {
            Menu { UseAsSubjectButtons(record: record) } label: { Label("Edit Further", systemImage: "wand.and.stars").labelStyle(.titleAndIcon) }
                .menuStyle(.button).buttonStyle(QuietButton()).fixedSize().help("Use this image as the subject of another edit")
            Button("Copy", systemImage: "doc.on.doc") { studio.copy(record) }.buttonStyle(QuietButton(round: true)).labelStyle(.iconOnly).help("Copy. Stays on this Mac's clipboard.")
            Button("Reveal in Finder", systemImage: "folder") { studio.reveal(record) }.buttonStyle(QuietButton(round: true)).labelStyle(.iconOnly).help("Reveal in Finder")
            Button("Save PNG…") { studio.save(record) }.buttonStyle(QuietButton()).fixedSize()
        }
    }
}

struct UseAsSubjectButtons: View {
    let record: OutputRecord
    @Environment(StudioModel.self) private var studio

    var body: some View {
        ForEach(Workflow.allCases.filter(\.needsSubject)) { workflow in
            Button(workflow.title, systemImage: workflow.symbol) { Task { await studio.useAsSubject(record, in: workflow) } }
        }
    }
}

/// The same actions, and rerunning, for context menus.
struct RecordMenu: View {
    let record: OutputRecord
    @Environment(StudioModel.self) private var studio

    var body: some View {
        Button("Run Again") { studio.rerun(record, newSeed: false) }.disabled(studio.isRunning)
        Button("New Variation") { studio.rerun(record, newSeed: true) }.disabled(studio.isRunning)
        Divider()
        Menu("Use as Subject") { UseAsSubjectButtons(record: record) }
        Divider()
        Button("Copy") { studio.copy(record) }
        Button("Save PNG…") { studio.save(record) }
        Button("Reveal in Finder") { studio.reveal(record) }
    }
}
