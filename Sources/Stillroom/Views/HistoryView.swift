import StillroomCore
import SwiftUI

struct HistoryView: View {
    @Environment(StudioModel.self) private var studio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var filter: Workflow?
    @State private var deleting: OutputRecord?
    @State private var hovered: UUID?

    private var records: [OutputRecord] {
        studio.history.filter { record in
            (filter == nil || record.workflow == filter) && (search.isEmpty || record.prompt.localizedCaseInsensitiveContains(search) || String(record.seed) == search)
        }
    }
    /// Newest day first.
    private var days: [(day: Date, records: [OutputRecord])] {
        Dictionary(grouping: records) { Calendar.current.startOfDay(for: $0.created) }.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }
    private var selected: OutputRecord? { studio.history.first { $0.id == studio.selectedRecordID } }

    var body: some View {
        Group {
            if studio.history.isEmpty { empty } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        filters
                        grid
                    }
                    .frame(maxWidth: .infinity)
                    if let selected {
                        HistoryDetail(record: selected) { deleting = selected }.frame(width: 312).padding([.trailing, .bottom], 20)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: selected == nil)
                .onDeleteCommand { deleting = selected }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog("Delete this image?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { record in
            Button("Delete", role: .destructive) { studio.delete(record) }
        } message: { _ in Text("The image, its settings and the photos used for it are deleted right away. This cannot be undone.") }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            HStack(alignment: .bottom, spacing: 16) {
                ForEach(Workflow.allCases) { workflow in BottleView(level: 0.25).environment(\.tincture, workflow.tincture).frame(height: 96) }
            }
            .padding(.bottom, 12)
            Text("The shelf is empty").font(Theme.display(28))
            Text("Everything you make is kept here, on this Mac only.").font(.title3).foregroundStyle(Theme.onRoom)
            Button("Make an Image") { studio.open(.generate) }.buttonStyle(FilledButton(large: true)).padding(.top, 8)
        }
    }

    private var filters: some View {
        HStack(spacing: 7) {
            chip("All", nil)
            ForEach(Workflow.allCases) { chip($0.title, $0) }
            Spacer(minLength: 8)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                TextField("Prompt or seed", text: $search).textFieldStyle(.plain)
            }
            .padding(.horizontal, 12).frame(minWidth: 110, maxWidth: 210).frame(height: 32).background(Theme.card, in: .capsule).overlay { Capsule().strokeBorder(Theme.line) }
        }
        .padding(.horizontal, 24).padding(.bottom, 8)
    }

    private func chip(_ title: String, _ workflow: Workflow?) -> some View {
        let isOn = filter == workflow, tincture = workflow?.tincture ?? .bottle
        return Button { filter = workflow } label: {
            Text(title).font(.system(size: 12, weight: .semibold)).fixedSize().foregroundStyle(isOn ? tincture.onFill : Theme.ink).padding(.horizontal, 13).frame(height: 32)
                .background { if isOn { Capsule().fill(tincture.fill) } else { Capsule().fill(Theme.card) } }
                .overlay { if !isOn { Capsule().strokeBorder(Theme.line) } }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 158, maximum: 230), spacing: 16)], alignment: .leading, spacing: 16) {
                ForEach(days, id: \.day) { day, records in
                    Section {
                        ForEach(records) { record in
                            Button { studio.selectedRecordID = studio.selectedRecordID == record.id ? nil : record.id } label: { thumbnail(record) }
                                .buttonStyle(.plain)
                                .onHover { hovered = $0 ? record.id : (hovered == record.id ? nil : hovered) }
                                .accessibilityLabel(record.prompt)
                                .accessibilityAddTraits(studio.selectedRecordID == record.id ? .isSelected : [])
                                .contextMenu {
                                    RecordMenu(record: record)
                                    Divider()
                                    Button("Delete…", role: .destructive) { deleting = record }
                                }
                        }
                    } header: { Text(title(day)).font(Theme.display(17)).padding(.top, 10) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24).padding(.bottom, 24)
            if records.isEmpty { Text("Nothing matches").font(Theme.display(20)).foregroundStyle(Theme.onRoom).padding(.top, 80) }
        }
    }

    private func title(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(date: .long, time: .omitted)
    }

    private func thumbnail(_ record: OutputRecord) -> some View {
        let isSelected = studio.selectedRecordID == record.id, isHovered = hovered == record.id, tincture = record.workflow.tincture
        return Color.clear
            .aspectRatio(0.8, contentMode: .fit)
            .overlay { if let image = studio.image(for: record, maxSide: 440) { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
            .background(Theme.card)
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                Image(systemName: record.workflow.symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(tincture.onFill).frame(width: 28, height: 28)
                    .background(tincture.fill, in: .circle).overlay { Circle().strokeBorder(.white.opacity(0.35)) }.padding(10).accessibilityHidden(true)
            }
            .padding(isSelected ? 4 : 0)
            .overlay { if isSelected { RoundedRectangle(cornerRadius: 21, style: .continuous).strokeBorder(tincture.fill, lineWidth: 3) } }
            .shadow(color: .black.opacity(isHovered ? 0.34 : 0.18), radius: isHovered ? 20 : 11, y: isHovered ? 11 : 6)
            .offset(y: isHovered && !reduceMotion ? -4 : 0)
            .animation(.snappy(duration: 0.2), value: isHovered)
            .contentShape(.rect)
    }
}

private struct HistoryDetail: View {
    let record: OutputRecord
    let delete: () -> Void
    @Environment(StudioModel.self) private var studio

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let image = studio.image(for: record) { PhotoView(image: image).frame(maxWidth: .infinity).frame(maxHeight: 300) }
                HStack(spacing: 8) {
                    Button { studio.rerun(record, newSeed: true) } label: { Text("New Variation").frame(maxWidth: .infinity) }.buttonStyle(FilledButton()).help("Same settings and photos, new seed")
                    Button("Run Again") { studio.rerun(record, newSeed: false) }.buttonStyle(QuietButton()).help("Same settings, photos and seed")
                }
                .disabled(studio.isRunning)
                Text(record.prompt).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
                    row("Recipe", studio.catalog.models.first { $0.id == record.modelID }?.name ?? record.modelID)
                    row("Seed", String(record.seed))
                    row("Size", record.sizeText)
                    row("Steps", "\(record.steps), CFG \(record.cfgScale.formatted()), \(record.sampler)")
                    row("Created", record.created.formatted(date: .abbreviated, time: .shortened))
                }
                .font(.callout).padding(13).frame(maxWidth: .infinity, alignment: .leading).background(Theme.well, in: .rect(cornerRadius: 14, style: .continuous))
                HStack(spacing: 6) {
                    Menu { UseAsSubjectButtons(record: record) } label: { Text("Edit Further") }.menuStyle(.button).buttonStyle(QuietButton()).fixedSize()
                    Spacer(minLength: 0)
                    Group {
                        Button("Copy", systemImage: "doc.on.doc") { studio.copy(record) }.help("Copy. Stays on this Mac's clipboard.")
                        Button("Reveal in Finder", systemImage: "folder") { studio.reveal(record) }.help("Reveal in Finder")
                        Button("Save PNG…", systemImage: "square.and.arrow.down") { studio.save(record) }.help("Save PNG")
                        Button("Delete…", systemImage: "trash", role: .destructive, action: delete).help("Delete")
                    }
                    .buttonStyle(QuietButton(round: true)).labelStyle(.iconOnly)
                }
            }
            .padding(16)
        }
        .scrollIndicators(.never)
        .environment(\.tincture, record.workflow.tincture)
        .cardSurface(radius: 24)
    }

    private func row(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(name).foregroundStyle(Theme.muted)
            Text(value).monospacedDigit().textSelection(.enabled)
        }
    }
}
