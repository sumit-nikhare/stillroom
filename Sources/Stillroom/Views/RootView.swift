import StillroomCore
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(StudioModel.self) private var studio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let tincture = studio.section.tincture(studio.workflow)
        HStack(spacing: 0) {
            Rail()
            VStack(spacing: 0) {
                Header()
                HStack(spacing: 0) {
                    content.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    if studio.section == .image, studio.showsInspector {
                        InspectorView(workflow: studio.workflow).frame(width: 292).transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                if studio.showsLogs { LogsDrawer().frame(height: 220).transition(.move(edge: .bottom)) }
            }
        }
        .background { RoomLight(tincture: tincture).id(tincture.accent).transition(.opacity) }
        .environment(\.tincture, tincture)
        .tint(tincture.accent)
        .foregroundStyle(Theme.ink)
        .ignoresSafeArea(.container, edges: .top)
        .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: tincture)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: studio.showsInspector)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: studio.showsLogs)
        .background { PasteKeyMonitor { studio.section == .image && studio.paste(from: .general, into: studio.workflow) } }
        .alert("Something went wrong", isPresented: Binding(get: { studio.alert != nil }, set: { if !$0 { studio.alert = nil } })) {
            Button("OK") {}
        } message: { Text(studio.alert ?? "") }
    }

    @ViewBuilder private var content: some View {
        switch studio.section {
        case .image: WorkspaceView(workflow: studio.workflow).id(studio.workflow).transition(.opacity)
        case .audio: AudioView()
        case .history: HistoryView()
        case .models: ModelsView()
        }
    }
}

/// Sends Command-V to `paste` first. If that takes nothing, the key goes on to the text field.
private struct PasteKeyMonitor: NSViewRepresentable {
    let paste: @MainActor () -> Bool

    final class Coordinator { var paste: (@MainActor () -> Bool)?; var monitor: Any?; weak var view: NSView? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(), coordinator = context.coordinator
        coordinator.view = view
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "v",
                  event.window != nil, event.window === coordinator.view?.window else { return event }
            return MainActor.assumeIsolated { coordinator.paste?() == true } ? nil : event
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { context.coordinator.paste = paste }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.monitor.map(NSEvent.removeMonitor) }
}

// MARK: Rail

private struct Rail: View {
    @Environment(StudioModel.self) private var studio

    var body: some View {
        VStack(spacing: 6) {
            // Room for the window buttons.
            WindowDragArea().frame(height: 50)
            RailItem(section: .image)
            RailItem(section: .audio)
            Rectangle().fill(Theme.line).frame(width: 34, height: 1).padding(.vertical, 8)
            RailItem(section: .history)
            RailItem(section: .models)
            Spacer(minLength: 0)
            EngineBottle()
        }
        .padding(.bottom, 14)
        .frame(width: 92)
        .background(Theme.panel.opacity(0.78))
        .overlay(alignment: .trailing) { Theme.line.opacity(0.7).frame(width: 1) }
    }
}

private struct RailItem: View {
    let section: AppSection
    @Environment(StudioModel.self) private var studio
    @State private var isHovered = false

