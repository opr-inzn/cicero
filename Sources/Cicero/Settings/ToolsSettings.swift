import AppKit
import SwiftUI

struct ToolsSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("mcp.copiesReadOnly") private var readOnly = false
    @State private var completion: TabCompletion.State?
    @State private var isTurningOnCompletion = false
    @State private var completionFailure: String?
    @State private var copied: AgentSetup?

    private var tool: CommandLineTool.State { .shared }

    var body: some View {
        Form {
            Section("CLI") {
                LabeledContent {
                    if tool.installed {
                        Button("Remove") { CommandLineTool.remove() }
                            .disabled(tool.isWorking)
                    } else {
                        Button("Install") { CommandLineTool.install(model: model) }
                            .disabled(tool.isWorking)
                    }
                } label: {
                    Text(tool.installed ? "The Cicero CLI is installed" : "Cicero CLI")
                    Text(tool.installed ? "In Terminal, type cicero --help." : "Find, check and change your fonts from Terminal and scripts.")
                }
                if tool.installed, let completion {
                    LabeledContent {
                        if completion.isOn {
                            Text("On")
                        } else if TabCompletion.hasLine(completion.file) {
                            Text("Off")
                        } else {
                            Button("Turn On") { turnOnCompletion(completion.file) }
                                .disabled(isTurningOnCompletion)
                        }
                    } label: {
                        Text("Tab completion in Terminal")
                        if !completion.isOn, !TabCompletion.hasLine(completion.file) {
                            Text("Cicero adds a line to \((completion.file.path as NSString).abbreviatingWithTildeInPath). It takes effect in new Terminal windows.")
                        }
                    }
                }
            }
            Section {
                ForEach(AgentSetup.allCases) { app in
                    LabeledContent {
                        Button(copied == app ? String(localized: "Copied") : app.copyTitle) { copy(app) }
                    } label: {
                        Text(app.name)
                        Text(app.explanation)
                    }
                }
                Toggle(isOn: $readOnly) {
                    Text("Only find and check")
                    Text("Agents get no tools that change your library. This applies to what you copy from now on, not to agents you already set up.")
                }
            } header: {
                Text("MCP")
                Text("AI agents can find, compare and organize your fonts with Cicero’s MCP server. It works without the CLI installed.")
            }
        }
        .formStyle(.grouped)
        .task(id: tool.installed) {
            completion = tool.installed ? await TabCompletion.state() : nil
        }
        .task(id: copied) {
            guard copied != nil, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            copied = nil
        }
        .onChange(of: readOnly) { copied = nil }
        .alert("Couldn’t Turn On Tab Completion", isPresented: Binding(get: { completionFailure != nil }, set: { if !$0 { completionFailure = nil } }),
               presenting: completionFailure) { _ in
            Button("OK", role: .cancel) {}
        } message: { place in
            Text("Add this line to \(place):\n\n\(TabCompletion.line)")
        }
    }

    private func turnOnCompletion(_ file: URL) {
        isTurningOnCompletion = true
        Task {
            let isOn = await TabCompletion.turnOn(file)
            completion = await TabCompletion.state()
            isTurningOnCompletion = false
            if !isOn { completionFailure = (file.path as NSString).abbreviatingWithTildeInPath }
        }
    }

    private func copy(_ app: AgentSetup) {
        guard let tool = CommandLineTool.tool else { return model.showToast(String(localized: "This build of Cicero doesn’t include the CLI")) }
        guard ApplicationsFolder.isInApplicationsFolder else { return ApplicationsFolder.offerToMove(forOpenAtLogin: false) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(app.text(tool: tool, readOnly: readOnly), forType: .string)
        copied = app
    }
}
