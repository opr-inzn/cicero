import CiceroCore
import SwiftUI

struct InstallSheet: View {
    let prompt: InstallPrompt
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var remember = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                Text(question).foregroundStyle(.secondary)
            }
            let one = prompt.files.count == 1
            HStack(spacing: 12) {
                if let location = prompt.location {
                    option(String(localized: "Copy Into “\(location.name)”"), icon: "doc.on.doc",
                           detail: Self.copyDetail(into: location, one: one)) { choose(.copy) }
                    if prompt.offersMove {
                        option(String(localized: "Move Into “\(location.name)”"), icon: "folder",
                               detail: Self.moveDetail(into: location, one: one)) { choose(.move) }
                    }
                } else if model.data.installsIntoFontLibrary {
                    option(String(localized: "Copy Into Cicero’s Library"), icon: "doc.on.doc",
                           detail: one ? String(localized: "Copies the file into Cicero’s Library and activates it. The original stays where it is.")
                               : String(localized: "Copies the files into Cicero’s Library and activates them. Originals stay where they are.")) { choose(.copy) }
                    if prompt.offersMove {
                        option(String(localized: "Move Into Cicero’s Library"), icon: "folder",
                               detail: one ? String(localized: "Moves the file into Cicero’s Library and activates it. The folder it was in stays.")
                                   : String(localized: "Moves the files into Cicero’s Library and activates them. The folders they were in stay.")) { choose(.move) }
                    }
                } else {
                    option(String(localized: "Copy Into Fonts Folder"), icon: "doc.on.doc",
                           detail: one ? String(localized: "Copies the file into your Fonts folder and activates it. The original stays where it is.")
                               : String(localized: "Copies the files into your Fonts folder and activates them. Originals stay where they are.")) { choose(.copy) }
                    if prompt.offersMove {
                        option(String(localized: "Move Into Fonts Folder"), icon: "folder",
                               detail: one ? String(localized: "Moves the file into your Fonts folder and activates it. The folder it was in stays.")
                                   : String(localized: "Moves the files into your Fonts folder and activates them. The folders they were in stay.")) { choose(.move) }
                    }
                }
                option(one ? String(localized: "Leave File Where It Is") : String(localized: "Leave Files Where They Are"), icon: "link",
                       detail: one ? String(localized: "Lists the file under Added Fonts, where it is, without activating it.")
                           : String(localized: "Lists the files under Added Fonts, where they are, without activating them.")) { choose(.inPlace) }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline) {
                Toggle("Remember this choice (you can change it later)", isOn: $remember)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
            }
        }
        .padding(20)
        .frame(width: prompt.offersMove ? 720 : 560)
    }

    private var question: String {
        let one = prompt.files.count == 1
        guard let location = prompt.location else {
            return one ? String(localized: "How should Cicero install this font file?") : String(localized: "How should Cicero install these font files?")
        }
        return one ? String(localized: "How should Cicero add this font file to “\(location.name)”?") : String(localized: "How should Cicero add these font files to “\(location.name)”?")
    }

    static func effect(of location: DropLocation, one: Bool) -> String {
        if location.isActive { return one ? String(localized: " and activates it") : String(localized: " and activates them") }
        guard let app = location.app else { return one ? String(localized: " without activating it") : String(localized: " without activating them") }
        if app == "Adobe" {
            return one ? String(localized: ", where Adobe apps use it") : String(localized: ", where Adobe apps use them")
        }
        return one ? String(localized: ", where \(app) uses it") : String(localized: ", where \(app) uses them")
    }

    private static func copyDetail(into location: DropLocation, one: Bool) -> String {
        let name = location.name
        if location.isActive {
            return one ? String(localized: "Copies the file into “\(name)” and activates it. The original stays where it is.")
                : String(localized: "Copies the files into “\(name)” and activates them. Originals stay where they are.")
        }
        guard let app = location.app else {
            return one ? String(localized: "Copies the file into “\(name)” without activating it. The original stays where it is.")
                : String(localized: "Copies the files into “\(name)” without activating them. Originals stay where they are.")
        }
        if app == "Adobe" {
            return one ? String(localized: "Copies the file into “\(name)”, where Adobe apps use it. The original stays where it is.")
                : String(localized: "Copies the files into “\(name)”, where Adobe apps use them. Originals stay where they are.")
        }
        return one ? String(localized: "Copies the file into “\(name)”, where \(app) uses it. The original stays where it is.")
            : String(localized: "Copies the files into “\(name)”, where \(app) uses them. Originals stay where they are.")
    }

    private static func moveDetail(into location: DropLocation, one: Bool) -> String {
        let name = location.name
        if location.isActive {
            return one ? String(localized: "Moves the file into “\(name)” and activates it. The folder it was in stays.")
                : String(localized: "Moves the files into “\(name)” and activates them. The folders they were in stay.")
        }
        guard let app = location.app else {
            return one ? String(localized: "Moves the file into “\(name)” without activating it. The folder it was in stays.")
                : String(localized: "Moves the files into “\(name)” without activating them. The folders they were in stay.")
        }
        if app == "Adobe" {
            return one ? String(localized: "Moves the file into “\(name)”, where Adobe apps use it. The folder it was in stays.")
                : String(localized: "Moves the files into “\(name)”, where Adobe apps use them. The folders they were in stay.")
        }
        return one ? String(localized: "Moves the file into “\(name)”, where \(app) uses it. The folder it was in stays.")
            : String(localized: "Moves the files into “\(name)”, where \(app) uses them. The folders they were in stay.")
    }

    private var title: String {
        prompt.files.count == 1 ? String(localized: "Add “\(URL(fileURLWithPath: prompt.files[0]).lastPathComponent)”") : String(localized: "Add \(prompt.files.count.plain) Font Files")
    }

    private func option(_ title: String, icon: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                    .frame(height: 36)
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity, alignment: .top)
            .padding(12)
        }
        .buttonStyle(OptionButtonStyle())
    }

    private func choose(_ method: InstallMethod) {
        if remember { model.data.installMethod = method }
        dismiss()
        prompt.add(model, method)
    }
}

private struct OptionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? AnyShapeStyle(.fill) : AnyShapeStyle(.fill.secondary), in: .rect(cornerRadius: 10))
            .contentShape(.rect(cornerRadius: 10))
    }
}

extension View {
    func confirmsManyActivations(when isActive: Bool = true) -> some View {
        modifier(ManyActivationConfirmation(isActive: isActive))
    }
}

private struct ManyActivationConfirmation: ViewModifier {
    let isActive: Bool
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let shownID = model.manyActivationPrompt?.id
        // On a view of its own, so the window's other alerts don't get the switch.
        content.background {
            Color.clear
                .alert(
                    model.manyActivationPrompt.map { String(localized: "Activate \($0.families.plain) Families?") } ?? "",
                    isPresented: Binding(get: { isActive && model.manyActivationPrompt != nil }, set: { if !$0 { model.dismissManyActivationPrompt(shownID) } }),
                    presenting: model.manyActivationPrompt
                ) { prompt in
                    Button(prompt.temporarily ? "Activate Temporarily" : "Activate") { model.confirm(prompt) }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text("Apps load every active font as they open, so activating this many at once can slow them down.")
                }
                .dialogSuppressionToggle("Don’t ask again", isSuppressed: Binding(
                    get: { !model.data.asksBeforeActivatingMany },
                    set: { model.data.asksBeforeActivatingMany = !$0 }
                ))
        }
    }
}
