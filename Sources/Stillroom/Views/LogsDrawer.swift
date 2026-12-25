import StillroomCore
import SwiftUI

struct LogsDrawer: View {
    @Environment(StudioModel.self) private var studio
    @State private var source: AuditEntry.Source?

    private var entries: [AuditEntry] { source == nil ? studio.logEntries : studio.logEntries.filter { $0.source == source } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(studio.isOfflineLocked ? "OFFLINE LOCKED" : studio.downloads.activeModelID != nil ? "ALLOWLISTED DOWNLOAD ACTIVE" : "DOWNLOADS ENABLED, IDLE")
                    .font(.callout.weight(.semibold)).foregroundStyle(studio.isOfflineLocked ? Theme.safe : Theme.caution).lineLimit(1).layoutPriority(1)
                EngineSummary().font(.callout).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                // A pop-up menu when there is no room for all four choices.
                ViewThatFits(in: .horizontal) {
                    filter.pickerStyle(.segmented).fixedSize()
                    filter.pickerStyle(.menu).fixedSize()
                }
                Button("Clear") { studio.clearLogs() }.fixedSize()
                Button("Close logs", systemImage: "xmark") { studio.showsLogs = false }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            Theme.line.frame(height: 1)
            if entries.isEmpty {
                Text(source == .network ? "No network requests" : "Nothing logged yet").foregroundStyle(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) { ForEach(entries) { LogLine(entry: $0) } }
                        .padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
                .textSelection(.enabled)
            }
        }
        .background(Theme.panel)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    private var filter: some View {
        Picker("Show", selection: $source) {
            Text("All").tag(AuditEntry.Source?.none)
            Text("Network").tag(AuditEntry.Source?.some(.network))
            Text("Engine").tag(AuditEntry.Source?.some(.engine))
            Text("Vault").tag(AuditEntry.Source?.some(.vault))
        }
        .labelsHidden()
    }
}

private struct EngineSummary: View {
    @Environment(StudioModel.self) private var studio

    var body: some View {
        switch studio.engine.state {
        case .running(let port): Text("Engine on 127.0.0.1:\(String(port)), sandbox \(studio.engine.isSandboxed ? "on" : "OFF")").monospacedDigit()
        case .starting: Text("Engine starting")
        default: Text("Engine not running")
        }
    }
}

private struct LogLine: View {
    let entry: AuditEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(entry.date, format: .dateTime.hour().minute().second()).foregroundStyle(Theme.muted)
            Text(entry.source.rawValue).foregroundStyle(Theme.muted).frame(width: 58, alignment: .leading)
            Text(entry.level.rawValue).foregroundStyle(color).frame(width: 58, alignment: .leading)
            Text(entry.message)
        }
        .font(.caption.monospaced())
    }

    private var color: Color {
        switch entry.level {
        case .info: Theme.muted
        case .allowed: Theme.safe
        case .blocked: Theme.danger
        case .warning: Theme.caution
        }
    }
}
