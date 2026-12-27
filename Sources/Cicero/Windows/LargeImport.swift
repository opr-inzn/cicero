import CiceroCore
import SwiftUI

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
