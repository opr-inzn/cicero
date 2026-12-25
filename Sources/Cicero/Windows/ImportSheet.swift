import CiceroCore
import SwiftUI

struct ImportSheet: View {
    @State private var prompt: ImportPrompt
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choices: ImportChoices
    @State private var stage: ImportStage?
    @State private var task: Task<Void, Never>?
    @State private var summary: ImportSummary?
    @State private var appIsOpen = false
    @State private var isRereading = false
    @State private var rereading: Task<Void, Never>?
    @State private var copies: Copies?
    @State private var candidates: [(path: String, source: String)] = []
    @State private var isLooking = true
    @State private var onlineOnly: Set<String> = []
    @State private var estimate = CopyTimeEstimate(intoFontsFolder: true)
    @State private var choseFontLibrary = false
    @State private var contentHeight: CGFloat?
    @State private var headerHeight: CGFloat = 0

    init(prompt: ImportPrompt) {
        _prompt = State(initialValue: prompt)
        _choices = State(initialValue: ImportChoices(for: prompt.library))
    }

    private var library: ImportedLibrary { prompt.library }
    private var appName: String { prompt.source.appName }

    var body: some View {
        VStack(spacing: 0) {
            if let summary {
                result(summary)
            } else {
                header
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) { sections }
                        .padding(.vertical, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .frame(height: contentHeight.map { min($0, max(0, 640 - headerHeight - 70)) })
                .disabled(stage != nil)
                Divider()
                footer
            }
        }
        .frame(width: 600)
        .interactiveDismissDisabled(stage != nil)
        .onAppear { appIsOpen = isAppRunning }
        .onDisappear { rereading?.cancel() }
        .onChange(of: prompt.id) {
            copies = nil
            candidates = []
            onlineOnly = []
        }
        .task(id: "\(prompt.id) \(model.data.installsIntoFontLibrary)") { await findCopies() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { note in
            if isOtherApp(note), stage == nil, summary == nil { appIsOpen = isAppRunning }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { note in
            guard isOtherApp(note), stage == nil, summary == nil else { return }
            appIsOpen = isAppRunning
            if !appIsOpen { reread() }
        }
    }

    // MARK: Waiting for the other app

    private var waitsForBundleID: String? {
        prompt.waitsForQuit && prompt.source == .fontBase ? FontBaseImport.bundleIdentifier : nil
    }

    private var isAppRunning: Bool {
        guard let bundleID = waitsForBundleID else { return false }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private func isOtherApp(_ note: Notification) -> Bool {
        guard let bundleID = waitsForBundleID else { return false }
        return (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == bundleID
    }

    private var isWaiting: Bool { appIsOpen || isRereading }

    private func reread() {
        isRereading = true
        rereading?.cancel()
        rereading = Task {
            let fresh = await model.reread(prompt)
            guard !Task.isCancelled else { return }
            isRereading = false
            guard let fresh else {
                model.showToast(String(localized: "Couldn’t read FontBase’s library again. Try importing it again"))
                dismiss()
                return
            }
            let before = prompt.library
            let defaults = ImportChoices(for: fresh.library)
            let oldSets = Set(before.sets.map(\.id))
            choices.sets = choices.sets.intersection(fresh.library.sets.map(\.id)).union(defaults.sets.subtracting(oldSets))
            if before.active.isEmpty { choices.activate = defaults.activate }
            prompt = fresh
        }
    }

    private var quitBanner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text("Quit \(appName) to import").bold()
                Text("\(appName) saves its library as it quits. Cicero reads it again then, and you can import.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Quit \(appName)") {
                guard let bundleID = waitsForBundleID else { return }
                for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) { app.terminate() }
            }
        }
        .padding(12)
        .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Choosing

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Import from \(appName)").font(.title2.bold())
            HStack(spacing: 6) {
                Text(prompt.origin).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Button("Choose Another") { model.chooseImportFile(for: prompt.source) }
                    .buttonStyle(.link)
                    .disabled(stage != nil)
            }
            if appIsOpen { quitBanner.padding(.top, 10) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }

    private var fontFolderTitle: String {
        prompt.source == .fontBase ? String(localized: "FontBase’s folder") : String(localized: "Font Library")
    }

    @ViewBuilder
    private var sections: some View {
        if library.fontFolder != nil || !library.otherFiles.isEmpty {
            section(String(localized: "Fonts")) {
                Text(copies != nil && toCopy.isEmpty ? "They’re in your library already. \(appName)’s own files stay where they are."
                    : model.data.installsIntoFontLibrary ? "They’re copied into Cicero’s Library. \(appName)’s own files stay where they are."
                    : "They’re copied into your Fonts folder. \(appName)’s own files stay where they are.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 2)
                if stage == nil, copies != nil, case let online = picked.intersection(onlineOnly).count, online > 0 {
                    Text(online == 1 ? "1 file is online only. Cicero downloads it first, so these numbers can change."
                        : "\(online.plain) files are online only. Cicero downloads them first, so these numbers can change.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 2)
                }
                if stage == nil, copies != nil, case let count = copyingCount,
                   FontLibraryOffer.isShown(count: count, chose: choseFontLibrary, installsIntoFontLibrary: model.data.installsIntoFontLibrary) {
                    FontLibraryOffer(count: count, chose: $choseFontLibrary)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 4)
                }
                if let folder = library.fontFolder {
                    checkbox(fontFolderTitle, detail: fontLibraryDetail(folder), isOn: $choices.fontFolder)
                }
                if !library.otherFiles.isEmpty {
                    checkbox(String(localized: "Fonts in other folders"), detail: otherFilesDetail, isOn: $choices.otherFiles)
                }
            }
        }
        let plain = library.sets.filter { !$0.isApplicationSet && !$0.isFolder }
        if !plain.isEmpty {
            section(prompt.source == .fontExplorer ? String(localized: "Sets") : String(localized: "Collections"), selecting: plain.map(\.id), in: \.sets) {
                ForEach(plain) { set in checkbox(set.path ?? set.name, detail: detail(set), isOn: member(set.id, of: \.sets)) }
            }
        }
        let applicationSets = library.sets.filter { $0.isApplicationSet && !$0.isFolder }
        if !applicationSets.isEmpty {
            section(String(localized: "Application Sets"), selecting: applicationSets.map(\.id), in: \.sets) {
                ForEach(applicationSets) { set in checkbox(set.path ?? set.name, detail: detail(set), isOn: member(set.id, of: \.sets)) }
            }
        }
        if !library.smartSets.isEmpty {
            section(String(localized: "Smart Sets"), selecting: library.smartSets.filter(\.unsupported.isEmpty).map(\.id), in: \.smartSets) {
                ForEach(library.smartSets) { smart in
                    if smart.unsupported.isEmpty {
                        checkbox(smart.path ?? smart.name, detail: rulesDetail(smart), isOn: member(smart.id, of: \.smartSets))
                    } else {
                        checkbox(smart.path ?? smart.name, detail: String(localized: "Cicero has no rule for \(smart.unsupported.listed())."),
                                 isOn: .constant(false))
                            .disabled(true)
                    }
                }
            }
        }
        if !library.tags.isEmpty || !library.classifications.isEmpty || !library.ratings.isEmpty || !library.comments.isEmpty
            || !library.history.isEmpty || !library.active.isEmpty || (!library.leftoverCopies.isEmpty && !isWaiting) {
            section(prompt.source == .fontBase ? String(localized: "Tags and Activations") : String(localized: "Tags, Classifications, Ratings and Activations")) {
                if !library.tags.isEmpty, prompt.source == .fontBase {
                    checkbox(String(localized: "Tags"), detail: String(localized: "\(library.tags.map(\.name).listed()), given to each family whose styles have the tag."),
                             isOn: $choices.tags)
                } else if !library.tags.isEmpty {
                    checkbox(String(localized: "Labels as tags"), detail: String(localized: "\(library.tags.map(\.name).listed()), given to each family whose styles have the label."),
                             isOn: $choices.tags)
                }
                if !library.classifications.isEmpty {
                    checkbox(String(localized: "Classifications"), detail: classificationsDetail, isOn: $choices.classifications)
                }
                if !library.ratings.isEmpty {
                    checkbox(String(localized: "Ratings"), detail: library.ratings.count == 1
                        ? String(localized: "1 rated style. A family gets its best style’s stars, unless it has a rating already.")
                        : String(localized: "\(library.ratings.count.plain) rated styles. A family gets its best style’s stars, unless it has a rating already."),
                             isOn: $choices.ratings)
                }
                if !library.comments.isEmpty {
                    checkbox(String(localized: "Comments as notes"), detail: library.comments.count == 1
                        ? String(localized: "1 comment, each in its family’s note, unless the family has a note already.")
                        : String(localized: "\(library.comments.count.plain) comments, each in its family’s note, unless the family has a note already."),
                             isOn: $choices.comments)
                }
                if !library.history.isEmpty {
                    checkbox(String(localized: "Activation history"), detail: String(localized: "How often each family was activated, and when it was last activated. Smart folders can use this."),
                             isOn: $choices.history)
                }
                if !library.active.isEmpty {
                    checkbox(String(localized: "Activate previously active fonts"), detail: activateDetail, isOn: $choices.activate)
                }
                if !library.leftoverCopies.isEmpty, !isWaiting {
                    let folder = commonFolder(library.leftoverCopies)
                    checkbox(String(localized: "Remove \(appName)’s copies"), detail: library.leftoverCopies.count == 1
                        ? String(localized: "Moves 1 copy left in \(folder) to the Trash so those fonts aren’t active twice.")
                        : String(localized: "Moves \(library.leftoverCopies.count.plain) copies left in \(folder) to the Trash so those fonts aren’t active twice."),
                             isOn: $choices.removeCopies)
                }
            }
        }
        if !library.notes.isEmpty {
            section(String(localized: "Not Imported")) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(library.notes, id: \.self) { note in
                        Label { Text(note.prefix(1).uppercased() + note.dropFirst()).fixedSize(horizontal: false, vertical: true) }
                            icon: { Image(systemName: "circle.fill").font(.system(size: 5)) }
                            .labelStyle(BulletLabelStyle())
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.top, 2)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let stage {
                ImportProgress(stage: stage, starting: String(localized: "Importing…"), estimate: estimate, stacked: false)
            } else if isRereading {
                ProgressView().controlSize(.small)
                Text("Reading \(appName)’s library…").font(.callout).foregroundStyle(.secondary)
            } else if isLooking, library.fontFolder != nil || !library.otherFiles.isEmpty {
                ProgressView().controlSize(.small)
                Text("Checking for fonts already in your library…").font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Your current setup is saved first, in ~/Library/Application Support/Cicero/Backups.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            // While fonts are copied, the task closes the sheet once it has stopped: closing it discards the unzipped backup, which a copy may still be reading.
            Button("Cancel", role: .cancel) {
                if let task { stage = .stopping; task.cancel() } else { dismiss() }
            }
            .disabled(stage.map { !$0.canStop } ?? false)
            Button("Import") { start() }
                .keyboardShortcut(.defaultAction)
                .disabled(stage != nil || !hasChoice || isWaiting || (isLooking && (library.fontFolder != nil || !library.otherFiles.isEmpty)))
        }
        .padding(16)
    }

    private func start() {
        stage = .starting
        let choices = choices
        estimate = CopyTimeEstimate(intoFontsFolder: !model.data.installsIntoFontLibrary)
        task = Task {
            let result = await model.performImport(prompt, choices: choices) { stage in
                let now = ProcessInfo.processInfo.systemUptime
                Task { @MainActor in
                    guard self.summary == nil else { return }
                    guard self.stage != .stopping else { return }
                    if case .copying(let done, _) = stage { self.estimate.note(done: done, at: now) }
                    self.stage = stage
                }
            }
            task = nil
            guard let result else { return dismiss() }
            summary = result
        }
    }

    // MARK: Rows

    private func section<Content: View>(_ title: String, selecting ids: [String] = [], in keyPath: WritableKeyPath<ImportChoices, Set<String>>? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let keyPath, ids.count > 1 {
                    let all = ids.allSatisfy(choices[keyPath: keyPath].contains)
                    Button(all ? "Deselect All" : "Select All") {
                        if all { choices[keyPath: keyPath].subtract(ids) } else { choices[keyPath: keyPath].formUnion(ids) }
                    }
                    .buttonStyle(.link)
                    .font(.callout)
                }
            }
            .padding(.horizontal, 20)
            content()
        }
    }

    private func checkbox(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .truncationMode(.middle)
            }
        }
        .toggleStyle(.checkbox)
        .padding(.horizontal, 20)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func member(_ id: String, of keyPath: WritableKeyPath<ImportChoices, Set<String>>) -> Binding<Bool> {
        Binding(
            get: { choices[keyPath: keyPath].contains(id) },
            set: { isOn in
                if isOn { choices[keyPath: keyPath].insert(id) } else { choices[keyPath: keyPath].remove(id) }
            }
        )
    }

    private var hasChoice: Bool {
        (choices.fontFolder && library.fontFolder != nil) || (choices.otherFiles && !library.otherFiles.isEmpty)
            || !choices.sets.isEmpty || !choices.smartSets.isEmpty
            || (choices.tags && !library.tags.isEmpty) || (choices.classifications && !library.classifications.isEmpty)
            || (choices.ratings && !library.ratings.isEmpty) || (choices.comments && !library.comments.isEmpty)
            || (choices.history && !library.history.isEmpty) || (choices.activate && !library.active.isEmpty)
            || (choices.removeCopies && !library.leftoverCopies.isEmpty && !isWaiting)
    }

    private var activateDetail: String {
        let count = library.active.count
        var sentences = [copies != nil && toCopy.isEmpty
            ? count == 1 ? String(localized: "1 style, activated.") : String(localized: "\(count.plain) styles, activated.")
            : count == 1 ? String(localized: "1 style, activated once they’re copied.") : String(localized: "\(count.plain) styles, activated once they’re copied.")]
        if model.data.installsIntoFontLibrary { sentences.append(String(localized: "Microsoft Office can’t use fonts in Cicero’s Library.")) }
        if !prompt.waitsForQuit { sentences.append(String(localized: "Quit \(appName) first so they aren’t active twice.")) }
        return sentences.joined(separator: " ")
    }

    private var picked: Set<String> {
        let all = Set(candidates.map(\.path))
        var picked = Set<String>()
        if choices.fontFolder, let folder = library.fontFolder { picked.formUnion(all.filter { $0.hasPrefix(folder + "/") }) }
        if choices.otherFiles { picked.formUnion(library.otherFiles.filter(all.contains)) }
        return picked
    }

    private var copyingCount: Int {
        let picked = picked
        let copies = self.copies ?? Copies()
        let copied = picked.filter { !copies.inAlready.contains($0) && copies.sameAs[$0] == nil }
        let standingIn = Set(picked.compactMap { copies.sameAs[$0] }.filter { !picked.contains($0) })
        return copied.count + standingIn.count
    }

    private var classificationsDetail: String {
        let own = Array(Set(library.classifications.filter { $0.builtIn == nil }.map(\.name))).sorted()
        let count = library.classifications.count
        let first = count == 1
            ? String(localized: "1 classified style. A family goes in the classification most of its styles have, unless you’ve chosen one for it.")
            : String(localized: "\(count.plain) classified styles. A family goes in the classification most of its styles have, unless you’ve chosen one for it.")
        return own.isEmpty ? first : first + " " + String(localized: "Your own, \(own.map { String(localized: "“\($0)”") }.listed()), come along.")
    }

    private func commonFolder(_ paths: [String]) -> String {
        let folders = paths.map { ($0 as NSString).deletingLastPathComponent }
        return ((folders.first ?? "") as NSString).abbreviatingWithTildeInPath
    }

    private var toCopy: Set<String> {
        let copies = self.copies ?? Copies()
        return Set(candidates.map(\.path)).subtracting(copies.inAlready).subtracting(copies.sameAs.keys)
    }

    private struct Copies {
        var inAlready: Set<String> = []
        var sameAs: [String: String] = [:]
    }

    private func findCopies() async {
        isLooking = true
        let engine = model.importEngine
        let library = library
        let baseData = model.data
        let locations = model.locations
        var all = choices
        all.fontFolder = true
        all.otherFiles = true
        let work = Task.detached(priority: .userInitiated) {
            var data = baseData
            let files = LibraryImport.fontFiles(library, choices: all, data: &data, locations: locations)
            let sources = Set(Reachability.onlineOnly(among: files.map(\.source)).paths)
            let online = Set(files.filter { sources.contains($0.source) }.map(\.path))
            let plan = engine.copyPlan(files.map(\.source))
            return (files: files, plan: plan, online: online)
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        let files = result.files, plan = result.plan
        candidates = files
        onlineOnly = result.online
        let paths = Dictionary(files.map { ($0.source, $0.path) }, uniquingKeysWith: { first, _ in first })
        copies = Copies(inAlready: Set(files.filter { plan.inAlready[$0.source] != nil }.map(\.path)),
                        sameAs: Dictionary(files.compactMap { file in plan.sameAs[file.source].flatMap { paths[$0] }.map { (file.path, $0) } },
                                           uniquingKeysWith: { first, _ in first }))
        isLooking = false
    }

    private func fileCount(total: Int, fromBackup: Bool, copying: Int, same: Int) -> String {
        if copies != nil, copying + same == 0, total > 0 {
            return fromBackup
                ? total == 1 ? String(localized: "1 font file from the backup, in your library already") : String(localized: "\(total.plain) font files from the backup, in your library already")
                : total == 1 ? String(localized: "1 font file, in your library already") : String(localized: "\(total.plain) font files, in your library already")
        }
        let files = fromBackup
            ? total == 1 ? String(localized: "1 font file from the backup") : String(localized: "\(total.plain) font files from the backup")
            : total == 1 ? String(localized: "1 font file") : String(localized: "\(total.plain) font files")
        guard copies != nil else { return files }
        let inAlready = total - copying - same
        var parts: [String] = []
        if inAlready > 0 { parts.append(String(localized: "\(inAlready.plain) in your library already")) }
        if same > 0 { parts.append(same == 1 ? String(localized: "1 duplicate") : String(localized: "\(same.plain) duplicates")) }
        return parts.isEmpty ? files : files + ", " + parts.listed()
    }

    private func fontLibraryDetail(_ folder: String) -> String {
        let place = (folder as NSString).abbreviatingWithTildeInPath
        let copying = toCopy.count { $0.hasPrefix(folder + "/") }
        let same = (copies?.sameAs.keys).map { $0.count { $0.hasPrefix(folder + "/") } } ?? 0
        if let bundled = library.bundledFonts {
            return "\(place) (\(fileCount(total: bundled.files.count, fromBackup: true, copying: copying, same: same)))"
        }
        return "\(place) (\(fileCount(total: library.fontFolderCount, fromBackup: false, copying: copying, same: same)))"
    }

    private var otherFilesDetail: String {
        let folders = Dictionary(grouping: library.otherFiles) { ($0 as NSString).deletingLastPathComponent }
            .sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }
            .map { ($0.key as NSString).abbreviatingWithTildeInPath }
        let named = folders.count > 3 ? folders.prefix(2) + [String(localized: "\((folders.count - 2).plain) other folders")] : folders
        let copying = library.otherFiles.count(where: toCopy.contains)
        let same = library.otherFiles.count { copies?.sameAs[$0] != nil }
        return "\(named.listed()) (\(fileCount(total: library.otherFiles.count, fromBackup: false, copying: copying, same: same)))"
    }

    private func detail(_ set: ImportedSet) -> String {
        var parts: [String] = []
        if !set.families.isEmpty { parts.append(set.families.count == 1 ? String(localized: "1 family") : String(localized: "\(set.families.count.plain) families")) }
        if !set.fonts.isEmpty { parts.append(set.fonts.count == 1 ? String(localized: "1 style") : String(localized: "\(set.fonts.count.plain) styles")) }
        let contents = parts.isEmpty ? String(localized: "Empty") : parts.listed()
        guard !set.apps.isEmpty else { return contents }
        let apps = set.apps.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        return String(localized: "For \(apps.listed()) · \(contents)")
    }

    private func rulesDetail(_ smart: ImportedSmartSet) -> String {
        switch smart.rules.count {
        case 0: String(localized: "No rules")
        case 1: String(localized: "1 rule")
        default: smart.matchAll ? String(localized: "\(smart.rules.count.plain) rules, all of them") : String(localized: "\(smart.rules.count.plain) rules, any of them")
        }
    }

    // MARK: Done

    private func result(_ summary: ImportSummary) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Imported from \(appName)").font(.title2.bold())
            VStack(alignment: .leading, spacing: 8) {
                ForEach(resultLines(summary), id: \.self) { line in
                    Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "circle.fill").font(.system(size: 5)) }
                        .labelStyle(BulletLabelStyle())
                }
            }
            Text("Your setup from before is in ~/Library/Application Support/Cicero/Backups.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resultLines(_ summary: ImportSummary) -> [String] {
        var lines: [String] = []
        let explorer = prompt.source == .fontExplorer
        var made: [String] = []
        if summary.sets > 0 {
            let n = summary.sets
            made.append(explorer
                ? n == 1 ? String(localized: "1 set as a folder") : String(localized: "\(n.plain) sets as folders")
                : n == 1 ? String(localized: "1 collection as a folder") : String(localized: "\(n.plain) collections as folders"))
        }
        if summary.applicationSets > 0 {
            let n = summary.applicationSets
            made.append(n == 1 ? String(localized: "1 application set as an app folder") : String(localized: "\(n.plain) application sets as app folders"))
        }
        if summary.smartSets > 0 {
            let n = summary.smartSets
            made.append(n == 1 ? String(localized: "1 smart set as a smart folder") : String(localized: "\(n.plain) smart sets as smart folders"))
        }
        if summary.tags > 0 {
            let n = summary.tags
            made.append(explorer
                ? n == 1 ? String(localized: "1 label as a tag") : String(localized: "\(n.plain) labels as tags")
                : n == 1 ? String(localized: "1 tag") : String(localized: "\(n.plain) tags"))
        }
        if !made.isEmpty { lines.append(made.listed() + ".") }
        if summary.fonts > 0 {
            let library = model.data.installsIntoFontLibrary
            let one = summary.fonts == 1
            lines.append(library
                ? one ? String(localized: "1 font file copied into Cicero’s Library.") : String(localized: "\(summary.fonts.plain) font files copied into Cicero’s Library.")
                : one ? String(localized: "1 font file copied into your Fonts folder.") : String(localized: "\(summary.fonts.plain) font files copied into your Fonts folder."))
        }
        if summary.notCopied > 0 {
            lines.append(summary.notCopied == 1 ? String(localized: "1 font file couldn’t be copied. Import again to try it again.")
                : String(localized: "\(summary.notCopied.plain) font files couldn’t be copied. Import again to try them again."))
        }
        if summary.activated > 0 {
            let one = summary.activated == 1
            lines.append(one ? String(localized: "1 style activated, as it was in \(appName).")
                : String(localized: "\(summary.activated.plain) styles activated, as they were in \(appName)."))
            if prompt.source == .fontBase {
                lines.append(one
                    ? String(localized: "When FontBase opens, it activates it again from its own copy, so it’s active twice. Deactivate it in FontBase to prevent this.")
                    : String(localized: "When FontBase opens, it activates them again from its own copies, so they’re active twice. Deactivate them in FontBase to prevent this."))
            }
        }
        lines += summary.activationWarnings
        if summary.removedCopies > 0 {
            lines.append(summary.removedCopies == 1 ? String(localized: "1 copy \(appName) left in your Fonts folder moved to the Trash.")
                : String(localized: "\(summary.removedCopies.plain) copies \(appName) left in your Fonts folder moved to the Trash."))
        }
        if summary.ratedFamilies > 0 {
            lines.append(summary.ratedFamilies == 1 ? String(localized: "1 family rated.") : String(localized: "\(summary.ratedFamilies.plain) families rated."))
        }
        if summary.classifiedFamilies > 0 {
            lines.append(summary.classifiedFamilies == 1 ? String(localized: "1 family classified.") : String(localized: "\(summary.classifiedFamilies.plain) families classified."))
        }
        if summary.notedFamilies > 0 {
            lines.append(summary.notedFamilies == 1 ? String(localized: "1 family with a note from its comments.") : String(localized: "\(summary.notedFamilies.plain) families with notes from their comments."))
        }
        if summary.historyChanged { lines.append(String(localized: "Activation history updated.")) }
        if lines.isEmpty { lines.append(String(localized: "Nothing new: Cicero has all of it from before.")) }
        if summary.notFound > 0 {
            let n = summary.notFound
            let line = switch prompt.source {
            case .fontBook: n == 1 ? String(localized: "1 font in \(appName)’s collections isn’t in your library.")
                : String(localized: "\(n.plain) fonts in \(appName)’s collections aren’t in your library.")
            case .fontBase: n == 1 ? String(localized: "1 font in \(appName)’s collections, tags and active fonts isn’t in your library.")
                : String(localized: "\(n.plain) fonts in \(appName)’s collections, tags and active fonts aren’t in your library.")
            case .fontExplorer: n == 1 ? String(localized: "1 font in \(appName)’s sets, tags, classifications and ratings isn’t in your library.")
                : String(localized: "\(n.plain) fonts in \(appName)’s sets, tags, classifications and ratings aren’t in your library.")
            }
            lines.append(line)
        }
        if !summary.emptySets.isEmpty {
            let names = summary.emptySets.map { String(localized: "“\($0)”") }.listed()
            lines.append(summary.emptySets.count == 1 ? String(localized: "Not imported: \(names), as none of its fonts are in your library.")
                : String(localized: "Not imported: \(names), as none of their fonts are in your library."))
        }
        if !summary.skippedSmartSets.isEmpty {
            lines.append(String(localized: "Not imported: \(summary.skippedSmartSets.map { String(localized: "“\($0)”") }.listed()), whose rules name sets or labels that didn’t come along."))
        }
        if !summary.missingApps.isEmpty {
            lines.append(String(localized: "Not on this Mac, so their app folders are without them: \(summary.missingApps.listed())."))
        }
        return lines
    }
}

private struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.foregroundStyle(.secondary)
            configuration.title
        }
    }
}
