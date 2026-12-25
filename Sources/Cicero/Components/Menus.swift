import AppKit
import CiceroCore
import SwiftUI

struct ActivationTitles {
    let app: String?
    let activate: String
    let deactivate: String
    let activateInAppOnly: String?

    init(_ families: [Family], canActivateMore: Bool = true, temporarily: Bool = false) {
        let apps = Set(families.compactMap(\.app))
        app = families.allSatisfy { $0.app != nil } && apps.count == 1 ? apps.first : nil
        let temporary = !temporarily && families.allSatisfy { $0.temporaryScope != nil }
        let partial = canActivateMore && families.contains { $0.hasActive && ($0.temporaryScope == nil || temporarily && $0.temporaryScope == .untilQuit) }
        activate = temporary ? String(localized: "Activate Permanently") : app != nil ? String(localized: "Activate in All Apps")
            : partial ? String(localized: "Activate Remaining Styles") : String(localized: "Activate")
        deactivate = app.map { app in
            families.contains(where: \.hasActive) ? String(localized: "Deactivate in All Apps")
                : app == "Adobe" ? String(localized: "Deactivate in Adobe Apps") : String(localized: "Deactivate in \(app)")
        } ?? String(localized: "Deactivate")
        activateInAppOnly = app.map { $0 == "Adobe" ? String(localized: "Activate in Adobe Apps Only") : String(localized: "Activate in \($0) Only") }
    }
}

struct FamilyMenu: View {
    let families: [Family]
    let model: AppModel
    var inShownLocation: Bool? = nil
    var article: WikipediaArticle? = nil
    @Environment(\.openWindow) private var openWindow
    @Environment(\.toolboxWatcher) private var toolboxWatcher

    var body: some View {
        if families.count > 1 {
            Text("\(families.count.plain) Families")
        } else if let note {
            Text(note)
        }

        let places: Set<SidebarItem>? = inShownLocation == false ? [] : nil
        let online = model.hasOnlineOnlyStyles(families, in: places)
        let temporarily = model.data.activatesTemporarily
        let canActivate = online || families.contains(where: \.hasActivatable)
        let canActivateTemporarily = online || families.contains(where: \.hasTemporarilyActivatable)
        let titles = ActivationTitles(families, canActivateMore: temporarily ? canActivateTemporarily : canActivate, temporarily: temporarily)
        let app = titles.app
        if online || !families.allSatisfy({ $0.faces.allSatisfy { $0.state.source == .macOS || $0.isAdobeFonts } }) {
            Button(titles.activate, systemImage: temporarily ? "clock" : "checkmark.seal") { model.activateByDefault(families, inShownLocation: inShownLocation) }
                .disabled(temporarily ? !canActivateTemporarily : !canActivate)
            if let title = titles.activateInAppOnly {
                Button(title, systemImage: "circle.lefthalf.filled") { model.useInAppOnly(families, in: places) }
                    .disabled(!online && !families.contains(where: { $0.position != .app }))
            }
            if temporarily {
                Button(app != nil ? "Activate Permanently in All Apps" : "Activate Permanently", systemImage: "checkmark.seal") {
                    model.activateOtherWay(families, inShownLocation: inShownLocation)
                }
                .disabled(!canActivate)
            } else {
                Button(app != nil ? "Activate Temporarily in All Apps" : "Activate Temporarily", systemImage: "clock") {
                    model.activateOtherWay(families, inShownLocation: inShownLocation)
                }
                .disabled(!canActivateTemporarily)
            }
            Button(titles.deactivate, systemImage: "xmark.seal") { model.deactivate(families, inShownLocation: inShownLocation) }
                .disabled(!families.contains(where: \.hasDeactivatable))
        }
        if families.contains(where: { $0.faces.contains(where: \.isAdobeFonts) }) {
            if families.count == 1, let page = CreativeCloud.page(for: families[0]) {
                Button("Manage in Adobe Fonts", systemImage: "arrow.up.forward.square") { NSWorkspace.shared.open(page) }
            } else {
                Button("Manage in Creative Cloud", systemImage: "arrow.up.forward.app") { CreativeCloud.open() }
            }
        }
        if families.count == 1 {
            CopySourcesMenu(styles: families[0].faces, model: model)
        }

        Divider()

        OrganizingMenus(families: families, model: model)

        Divider()

        if families.count == 1 {
            let style = model.shownStyle(of: families[0])
            Button("Show Similar Fonts", systemImage: "sparkle.magnifyingglass") { model.showSimilar(to: families[0], style: style) }
                .disabled(!model.canShowSimilar(families[0], style: style))
        }
        if families.count > 1 {
            Button("Compare", systemImage: "rectangle.split.1x2") {
                model.compare(families)
                (toolboxWatcher?.openWindow ?? openWindow)(id: WindowID.compare)
            }
        } else {
            Button("Add to Compare", systemImage: "rectangle.split.1x2") {
                _ = model.addToCompare(families.map(\.id))
                (toolboxWatcher?.openWindow ?? openWindow)(id: WindowID.compare)
            }
        }

        Divider()

        let hasFile = online || families.contains { $0.faces.contains { !$0.isMissingFile } }
        Button("Reveal in Finder", systemImage: "finder") { model.reveal(families, in: places) }
            .disabled(!hasFile)
        FontMoveCommands(model: model, faces: families.flatMap(\.faces))
        Button("Export Fonts", systemImage: "square.and.arrow.up") { model.afterDownloadingOnlineStyles(of: families, in: places, to: .export) { model.exportFonts($0, named: nil) } }
            .disabled(!hasFile)

        if let article {
            Divider()
            Section("Preview Text") {
                Button("Open “\(article.title)” on Wikipedia", systemImage: "safari") { NSWorkspace.shared.open(article.url) }
            }
        }

        Divider()

        if model.canRemoveFromLibrary(families) {
            Button("Remove from Library", systemImage: "minus.circle") { model.removeFromLibrary(families) }
        }
        Button(String(localized: "Move to Trash"), systemImage: "trash") { model.requestTrash(families, in: places) }
            .disabled(!hasFile)
    }

