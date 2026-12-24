import Foundation

public struct SettleResult: Equatable, Sendable {
    public var records: ActivationRecords
    public var confirmedOn: Set<String>
    public var confirmedOff: Set<String>
    public var failed: Set<String>
    public var officeConflicts: [String: String]
    public var message: String

    public init(
        records: ActivationRecords,
        confirmedOn: Set<String> = [],
        confirmedOff: Set<String> = [],
        failed: Set<String> = [],
        officeConflicts: [String: String] = [:],
        message: String = ""
    ) {
        self.records = records
        self.confirmedOn = confirmedOn
        self.confirmedOff = confirmedOff
        self.failed = failed
        self.officeConflicts = officeConflicts
        self.message = message
    }
}

extension ActivationEngine {
    @concurrent
    public func settle(
        _ sources: Set<String>? = nil,
        records: ActivationRecords,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> SettleResult {
        SettleResult(records: records)
    }

    @concurrent
    public func reconcileLate(
        _ paths: Set<String>,
        records: ActivationRecords
    ) async -> Set<String> {
        []
    }
}
