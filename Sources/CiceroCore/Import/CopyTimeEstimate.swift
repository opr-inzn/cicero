import Foundation

public struct CopyTimeEstimate: Sendable {
    static let fontLibraryCost = 0.0036
    static let window = 300.0
    static let paceWindow = 900.0

    private var samples: [(time: Double, done: Int)] = []
    private var start: Double?

    public init() {}

    public mutating func note(done: Int, at time: Double) {
        if let last = samples.last, done < last.done || time < last.time { samples.removeAll() }
        if samples.isEmpty { start = time }
        samples.append((time, done))
        while samples.count > 2, samples[1].time <= time - Self.paceWindow { samples.removeFirst() }
    }

    public func remaining(total: Int) -> Double? {
        guard let start, let last = samples.last, last.time - start >= Self.window, last.done < total else { return nil }
        let first = samples[0]
        let work = Double(last.done - first.done)
        guard work > 0, last.time > first.time else { return nil }
        return Double(total - last.done) * max(Self.fontLibraryCost, (last.time - first.time) / work)
    }

    public static func phrase(_ seconds: Double) -> String {
        guard seconds >= 60 else { return String(localized: "less than a minute") }
        var minutes = Int((seconds / 60).rounded(.up))
        if minutes > 10 { minutes = (minutes + 4) / 5 * 5 }
        if minutes > 60 { minutes = (minutes + 9) / 10 * 10 }
        guard minutes >= 60 else { return minutes == 1 ? String(localized: "1 minute") : String(localized: "\(minutes.plain) minutes") }
        let hours = minutes / 60, rest = minutes % 60
        let hourText = hours == 1 ? String(localized: "1 hour") : String(localized: "\(hours.plain) hours")
        return rest == 0 ? hourText : String(localized: "\(hourText) \(rest.plain) minutes")
    }
}
