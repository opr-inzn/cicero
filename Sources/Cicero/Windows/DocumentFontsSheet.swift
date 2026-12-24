import CiceroCore
import SwiftUI

struct DocumentFontsSheet: View {
    let report: DocumentFontsReport
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        @Bindable var model = model
        let matches = sorted(model.documentMatches(report))
        let off = matches.filter { $0.face?.canActivate == true && !isOn($0) }
        let notOn = matches.filter { $0.face != nil && !isOn($0) }
        let inApps = notOn.compactMap(appOnly)
        let online = DocumentFonts.onlineOnlyPaths(of: matches, in: model.library)
        let missing = matches.filter { $0.face == nil && !$0.isInstalled && online[$0.id] == nil }
        let active = matches.count(where: isOn)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Fonts in “\(report.name)”").font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                Text(summary(matches.count, active: active, inApps: inApps,
                             inactive: notOn.count - inApps.count, online: online.count, missing: missing.count))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(matches) { match in
                        row(match, online: online[match.id])
                        if match.id != matches.last?.id { Divider().padding(.leading, 48) }
                    }
                }
            }
            Divider()
            HStack(spacing: 12) {
                Spacer()
                if !model.libraryFamilies(of: report).isEmpty {
                    Button("Show in Library") {
                        model.showInLibrary(report)
                        dismiss()
                    }
                    .help("Show this document’s library fonts in the main window")
                }
                Button("Activate All") { model.activateAll(in: report) }
                    .disabled(off.isEmpty)
                    .help("Activate all of this document’s fonts that are in your library")
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 680, height: 540)
        // The main window can't show a sheet over this one, so adding a font file asks how from here.
        .sheet(item: $model.installPrompt) { InstallSheet(prompt: $0) }
        .confirmsManyActivations()
    }

    // MARK: Rows

    private func row(_ match: DocumentFontMatch, online: [String]?) -> some View {
        HStack(spacing: 12) {
            statusIcon(match, online: online != nil)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title(match)).lineLimit(1).truncationMode(.middle)
                    if match.font.isEmbedded == true {
                        Tag(text: String(localized: "Embedded"), tint: .secondary)
                            .help("Embedded in the PDF, so the document displays correctly even if the font isn’t installed")
                    }
                }
                if let postScriptName = match.font.postScriptName, postScriptName != title(match) {
                    Text(postScriptName).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 12)
            Text(online != nil ? String(localized: "Online only") : statusText(match))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            action(match, online: online)
                .frame(minWidth: 120, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private func statusIcon(_ match: DocumentFontMatch, online: Bool) -> some View {
        if online {
            Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary)
        } else if isOn(match) {
            Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
        } else if appOnly(match) != nil {
            Image(systemName: "checkmark.seal").foregroundStyle(.red)
        } else if match.face != nil {
            Image(systemName: "xmark.seal").foregroundStyle(.secondary)
        } else {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private func statusText(_ match: DocumentFontMatch) -> String {
        if let face = match.face { return face.state.label }
        return match.isInstalled ? String(localized: "Installed with macOS") : String(localized: "Not in your library")
    }

    @ViewBuilder
    private func action(_ match: DocumentFontMatch, online: [String]?) -> some View {
        if let online {
            Button("Download") { model.downloadUnlisted(online) }
                .disabled(model.isDownloading(any: online))
                .help("Download the family’s online-only font files from the cloud service so Cicero can list them")
        } else if let face = match.face {
            if face.canActivate && !isOn(match) {
                Button(face.app != nil ? "Activate in All Apps" : "Activate") {
                    model.activateByDefault([face], title: match.font.displayName)
                }
            }
        } else if !match.isInstalled, let embedded = model.embeddedFont(for: match.font, in: report) {
            Button("Show Similar") {
                model.showSimilar(to: match.font, embedded: embedded)
                dismiss()
            }
            .help("Show families in your library that look most like \(match.font.displayName)")
        }
    }

    // MARK: Helpers

    private func title(_ match: DocumentFontMatch) -> String {
        // A PDF gives only PostScript names.
        guard let face = match.face else { return match.font.displayName }
        return "\(match.family ?? face.face.familyName) \(face.face.styleName)"
    }

    private func isOn(_ match: DocumentFontMatch) -> Bool {
        guard let face = match.face else { return match.isInstalled }
        return face.state.isActive
    }

    private func appOnly(_ match: DocumentFontMatch) -> String? {
        guard case .appOnly(let app) = match.face?.state else { return nil }
        return FaceState.appDescription(app)
    }

    private func sorted(_ matches: [DocumentFontMatch]) -> [DocumentFontMatch] {
        func rank(_ match: DocumentFontMatch) -> Int {
            match.face == nil && !match.isInstalled ? 0 : isOn(match) ? 3 : appOnly(match) != nil ? 2 : 1
        }
        return matches.sorted { a, b in
            rank(a) != rank(b) ? rank(a) < rank(b) : title(a).localizedStandardCompare(title(b)) == .orderedAscending
        }
    }

    private func summary(_ total: Int, active: Int, inApps: [String], inactive: Int, online: Int, missing: Int) -> String {
        var parts = [total == 1 ? String(localized: "1 style") : String(localized: "\(total.plain) styles"), String(localized: "\(active.plain) active")]
        var apps: [String] = []
        for app in inApps where !apps.contains(app) { apps.append(app) }
        parts += apps.map { app in String(localized: "\(inApps.count { $0 == app }.plain) in \(app)") }
        if inactive > 0 { parts.append(String(localized: "\(inactive.plain) inactive")) }
        if online > 0 { parts.append(String(localized: "\(online.plain) online only")) }
        if missing > 0 { parts.append(String(localized: "\(missing.plain) missing")) }
        return parts.joined(separator: " · ")
    }
}
