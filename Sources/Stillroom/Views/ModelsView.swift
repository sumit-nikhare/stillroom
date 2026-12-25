import StillroomCore
import SwiftUI
import UniformTypeIdentifiers

struct ModelsView: View {
    @Environment(StudioModel.self) private var studio
    @State private var choosesFiles = false
    @State private var verifies = true
    @State private var isTargeted = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(studio.catalog.models) { ModelCard(model: $0).environment(\.tincture, $0.isDefault ? .amber : .iris) }
                importPanel
                // Equal columns that share the height of the taller one.
                Grid(horizontalSpacing: 16) { GridRow { networkPanel; enginePanel } }
                Panel(title: "Disk") { DiskUsage() }
            }
            .frame(maxWidth: 860)
            .padding(.horizontal, 24).padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .fileImporter(isPresented: $choosesFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            if case .success(let files) = result { Task { await studio.importModels(files, verify: verifies) } }
        }
    }

    private var importPanel: some View {
        HStack(spacing: 18) {
            Image(systemName: "externaldrive.fill.badge.plus").font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.muted)
            VStack(alignment: .leading, spacing: 4) {
                Text("Import without internet").font(.system(size: 15, weight: .bold))
                Text("Drop model files here. Works with Offline Lock on. Keep the original file names.").foregroundStyle(Theme.onRoom).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Toggle("Verify checksums", isOn: $verifies).toggleStyle(.checkbox).help("Compares each file with its SHA-256 hash").fixedSize()
            Button("Choose Files…") { choosesFiles = true }.buttonStyle(QuietButton()).fixedSize().disabled(studio.downloads.activeModelID != nil)
        }
        .padding(18)
        .background(isTargeted ? Theme.well : Theme.card.opacity(0.6), in: .rect(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(isTargeted ? Tincture.bottle.accent : Theme.muted.opacity(0.6), style: StrokeStyle(lineWidth: isTargeted ? 3 : 1.5, dash: [7, 6])) }
        .dropDestination(for: URL.self) { files, _ in
            Task { await studio.importModels(files.filter(\.isFileURL), verify: verifies) }
            return true
        } isTargeted: { isTargeted = $0 }
    }

    private var networkPanel: some View {
        @Bindable var downloads = studio.downloads
        return Panel(title: "Network") {
            SettingToggle(title: "Offline Lock", detail: "While this is on, the app cannot open any internet connection.",
                          isOn: Binding(get: { studio.isOfflineLocked }, set: { $0 ? studio.lockOffline() : studio.unlockDownloads() }))
            SettingToggle(title: "Lock again after downloads", detail: "Goes back offline as soon as a download ends.", isOn: $downloads.autoRelock)
            Spacer(minLength: 0)
        }
    }

    private var enginePanel: some View {
        @Bindable var studio = studio
        return Panel(title: "Engine") {
            SettingToggle(title: "Low Memory Mode", detail: "For 16 GB Macs. Loads each part of the model only when it is needed.", isOn: $studio.lowMemory)
            Picker("Unload when idle for", selection: $studio.idleMinutes) { ForEach([1, 5, 10, 30, 60], id: \.self) { Text("\($0) min").tag($0) } }
            EngineStatus().font(.callout).foregroundStyle(Theme.muted)
            Spacer(minLength: 0)
        }
    }
}

struct SettingToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.small)
    }
}

/// One model. Its bottle fills while it downloads and is full once it is installed.
private struct ModelCard: View {
    let model: ModelCatalog.Model
    @Environment(StudioModel.self) private var studio
    @Environment(\.tincture) private var tincture
    @State private var confirmsDownload = false
    @State private var confirmsRemoval = false
    @State private var showsFiles = false

    private var downloads: ModelDownloadManager { studio.downloads }
    private var isAccepted: Bool { studio.acceptedLicenses.contains(model.license.id) }
    private var isActive: Bool { downloads.activeModelID == model.id }
    private var hasPartial: Bool { model.components.contains { if case .paused = downloads.states[$0.id] { true } else { false } } }
    private var missingBytes: Int64 { model.components.filter { !isInstalled($0) }.reduce(0) { $0 + $1.bytes } }

    private func isInstalled(_ component: ModelCatalog.Component) -> Bool { if case .installed = downloads.states[component.id] { true } else { false } }

