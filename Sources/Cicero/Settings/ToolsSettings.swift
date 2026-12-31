import AppKit
import CiceroCommands
import SwiftUI

struct ToolsSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AgentAccess.defaultsKey) private var allowsAgents = true
    @State private var showChecking = false
    @State private var completion: TabCompletion.State?
    @State private var isTurningOnCompletion = false
    @State private var completionFailure: (place: String, hasLine: Bool)?
    @State private var hasCopiedPrompt = false
    @State private var copiedState: Task<Void, Never>?

    private var tool: CommandLineTool.State { .shared }

    var body: some View {
        Form {
            Section("MCP") {
                Toggle(isOn: $allowsAgents) {
                    Text("Allow AI agents to use Cicero")
                    HStack(spacing: 5) {
                        Circle()
                            .fill(status.color)
                            .frame(width: 8, height: 8)
                        Text(status.text)
                    }
                    .opacity(allowsAgents && tool.serverStarts == nil && !showChecking ? 0 : 1)
                }
                if allowsAgents, tool.serverStarts != false {
                    LabeledContent {
                        Button(action: copyPrompt) {
                            ZStack {
                                Text("Copy Prompt").opacity(copiedState == nil ? 1 : 0)
                                HStack(spacing: 5) {
                                    Image(systemName: "checkmark")
                                    Text("Copied")
                                }
                                .opacity(copiedState == nil ? 0 : 1)
                            }
                        }
                    } label: {
                        Text("Add Cicero to your agent app")
                        if hasCopiedPrompt {
                            Text("Paste the prompt in a chat with your agent.")
                        } else {
                            Text("[How it works ↗](https://github.com/opr-inzn/cicero/blob/main/help/command-line.md#use-it-in-claude-and-codex)")
                        }
                    }
                }
            }
            Section("CLI") {
                LabeledContent {
                    if tool.installed {
                        Button("Remove") { CommandLineTool.remove() }
                            .disabled(tool.isWorking)
                    } else {
                        Button(tool.isFromOtherCopy ? "Use This Copy" : "Install") { CommandLineTool.install(model: model) }
                            .disabled(tool.isWorking)
                    }
                } label: {
                    Text("Cicero in Terminal")
                    Text(tool.installed ? "Installed. Type cicero --help to start." : tool.isFromOtherCopy ? "Installed from another copy of Cicero" : "Not installed")
                }
                if tool.installed, let completion, !completion.isOn, !TabCompletion.hasLine(completion.file) {
                    LabeledContent {
                        Button("Turn On") { turnOnCompletion(completion.file) }
                            .disabled(isTurningOnCompletion)
                    } label: {
                        Text("Tab completion")
                        Text("Adds a line to \((completion.file.path as NSString).abbreviatingWithTildeInPath).")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if tool.serverStarts != true { tool.checkServer() }
        }
        .task(id: tool.serverStarts) {
            showChecking = false
            guard tool.serverStarts == nil else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            showChecking = true
        }
        .task(id: tool.installed) {
            completion = tool.installed ? await TabCompletion.state() : nil
        }
        .alert(completionFailure?.hasLine == true ? "Tab Completion May Not Work Yet" : "Couldn’t Turn On Tab Completion", isPresented: Binding(get: { completionFailure != nil }, set: { if !$0 { completionFailure = nil } }),
               presenting: completionFailure) { _ in
            Button("OK", role: .cancel) {}
        } message: { failure in
            Text(failure.hasLine
                ? "Cicero added its line to \(failure.place). If Tab doesn’t complete cicero commands in a new Terminal window, move this line nearer to the top of the file:\n\n\(TabCompletion.line)"
                : "Add this line to \(failure.place):\n\n\(TabCompletion.line)")
        }
    }

    private var status: (color: Color, text: String) {
        if !allowsAgents { return (.gray, String(localized: "Off")) }
        switch tool.serverStarts {
        case nil: return (.gray, String(localized: "Checking"))
        case true?: return (.green, String(localized: "Ready"))
        case false?: return (.red, String(localized: "Couldn’t start. Reinstall Cicero."))
        }
    }

    private func turnOnCompletion(_ file: URL) {
        isTurningOnCompletion = true
        Task {
            let isOn = await TabCompletion.turnOn(file)
            completion = await TabCompletion.state()
            isTurningOnCompletion = false
            if !isOn { completionFailure = ((file.path as NSString).abbreviatingWithTildeInPath, TabCompletion.hasLine(file)) }
        }
    }

    private func copyPrompt() {
        guard let tool = CommandLineTool.tool else { return }
        guard ApplicationsFolder.isInApplicationsFolder else { return ApplicationsFolder.offerToMove(forOpenAtLogin: false, forAgentSetup: true) }
        GlyphsSection.copy(AgentSetup.prompt(tool: tool))
        hasCopiedPrompt = true
        copiedState?.cancel()
        copiedState = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copiedState = nil
        }
    }
}
