import StillroomCore
import SwiftUI

@main
struct StillroomApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window(AppIdentity.name, id: "main") {
            LaunchView(launcher: delegate.launcher)
                .frame(minWidth: 980, minHeight: 640)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands { StudioCommands(launcher: delegate.launcher) }

        Settings { SettingsView(launcher: delegate.launcher) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let launcher = Launcher()

    func applicationWillTerminate(_ notification: Notification) { launcher.studio?.shutDown() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Opens the vault, and keeps the app usable when that fails, for example because the
/// external disk with the vault is not connected.
@MainActor @Observable
final class Launcher {
    private(set) var studio: StudioModel?
    private(set) var problem: String?

    /// `Contents/Resources` in the app, or `App/Resources` when started with `swift run`.
    static var resources: URL {
        let bundled = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        #if DEBUG
        // Not in release builds, which would then contain the path of the build machine.
        if !FileManager.default.fileExists(atPath: bundled.appending(path: "models.json").path) {
            return URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "App/Resources")
        }
        #endif
        return bundled
    }

    init() { open() }
    init(studio: StudioModel) { self.studio = studio }

    func open() {
        do {
            studio = try StudioModel(resources: Self.resources, vault: StorageVault.open())
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    func useDefaultVault() {
        StorageVault.forgetLocation()
        open()
    }

    /// Moves the vault and starts over with the new place.
    func moveVault(into folder: URL) async {
        guard let studio, !studio.isRunning, studio.downloads.activeModelID == nil else { return }
        await studio.engine.stop()
        do {
            _ = try studio.vault.move(into: folder)
            self.studio = nil
            open()
        } catch { studio.alert = error.localizedDescription }
    }
}

struct LaunchView: View {
    let launcher: Launcher

    var body: some View {
        if let studio = launcher.studio {
            RootView().environment(studio)
        } else {
            VStack(spacing: 14) {
                BottleView(level: 0).frame(height: 140)
                Text("The vault could not be opened").font(Theme.display(26))
                Text(launcher.problem ?? "").font(.title3).foregroundStyle(Theme.onRoom).multilineTextAlignment(.center).frame(maxWidth: 460)
                HStack {
                    Button("Use the Default Vault") { launcher.useDefaultVault() }.buttonStyle(QuietButton())
                    Button("Try Again") { launcher.open() }.buttonStyle(FilledButton())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { RoomLight(tincture: .bottle) }
        }
    }
}

struct StudioCommands: Commands {
    let launcher: Launcher
    private var studio: StudioModel? { launcher.studio }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .help) {}
        CommandMenu("Image") {
            Button("Generate") { if let studio { studio.generate(studio.workflow) } }
                .keyboardShortcut(.return)
                .disabled(studio.map { $0.section != .image || $0.isRunning || $0.missingInput($0.workflow) != nil } ?? true)
            Button("Cancel Generation") { studio?.cancel() }
                .keyboardShortcut(".")
                .disabled(studio?.isRunning != true)
            Divider()
            Button("Unload Model") { studio?.unloadEngine() }
                .disabled(studio?.engine.isRunning != true || studio?.isRunning == true)
        }
        CommandGroup(before: .sidebar) {
            ForEach(Array(Workflow.allCases.enumerated()), id: \.element) { index, workflow in
                Button(workflow.title) { studio?.open(workflow) }.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            Divider()
            ForEach(Array([AppSection.audio, .history, .models].enumerated()), id: \.element) { index, section in
                Button(section.title) { studio?.section = section }.keyboardShortcut(KeyEquivalent(Character("\(index + 5)")))
            }
            Divider()
            Button(studio?.showsLogs == true ? "Hide Privacy & Engine Logs" : "Show Privacy & Engine Logs") { studio?.showsLogs.toggle() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Divider()
        }
    }
}
