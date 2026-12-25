import StillroomCore
import SwiftUI

struct SettingsView: View {
    let launcher: Launcher
    @State private var choosesFolder = false
    @State private var confirmsSandbox = false

    var body: some View {
        if let studio = launcher.studio { form(studio) } else { Text("Open the vault first.").padding(40) }
    }

    private func form(_ studio: StudioModel) -> some View {
        @Bindable var studio = studio
        let isBusy = studio.isRunning || studio.downloads.activeModelID != nil
        return Form {
            Section("Privacy") {
                Toggle(isOn: $studio.stripsMetadata) {
                    Text("Strip metadata on export")
                    Text(studio.stripsMetadata ? "Saved and copied images contain no prompt, seed or file path." : "Saved and copied images contain the prompt, seed and settings.")
                }
                LabeledContent("Temporary files") { Button("Wipe Temp Files") { studio.wipeTemporaryFiles() }.disabled(isBusy) }
            }
            Section("Vault") {
                LabeledContent {
                    Button("Move…") { choosesFolder = true }.disabled(isBusy)
                } label: {
                    Text("Models, images and temporary files")
                    Text((studio.vault.root.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
            }
            Section("Developer") {
                Toggle(isOn: Binding(get: { studio.engine.sandboxEnabled }, set: { if $0 { studio.engine.sandboxEnabled = true } else { confirmsSandbox = true } })) {
                    Text("Run the engine in a sandbox")
                    Text("On at every launch. Changes apply at the next engine start.")
                }
            }
        }
        .formStyle(.grouped)
        .tint(Tincture.bottle.accent)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .fileImporter(isPresented: $choosesFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result { Task { await launcher.moveVault(into: folder) } }
        }
        .confirmationDialog("Turn off the engine sandbox?", isPresented: $confirmsSandbox) {
            Button("Turn Off", role: .destructive) { studio.engine.sandboxEnabled = false }
        } message: { Text("The engine could then read your files and use the network. Only do this to find a problem. It turns on again when you restart the app.") }
    }
}