    private var note: String? {
        if families.first?.isAdobeFonts == true, families.first?.state == .active { return String(localized: "From Adobe Fonts") }
        return switch families.first?.state {
        case .appOnly(let app): String(localized: "Available in \(FaceState.appDescription(app)) only")
        case .system: String(localized: "Installed with macOS")
        default: nil
        }
    }
}

struct OrganizingMenus: View {
    let families: [Family]
    let model: AppModel

    var body: some View {
        Menu {
            FolderMembershipMenuItems(parentID: nil, model: model) { setID in
                Binding(
                    get: { families.allSatisfy { model.isMember($0, of: setID) } },
                    set: { model.setMembership($0, for: families, in: setID) }
                )
            }
            if !model.data.sets.isEmpty { Divider() }
            Button("New Folder from Selection", systemImage: "folder.badge.plus") {
                model.prompt(String(localized: "New Folder"), confirm: String(localized: "Create")) { model.addSet(named: $0, with: families) }
            }
        } label: {
            Label("Add to Folder", systemImage: SidebarSection.sets.icon)
        }
        Menu { TagMenuItems(families: families, model: model) } label: { Label("Tags", systemImage: SidebarSection.tags.icon) }
        Menu { RatingMenuItems(families: families, model: model) } label: { Label("Rating", systemImage: "star") }
        Menu { ClassificationMenuItems(families: families, model: model) } label: {
            Label("Classification", systemImage: SidebarSection.classifications.icon)
        }
    }
}

private struct FolderMembershipMenuItems: View {
    let parentID: UUID?
    let model: AppModel
    let isMember: (UUID) -> Binding<Bool>

    var body: some View {
        ForEach(model.orderedSetRows(parentID: parentID), id: \.set.id) { entry in
            if entry.children.isEmpty {
                Toggle(entry.set.name, isOn: isMember(entry.set.id))
            } else {
                Menu(entry.set.name) {
                    Toggle(entry.set.name, isOn: isMember(entry.set.id))
                    Divider()
                    FolderMembershipMenuItems(parentID: entry.set.id, model: model, isMember: isMember)
                }
            }
        }
    }
}

struct StyleMenu: View {
    let styles: [(family: Family, face: LibraryFace)]
    let model: AppModel

    init(family: Family, face: LibraryFace, model: AppModel) {
        self.init(family: family, faces: [face], model: model)
    }

    init(family: Family, faces: [LibraryFace], model: AppModel) {
        self.init(styles: faces.map { (family, $0) }, model: model)
    }

    init(styles: [(family: Family, face: LibraryFace)], model: AppModel) {
        self.styles = styles
        self.model = model
    }

