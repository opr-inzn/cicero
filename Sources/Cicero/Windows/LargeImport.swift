import CiceroCore
import SwiftUI

struct FontLibraryOffer: View {
    static let threshold = 2_000

    let count: Int
    @Binding var chose: Bool
    @Environment(AppModel.self) private var model

    static func isShown(count: Int, chose: Bool, installsIntoFontLibrary: Bool) -> Bool {
        installsIntoFontLibrary ? chose : count > threshold
    }

    var body: some View {
        if model.data.installsIntoFontLibrary {
            notice(icon: Image(systemName: "checkmark.circle.fill"), tint: .green, title: String(localized: "Copying into Cicero’s Library")) {
                Text("\(Self.about(CopyTimeEstimate.onFastMac(count, intoFontsFolder: false))). Fonts you install later go there too. You can change this in Preferences\u{00A0}→\u{00A0}General.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Use the Fonts Folder") {
                    chose = false
                    model.setInstallsIntoFontLibrary(false)
                }
                .padding(.top, 6)
            }
        } else {
            let fontsFolder = CopyTimeEstimate.onFastMac(count, intoFontsFolder: true)
            let busy = fontsFolder >= 600 ? String(localized: "or hours on a busy Mac") : String(localized: "or much longer on a busy Mac")
            notice(icon: Image(systemName: "clock"), tint: .secondary, title: String(localized: "Copying \(count.plain) font files can take a long time")) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 2) {
                    GridRow {
                        Text("Into your Fonts folder").foregroundStyle(.secondary)
                        Text("\(Self.about(fontsFolder)), \(busy)")
                    }
                    GridRow {
                        Text("Into Cicero’s Library").foregroundStyle(.secondary)
                        Text(Self.about(CopyTimeEstimate.onFastMac(count, intoFontsFolder: false)))
                    }
                }
                Text("macOS gets slower with each font in your Fonts folder. With Cicero’s Library, fonts you install later go there too, and Microsoft Office can’t use them.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                Button("Use Cicero’s Library") {
                    chose = true
                    model.setInstallsIntoFontLibrary(true)
                }
                .padding(.top, 6)
            }
        }
    }

    private func notice<Content: View>(icon: Image, tint: some ShapeStyle, title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            icon.foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).bold().fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 2) { content() }
                    .font(.callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private static func about(_ seconds: Double) -> String {
        seconds < 60 ? String(localized: "Less than a minute") : String(localized: "About \(CopyTimeEstimate.phrase(seconds))")
    }
}

struct CopyingProgressLine: View {
    let done: Int
    let total: Int
    let estimate: CopyTimeEstimate
    var stacked = false

    var body: some View {
        let count = Text("Copying fonts, \(done.plain) of \(total.plain)…").fixedSize()
        let left = estimate.remaining(total: total).map { $0 < 60 ? String(localized: "Less than a minute left") : String(localized: "About \(CopyTimeEstimate.phrase($0)) left") }
        if stacked {
            VStack(alignment: .leading, spacing: 4) {
                count
                Text(left ?? " ").fixedSize()
            }
        } else {
            HStack(spacing: 12) {
                count
                Spacer(minLength: 0)
                if let left { Text(left).fixedSize() }
            }
        }
    }
}

struct ImportProgress: View {
    let stage: ImportStage
    let starting: String
    let estimate: CopyTimeEstimate
    let stacked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch stage {
            case .copying(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                CopyingProgressLine(done: done, total: total, estimate: estimate, stacked: stacked)
            case .reading(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                Text("Reading fonts, \(done.plain) of \(total.plain)…")
            case .starting, .preparing:
                ProgressView()
                Text(starting)
            case .stopping:
                ProgressView()
                Text("Stopping…")
            case .waiting:
                ProgressView()
                Text("Waiting for other changes to finish…")
            case .downloading:
                ProgressView()
                Text("Downloading…")
            }
        }
        .progressViewStyle(.linear)
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: stacked ? 260 : 400, alignment: .leading)
    }
}
