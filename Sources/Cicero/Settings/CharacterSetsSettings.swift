import CiceroCore
import SwiftUI

struct CharacterSetsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var editing: CustomCharacterSet?
    @State private var deleting: [CustomCharacterSet] = []

    var body: some View {
        Form {
            custom
            ForEach(model.characterSetCatalog.groups) { group in
                Section {
                    ForEach(group.sets) { row($0) }
                } header: {
                    Text(group.name)
                } footer: {
                    Group {
                        if let url = URL(string: group.url) {
                            Link(group.credit + " ↗", destination: url)
                        } else {
                            Text(group.credit)
                        }
                    }
                    .formFooter()
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { CharacterSetEditor(original: $0) }
        .confirmsCoverageSetDeletion($deleting)
    }

    private func row(_ set: CharacterSetDefinition) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Toggle(isOn: visibility(set.id)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(set.name)
                    if !set.summary.isEmpty {
                        Text(Bundle.main.localizedString(forKey: "characterSet.\(set.id)", value: set.summary, table: nil)).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.checkbox)
            Spacer()
            Text(count(set.scalars.count))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private var custom: some View {
        Section {
            ForEach(model.data.customCharacterSets) { set in
                HStack(alignment: .firstTextBaseline) {
                    Toggle(set.name, isOn: visibility(set.setID))
                        .toggleStyle(.checkbox)
                    Spacer()
                    Text(count(CharacterSetCatalog.parse(set.characters).count))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Button("Edit") { editing = set }
                }
                .contextMenu {
                    Button("Edit Coverage Set", systemImage: "pencil") { editing = set }
                    Divider()
                    Button("Delete Coverage Set", systemImage: "trash") { deleting = [set] }
                }
            }
            if model.data.customCharacterSets.isEmpty {
                Text("Create a set from the characters you need, like a client’s name or a language’s alphabet.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text("Your Coverage Sets")
                Spacer()
                ListEditButton(String(localized: "New Coverage Set"), systemImage: "plus") { editing = CustomCharacterSet(name: "", characters: "") }
                    .help("Create a coverage set")
            }
        }
    }

    private func count(_ characters: Int) -> String {
        characters == 1 ? String(localized: "1 character") : String(localized: "\(characters.plain) characters")
    }

    private func visibility(_ setID: String) -> Binding<Bool> {
        let key = "charset.\(setID)"
        return Binding(get: { model.isVisible(key) }, set: { model.setVisible(key, $0) })
    }
}