    var body: some View {
        let faces = styles.map(\.face)
        let one = styles.count == 1 ? styles[0] : nil
        let families = styles.reduce(into: [Family]()) { list, style in
            if !list.contains(where: { $0.id == style.family.id }) { list.append(style.family) }
        }
        let family = families.count == 1 ? families[0] : nil
        let names = faces.map(\.face.postScriptName)
        let present = styles.filter { !$0.face.isMissingFile }
        let title = one.map { "\($0.family.name) \($0.face.face.styleName)" } ?? family?.name
        if let one { Text(one.face.state.label) } else { Text("\(styles.count.plain) Styles") }
        if !faces.allSatisfy({ $0.state.source == .macOS || $0.isAdobeFonts }) {
            let temporarily = model.data.activatesTemporarily
            let activationTitle = title ?? String(localized: "\(styles.count.plain) Styles")
            Button(one == nil ? "Activate Styles" : "Activate Style", systemImage: temporarily ? "clock" : "checkmark.seal") {
                model.activateByDefault(faces, title: activationTitle, inShownLocation: !model.shownPlaces.isEmpty)
            }
            .disabled(!faces.contains { temporarily ? $0.canActivateTemporarily : $0.canActivate })
            if temporarily {
                Button(one == nil ? "Activate Styles Permanently" : "Activate Style Permanently", systemImage: "checkmark.seal") {
                    model.activateOtherWay(faces, title: activationTitle, inShownLocation: !model.shownPlaces.isEmpty)
                }
                .disabled(!faces.contains(where: \.canActivate))
            } else {
                Button(one == nil ? "Activate Styles Temporarily" : "Activate Style Temporarily", systemImage: "clock") {
                    model.activateOtherWay(faces, title: activationTitle, inShownLocation: !model.shownPlaces.isEmpty)
                }
                .disabled(!faces.contains(where: \.canActivateTemporarily))
            }
            Button(one == nil ? "Deactivate Styles" : "Deactivate Style", systemImage: "xmark.seal") {
                model.deactivate(faces.filter(\.canDeactivate), inShownLocation: !model.shownPlaces.isEmpty)
            }
            .disabled(!faces.contains(where: \.canDeactivate))
        }
        CopySourcesMenu(styles: faces, model: model)
        Divider()
        Menu {
            FolderMembershipMenuItems(parentID: nil, model: model) { setID in
                Binding(
                    get: { styles.allSatisfy { model.isMember($0.face, of: $0.family, in: setID) } },
                    set: { member in styles.forEach { model.setMembership(member, for: $0.face, of: $0.family, in: setID) } }
                )
            }
            if !model.data.sets.isEmpty { Divider() }
            Button("New Folder from Selection", systemImage: "folder.badge.plus") {
                let byFamily = Dictionary(grouping: styles, by: \.family.id).mapValues { $0.map(\.face.face.postScriptName) }
                model.prompt(String(localized: "New Folder"), confirm: String(localized: "Create")) { model.addSet(named: $0, styles: byFamily) }
            }
        } label: {
            Label(one == nil ? "Add Styles to Folder" : "Add Style to Folder", systemImage: SidebarSection.sets.icon)
        }
        Divider()
        if let one {
            Button("Show Similar Fonts", systemImage: "sparkle.magnifyingglass") { model.showSimilar(to: one.family, style: one.face) }
                .disabled(!model.canShowSimilar(one.family, style: one.face))
            Divider()
        }
        Button("Reveal in Finder", systemImage: "finder") { model.reveal(paths: present.map(\.face.face.path)) }
            .disabled(present.isEmpty)
        FontMoveCommands(model: model, faces: present.map(\.face))
        Button(one == nil ? "Export Styles" : "Export Style", systemImage: "square.and.arrow.up") {
            let chosen = Set(styles.map { SelectedStyle(familyID: $0.family.id, faceID: $0.face.id) })
            model.exportFonts(families, named: title, including: { chosen.contains(SelectedStyle(familyID: $0.id, faceID: $1.id)) })
        }
        .disabled(present.isEmpty)
        Button(one == nil ? "Copy PostScript Names" : "Copy PostScript Name", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(names.joined(separator: "\n"), forType: .string)
        }
        Divider()
        if let family {
            Section(family.name) {
                OrganizingMenus(families: [family], model: model)
            }
            Divider()
        }
        Button(one == nil ? "Move Styles to Trash" : "Move Style to Trash", systemImage: "trash") {
            model.requestTrash(styles: styles)
        }
        .disabled(present.isEmpty)
    }
}

