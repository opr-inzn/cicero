import CiceroCore
import SwiftUI

struct DuplicatesSheet: View {
    let prompt: DuplicatePrompt
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [String: DuplicateChoice]

    init(prompt: DuplicatePrompt) {
        self.prompt = prompt
        _choices = State(initialValue: Dictionary(prompt.duplicates.map { ($0.id, $0.startingChoice(for: prompt.handling)) }, uniquingKeysWith: { first, _ in first }))
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(prompt.duplicates.count == 1 ? "\(prompt.duplicates[0].family) Is Already in Your Library" : "\(prompt.duplicates.count.plain) Families Are Already in Your Library")
                    .font(.title2.bold())
                    .lineLimit(1)
                Text(prompt.duplicates.count == 1
                    ? "Your library has this family from another file. Choose what to do with the one you added."
                    : "Your library has these families from other files. Choose what to do with each one you added.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(prompt.duplicates) { duplicate in
                        row(duplicate)
                        if duplicate.id != prompt.duplicates.last?.id { Divider().padding(.leading, 20) }
                    }
                }
            }
            Divider()
            if drives.changesTrash {
                Label(drives.notes(for: replaced.count).joined(separator: " "), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .top], 16)
            }
            HStack(spacing: 12) {
                if prompt.duplicates.count > 1 {
                    Menu("Choose for All") {
                        ForEach(DuplicateChoice.allCases, id: \.self) { choice in
                            Button(choice.title) {
                                for duplicate in prompt.duplicates where choice != .replace || duplicate.canReplace { choices[duplicate.id] = choice }
                            }
                        }
                    }
                    .fixedSize()
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Add") {
                    guard model.keepsLibrary(prompt.libraryRoot, for: prompt.destination, into: prompt.location) else {
                        dismiss()
                        return model.sharingChanged()
                    }
                    model.addFontFiles(prompt.paths, resolving: prompt.duplicates, choices: choices, method: prompt.method,
                                       into: prompt.location, then: prompt.then, approvedRoot: prompt.sharedRoot, destination: prompt.destination, drives: prompt.drives)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 720, height: min(540, 146 + prompt.duplicates.map(rowHeight).reduce(0, +)) + (prompt.drives.changesTrash ? 64 : 0))
    }

    private var replaced: Set<String> {
        prompt.replaced(Dictionary(prompt.duplicates.map { ($0.id, choices[$0.id] ?? $0.startingChoice(for: prompt.handling)) }, uniquingKeysWith: { first, _ in first }))
    }

    private var drives: TrashDrives { prompt.drives.limited(to: replaced) }

    private func row(_ duplicate: AddedDuplicate) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(duplicate.family).lineLimit(1).truncationMode(.middle)
                    Tag(text: duplicate.version.title, tint: duplicate.version == .newer ? .green : .secondary)
                }
                Text(detail(duplicate))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if let block = duplicate.replaceBlock {
                    Text(block.explanation)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if choices[duplicate.id] ?? duplicate.startingChoice(for: prompt.handling) == .replace, model.warnsBeforeReplacing(duplicate) {
                    Label(model.replaceWarning(duplicate), systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Picker("Choice", selection: Binding(get: { choices[duplicate.id] ?? duplicate.startingChoice(for: prompt.handling) }, set: { choices[duplicate.id] = $0 })) {
                ForEach(DuplicateChoice.allCases.filter { $0 != .replace || duplicate.canReplace }, id: \.self) { choice in
                    Text(choice == .replace && duplicate.replacements.count > 1 ? String(localized: "Replace Existing Copies") : choice.title).tag(choice)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func rowHeight(_ duplicate: AddedDuplicate) -> CGFloat {
        duplicate.replaceBlock != nil || model.warnsBeforeReplacing(duplicate) ? 73 : 54
    }

    private func detail(_ duplicate: AddedDuplicate) -> String {
        let styles = duplicate.styles.count == 1 ? String(localized: "1 style") : String(localized: "\(duplicate.styles.count.plain) styles")
        let places = duplicate.styles.map(place).uniqueNames
        let library = String(localized: "In your library: \(Self.versions(duplicate.libraryVersions)), \(places.joined(separator: "; "))")
        return [styles, library, String(localized: "Added: \(Self.versions(duplicate.addedVersions))")].joined(separator: " · ")
    }

    private static func versions(_ versions: [String]) -> String {
        versions.isEmpty ? String(localized: "no version") : versions.joined(separator: ", ")
    }

    private func place(_ style: LibraryFace) -> String {
        let path = style.face.path
        switch style.state {
        case .active(.macOS): return String(localized: "active, with macOS")
        case .active(.allUsers): return String(localized: "active for all users")
        case .active(.app): return String(localized: "active, with an app")
        case .active(.adobeFonts): return String(localized: "active from Adobe Fonts")
        case .appOnly(let app): return String(localized: "active in \(FaceState.appDescription(app))")
        default: break
        }
        let place = model.placeName(of: path)
        return style.state.isActive ? String(localized: "active \(place)") : String(localized: "inactive \(place)")
    }
}

extension DuplicateChoice {
    var title: String {
        switch self {
        case .skip: String(localized: "Skip")
        case .addCopy: String(localized: "Add as Copy")
        case .replace: String(localized: "Replace Existing")
        }
    }
}

private extension ReplaceBlock {
    var explanation: String {
        switch self {
        case .differentFiles: String(localized: "Can’t be replaced: your existing files and the added files organize the fonts differently.")
        case .unchangeable: String(localized: "Can’t be replaced: your existing copy is managed by macOS, another app or Adobe Fonts.")
        }
    }
}

private extension DuplicateVersion {
    var title: String {
        switch self {
        case .newer: String(localized: "Newer")
        case .older: String(localized: "Older")
        case .sameVersion: String(localized: "Same Version")
        case .sameFile: String(localized: "Same File")
        }
    }
}