    var body: some View {
        let progress = studio.progress(of: model)
        HStack(spacing: 0) {
            ZStack {
                // Dark behind the glass in both appearances, so the liquid is what glows.
                tincture.bottom.overlay(.black.opacity(0.62))
                RadialGradient(colors: [tincture.glow.opacity(0.6), tincture.glow.opacity(0)], center: UnitPoint(x: 0.5, y: 0.55), startRadius: 0, endRadius: 130)
                BottleView(level: progress.fraction, isMoving: isActive).padding(.vertical, 22).frame(maxHeight: 210).environment(\.colorScheme, .dark)
            }
            .frame(width: 164)
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(model.name.replacingOccurrences(of: " (4-bit)", with: "")).font(Theme.display(19)).lineLimit(2)
                    Spacer(minLength: 0)
                    actions
                }
                Text(model.summary).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                WrappingRow(spacing: 6) {
                    if model.isDefault { Tag(text: "Recommended", symbol: "star.fill", color: tincture.accent) }
                    Tag(text: model.totalBytes.formatted(.byteCount(style: .file)), symbol: "arrow.down")
                    Tag(text: "\(model.parameters.steps) steps")
                    if model.license.commercialUse { Tag(text: "Commercial use allowed", symbol: "checkmark", color: Theme.safe) } else { Tag(text: "Research and evaluation only", symbol: "graduationcap.fill", color: Theme.caution) }
                }
                if isActive || hasPartial { self.progress }
                if let text = model.license.acceptanceText { license(text) }
                files
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .clipShape(.rect(cornerRadius: 24, style: .continuous))
        .cardSurface(radius: 24)
        .tint(tincture.accent)
        .confirmationDialog("Download \(missingBytes.formatted(.byteCount(style: .file)))?", isPresented: $confirmsDownload) {
            Button("Enable Downloads and Start") { studio.unlockDownloads(); studio.download(model) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Offline Lock will be turned off for huggingface.co and hf.co only.\(downloads.autoRelock ? " It turns on again when the download ends." : "")")
        }
        .confirmationDialog("Remove \(model.name)?", isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive) { studio.remove(model) }
        } message: { Text("Files that another installed model uses are kept. You can download or import the model again.") }
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.snappy(duration: 0.2)) { showsFiles.toggle() } } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(showsFiles ? 90 : 0))
                    Text("Files").fontWeight(.semibold)
                    filesSummary.font(.callout)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityValue(showsFiles ? "expanded" : "collapsed")
            if showsFiles { ForEach(model.components) { ComponentRow(component: $0, state: downloads.states[$0.id] ?? .notInstalled) } }
        }
    }

    private var progress: some View {
        let all = studio.progress(of: model)
        let verifying = model.components.contains { if case .verifying = downloads.states[$0.id] { true } else { false } }
        return VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: all.fraction)
            HStack {
                Text("\(all.received.formatted(.byteCount(style: .file))) of \(all.total.formatted(.byteCount(style: .file)))")
                Spacer()
                Text(!isActive ? "Paused" : verifying ? "Verifying" : all.rateText)
            }
            .font(.callout).foregroundStyle(Theme.muted).monospacedDigit()
        }
    }

    @ViewBuilder private var filesSummary: some View {
        let states = model.components.map { downloads.states[$0.id] ?? .notInstalled }
        let installed = states.filter { if case .installed = $0 { true } else { false } }.count
        if let failure = states.compactMap({ if case .failed(let message) = $0 { message } else { nil } }).first {
            Text(failure).foregroundStyle(Theme.danger).lineLimit(2).multilineTextAlignment(.trailing)
        } else if states.allSatisfy({ $0 == .installed(verified: true) }) {
            Label("All verified", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.safe)
        } else if installed == states.count {
            Label("Installed, not verified", systemImage: "questionmark.circle").foregroundStyle(Theme.caution)
        } else {
            Text("\(installed) of \(states.count) installed").foregroundStyle(Theme.muted).monospacedDigit()
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            if isActive {
                Button("Pause") { downloads.pause() }
                Button("Cancel") { studio.cancelDownload(model) }
            } else if downloads.isInstalled(model) {
                Button("Remove…") { confirmsRemoval = true }.disabled(studio.isRunning || downloads.activeModelID != nil)
                if studio.modelID == model.id && isAccepted { Tag(text: "In use", symbol: "checkmark", color: Theme.safe) } else { Button("Use") { studio.modelID = model.id }.buttonStyle(FilledButton()).disabled(!isAccepted) }
            } else {
                if hasPartial { Button("Discard") { studio.cancelDownload(model) }.help("Delete the unfinished files") }
                Button(hasPartial ? "Resume" : "Download") { if studio.isOfflineLocked { confirmsDownload = true } else { studio.download(model) } }
                    .buttonStyle(FilledButton()).disabled(!isAccepted || downloads.activeModelID != nil).help(isAccepted ? "" : "Accept the license first")
            }
        }
        .buttonStyle(QuietButton())
        .fixedSize()
    }

    @ViewBuilder private func license(_ text: String) -> some View {
        if isAccepted {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.safe)
                Text("License accepted")
                WebLink(title: "View") { open() }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: Binding(get: { false }, set: { if $0 { studio.accept(model.license) } })) { Text(text).fixedSize(horizontal: false, vertical: true) }.toggleStyle(.checkbox)
                WebLink(title: "Read the license") { open() }.padding(.leading, 20)
            }
            .padding(13).frame(maxWidth: .infinity, alignment: .leading).background(Theme.well, in: .rect(cornerRadius: 14, style: .continuous))
        }
    }

    private func open() { NSWorkspace.shared.open(model.license.url) }
}