    var body: some View {
        let isSelected = studio.section == section, tincture = section.tincture(studio.workflow)
        Button { studio.section = section } label: {
            VStack(spacing: 5) {
                Image(systemName: section.symbol).font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(isSelected ? tincture.onFill : Theme.ink.opacity(0.8))
                    .frame(width: 52, height: 44)
                    .background {
                        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
                        if isSelected { shape.fill(tincture.fill).shadow(color: tincture.bottom.opacity(0.5), radius: 9, y: 4) } else { shape.fill(Theme.well.opacity(isHovered ? 1 : 0)) }
                    }
                    .overlay(alignment: .topTrailing) { badge }
                Text(section.title).font(.system(size: 11, weight: isSelected ? .bold : .medium)).foregroundStyle(isSelected ? Theme.ink : Theme.onRoom)
            }
            .frame(width: 76).padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(section == .audio ? "Audio, coming soon" : section.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var badge: some View {
        if section == .audio {
            Text("Soon").font(.system(size: 9, weight: .bold)).foregroundStyle(Tincture.lime.onFill)
                .padding(.horizontal, 5).padding(.vertical, 2).background(Tincture.lime.fill, in: .capsule).offset(x: 11, y: -5)
        } else if section == .models, !studio.isModelReady {
            Circle().fill(Tincture.amber.fill).frame(width: 11, height: 11).overlay { Circle().strokeBorder(Theme.panel, lineWidth: 2) }.offset(x: 1, y: -1).accessibilityLabel("Setup needed")
        } else if section == .image, studio.isRunning, studio.section != .image {
            ProgressView().controlSize(.mini).offset(x: 4, y: -4).accessibilityLabel("Generating")
        }
    }
}

/// Full while the model is in memory, empty when the memory is free.
private struct EngineBottle: View {
    @Environment(StudioModel.self) private var studio
    @State private var showsDetails = false

    var body: some View {
        let isLoaded = studio.engine.isRunning || studio.engine.state == .starting
        Button { showsDetails = true } label: {
            VStack(spacing: 5) {
                BottleView(level: isLoaded ? 1 : 0, isMoving: studio.isRunning).frame(height: 46)
                Text(!studio.isModelReady ? "No model" : isLoaded ? "Loaded" : "Unloaded").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.onRoom)
            }
            .frame(width: 76).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Model and memory")
        .accessibilityLabel("Model and memory: \(isLoaded ? "loaded" : "not loaded")")
        .popover(isPresented: $showsDetails, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 10) {
                Text(studio.model.name).font(.headline)
                EngineStatus()
                Text(isLoaded ? "Unloading gives the memory back. The next image takes a little longer to start." : "The model loads when you make an image, and unloads after \(studio.idleMinutes) min without work.")
                    .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(18).frame(width: 290, alignment: .leading)
        }
    }
}

// MARK: Header

private struct Header: View {
    @Environment(StudioModel.self) private var studio

    var body: some View {
        ZStack {
            WindowDragArea()
            HStack(spacing: 8) {
                if studio.section == .image { ModeSwitcher() } else { Text(studio.section == .models ? "Models & Engine" : studio.section.title).font(Theme.display(19)) }
                Spacer(minLength: 12)
                LockPill()
                Button("Unload Model / Free RAM", systemImage: "memorychip") { studio.unloadEngine() }
                    .buttonStyle(QuietButton(round: true)).disabled(!studio.engine.isRunning || studio.isRunning)
                    .help(studio.engine.isRunning ? "Unload the model and free its memory" : "No model is loaded")
                Button("Privacy & Engine Logs", systemImage: "list.bullet") { studio.showsLogs.toggle() }
                    .buttonStyle(QuietButton(round: true, isOn: studio.showsLogs)).help("Privacy & Engine Logs (⇧⌘L)")
                if studio.section == .image {
                    Button("Settings for this image", systemImage: "slider.horizontal.3") { studio.showsInspector.toggle() }
                        .buttonStyle(QuietButton(round: true, isOn: studio.showsInspector)).help("Image settings")
                }
            }
            .labelStyle(.iconOnly)
            .padding(.horizontal, 20)
        }
        .frame(height: 64)
    }
}

private struct ModeSwitcher: View {
    @Environment(StudioModel.self) private var studio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Workflow.allCases) { workflow in
                let isSelected = studio.workflow == workflow
                Button { withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { studio.open(workflow) } } label: {
                    HStack(spacing: 7) {
                        Image(systemName: workflow.symbol).font(.system(size: 12, weight: .bold))
                        Text(workflow.title).font(.system(size: 13, weight: .semibold)).fixedSize()
                    }
                    .foregroundStyle(isSelected ? workflow.tincture.onFill : Theme.ink.opacity(0.78))
                    .padding(.horizontal, 14).frame(height: 32)
                    .background {
                        if isSelected { Capsule().fill(workflow.tincture.fill).shadow(color: workflow.tincture.bottom.opacity(0.45), radius: 7, y: 3).matchedGeometryEffect(id: "selection", in: selection) }
                    }
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Theme.card, in: .capsule)
        .overlay { Capsule().strokeBorder(Theme.line) }
    }
}

private struct LockPill: View {
    @Environment(StudioModel.self) private var studio
    @State private var confirmsUnlock = false

    var body: some View {
        let isLocked = studio.isOfflineLocked
        Button { if isLocked { confirmsUnlock = true } else { studio.lockOffline() } } label: {
            HStack(spacing: 7) {
                Image(systemName: isLocked ? "lock.fill" : "arrow.down").font(.system(size: 11, weight: .bold)).contentTransition(.symbolEffect(.replace))
                Text(isLocked ? "Offline Locked" : "Downloads Enabled").fixedSize()
            }
            .foregroundStyle(isLocked ? Theme.safe : Theme.caution)
        }
        .buttonStyle(QuietButton())
        .help(isLocked ? "The app cannot use the internet. Click to allow model downloads." : "Model downloads are allowed. Click to lock.")
        .confirmationDialog("Allow model downloads?", isPresented: $confirmsUnlock) {
            Button("Enable Downloads") { studio.unlockDownloads() }
            Button("Stay Offline", role: .cancel) {}
        } message: {
            Text("The app will be able to contact huggingface.co and hf.co, and only when you start a download. Image generation never uses the internet.")
        }
    }
}