struct CopySourcesMenu: View {
    let styles: [LibraryFace]
    let model: AppModel

    var body: some View {
        let sources = model.copySources(of: styles)
        if sources.count > 1 {
            Menu {
                ForEach(sources) { source in
                    Toggle(label(source), isOn: Binding(
                        get: { source.isInUse },
                        set: { _ in model.useCopies(from: source) }
                    ))
                }
            } label: {
                Label("Use Copy from", systemImage: "square.stack.3d.up")
            }
        }
    }

    private func label(_ source: CopySource) -> String {
        var details: [String] = []
        if let version = source.version { details.append(String(localized: "version \(version)")) }
        if styles.count > 1 && source.choices.count < styles.count {
            details.append(source.choices.count == 1 ? String(localized: "1 style") : String(localized: "\(source.choices.count) styles"))
        }
        return details.isEmpty ? source.name : "\(source.name) (\(details.joined(separator: ", ")))"
    }
}

struct RatingMenuItems: View {
    let families: [Family]
    let model: AppModel

    var body: some View {
        Toggle("No Rating", isOn: Binding(
            get: { families.allSatisfy { model.rating(of: $0) == nil } },
            set: { if $0 { model.setRating(nil, for: families) } }
        ))
        Divider()
        ForEach([5, 4, 3, 2, 1], id: \.self) { stars in
            Toggle(Rating.stars(stars), isOn: Binding(
                get: { families.allSatisfy { model.rating(of: $0) == stars } },
                set: { model.setRating($0 ? stars : nil, for: families) }
            ))
        }
    }
}

enum Rating {
    static func stars(_ count: Int) -> String { String(repeating: "★", count: count) }

    static func description(_ count: Int) -> String { count == 1 ? String(localized: "1 star") : String(localized: "\(count) stars") }
}

struct RatingStars: View {
    let rating: Int?

    var body: some View {
        if let rating {
            Text(Rating.stars(rating))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }
}

struct NoteMark: View {
    let note: String?

    var body: some View {
        if let note {
            Image(systemName: "note.text")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(note)
        }
    }
}

struct ClassificationMenuItems: View {
    let families: [Family]
    let model: AppModel

    var body: some View {
        let overrides = model.data.classificationOverrides
        let automatic = families.allSatisfy { overrides[$0.id] == nil }
        let suggested = families.count == 1 ? model.suggestedClassification(of: families[0]) : nil
        Toggle(suggested.map { String(localized: "Automatic (\(Classification.localizedName(model.name(of: $0))))") } ?? String(localized: "Automatic"), isOn: Binding(
            get: { automatic },
            set: { if $0 { model.setClassification(nil, for: families) } }
        ))
        Divider()
        ForEach(model.classificationNames, id: \.self) { name in
            Toggle(Classification.localizedName(name), isOn: Binding(
                get: { families.allSatisfy { overrides[$0.id] == name } },
                set: { if $0 { model.setClassification(name, for: families) } }
            ))
        }
        Divider()
        Button("New Classification", systemImage: "plus") { model.newClassification(for: families) }
    }
}

struct FontMoveCommands: View {
    let model: AppModel
    let faces: [LibraryFace]

    var body: some View {
        if model.data.fontLibrary != nil, !faces.isEmpty {
            let paths = Set(faces.map(\.face.path))
            let incomplete = faces.contains { model.library.onlineOnlyFamilies[$0.face.familyName]?.isEmpty == false }
            let local = paths.allSatisfy { $0.hasPrefix(model.locations.userFonts.path + "/") }
            if (local || paths.allSatisfy(model.engine.isInFontLibrary)) && paths.isDisjoint(with: model.data.records.temporary.keys) && !faces.contains(where: \.isMissingFile) {
                Button(local ? String(localized: "Move to Cicero’s Library…") : String(localized: "Move to Fonts Folder…"), systemImage: "folder") {
                    let names = Set(faces.map(\.face.familyName))
                    let name = names.count == 1 ? names.first : paths.first.map { URL(fileURLWithPath: $0).lastPathComponent }
                    let title = paths.count == 1 ? String(localized: "“\(name ?? "")”") : String(localized: "\(paths.count.plain) fonts")
                    model.requestTransfer(paths, title: title, intoLibrary: local)
                }
                .disabled(incomplete || model.job != nil || model.syncBusy || model.isWorking || !model.syncReady)
            }
        }
    }
}