private struct ComponentRow: View {
    let component: ModelCatalog.Component
    let state: ModelDownloadManager.State

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(component.label)
                    Text(component.filename).font(.caption.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                status.font(.callout).monospacedDigit()
            }
            switch state {
            case .downloading(let progress): ProgressView(value: progress.fraction)
            case .verifying(let fraction): ProgressView(value: fraction)
            default: EmptyView()
            }
            if let note = component.note { Text(note).font(.caption).foregroundStyle(Theme.muted) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var status: some View {
        switch state {
        case .notInstalled: Text(component.bytes.formatted(.byteCount(style: .file))).foregroundStyle(Theme.muted)
        case .waiting: Text("Waiting").foregroundStyle(Theme.muted)
        case .downloading(let progress): Text("\(Int(progress.fraction * 100))%").foregroundStyle(Theme.muted)
        case .paused(let received): Text("Paused at \(Int(100 * Double(received) / Double(component.bytes)))%").foregroundStyle(Theme.caution)
        case .verifying(let fraction): Text("Verifying \(Int(fraction * 100))%").foregroundStyle(Theme.muted)
        case .installed(true): Label("Verified", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.safe)
        case .installed(false): Label("Installed, not verified", systemImage: "questionmark.circle").foregroundStyle(Theme.caution)
        case .failed(let message): Text(message).foregroundStyle(Theme.danger).multilineTextAlignment(.trailing)
        }
    }
}

extension DownloadProgress {
    /// "45 MB/s, 3 min left"
    var rateText: String {
        var parts: [String] = []
        if let bytesPerSecond { parts.append("\(Int64(bytesPerSecond).formatted(.byteCount(style: .file)))/s") }
        if let left = secondsLeft, left.isFinite {
            parts.append("\(Duration.seconds(left).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1, fractionalPart: .hide))) left")
        }
        return parts.isEmpty ? "Starting" : parts.joined(separator: ", ")
    }
}

struct EngineStatus: View {
    @Environment(StudioModel.self) private var studio

    var body: some View {
        switch studio.engine.state {
        case .stopped: Text("Not loaded")
        case .starting: Text("Starting…")
        case .running(let port):
            HStack {
                Text("Running on 127.0.0.1:\(String(port)), sandbox \(studio.engine.isSandboxed ? "on" : "off")").monospacedDigit()
                Button("Unload") { studio.unloadEngine() }.buttonStyle(QuietButton()).disabled(studio.isRunning)
            }
        case .failed(let message): Text(message).foregroundStyle(Theme.danger)
        }
    }
}

private struct DiskUsage: View {
    @Environment(StudioModel.self) private var studio
    @State private var usage: (models: Int64, images: Int64, free: Int64)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let usage {
                let total = Double(max(1, usage.models + usage.images + usage.free))
                GeometryReader { area in
                    HStack(spacing: 1) {
                        Rectangle().fill(Tincture.amber.fill).frame(width: area.size.width * Double(usage.models) / total)
                        Rectangle().fill(Tincture.rose.fill).frame(width: area.size.width * Double(usage.images) / total)
                        Rectangle().fill(Theme.well)
                    }
                }
                .frame(height: 14).clipShape(.capsule).accessibilityHidden(true)
                HStack(spacing: 16) {
                    legend(Tincture.amber.bottom, "Models", usage.models)
                    legend(Tincture.rose.top, "Images", usage.images)
                    legend(Theme.line, "Free", usage.free)
                }
                .font(.callout)
            }
            Text(studio.vault.root.path(percentEncoded: false)).font(.caption).foregroundStyle(Theme.muted).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
        }
        .task(id: studio.downloads.activeModelID) {
            let vault = studio.vault
            usage = await Task.detached { (vault.diskUsage(of: vault.models), vault.diskUsage(of: vault.outputs), (try? vault.freeSpace()) ?? 0) }.value
        }
    }

    private func legend(_ color: some ShapeStyle, _ name: String, _ bytes: Int64) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text("\(name) \(bytes.formatted(.byteCount(style: .file)))").monospacedDigit()
        }
    }
}
