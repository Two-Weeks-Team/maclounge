import Foundation

/// A read-only C8 projection for one authenticated device, phone and sharing epoch.
/// The enclosing channel must bind the requested scope and freshness. No local IDs,
/// names, paths, individual decisions, credentials or executable rule cross here.
/// UTC timestamps are integer seconds. The window includes the start only.
public struct CacheMetricSummary: Sendable, Equatable {
    public static let maximumBytes = 1_024

    /// Pin this to the format agreed by the paired endpoints for this request.
    public enum Format: Int, Sendable { case v1 = 1, v2 = 2 }

    public struct Earned: Codable, Equatable, Sendable {
        /// Signed volume change for independently approved, measured emptyings.
        public let emptyDeltaBytes: Int64?
        /// Checked C5 proposals with at least one verified citation.
        public let citingProposals: Int64?
    }

    public struct Spent: Codable, Equatable, Sendable {
        public let modelRequests, modelInputBytes: Int64?
        /// Distinct proposals observed to regenerate among mature24h only.
        public let regeneratedProposals: Int64?
        /// Whole elapsed seconds from first verified display to local save for
        /// every confirmed choice. Missing if even one interval is unknown.
        public let iphoneSeconds: Int64?
        /// Distinct proposals with a confirmed explicit rejection.
        public let rejectedProposals: Int64?
        /// Union of rejections and observed 24-hour regenerations by original
        /// proposal. Absent without both populations and their verified links.
        public let badProposalsObserved: Int64?
    }

    public struct Observed: Codable, Equatable, Sendable {
        /// Occupied bytes moved. Keep distinct from emptyDeltaBytes.
        public let moves, movedBytes: Int64?
        public let emptyings, checkedProposals: Int64?
        public let mature24h, pending24h, unknown24h: Int64?
        /// Distinct first saved choices and the original proposals they cover.
        public let confirmedChoices, answeredProposals: Int64?
    }

    public let fromUTC, untilUTC, asOfUTC: Int64
    public let earned: Earned?
    public let spent: Spent?
    public let observed: Observed?

    private struct Payload: Codable {
        let version: Int
        let fromUTC, untilUTC, asOfUTC: Int64
        let earned: Earned?
        let spent: Spent?
        let observed: Observed?

        private var validChoices: Bool {
            let choices = observed?.confirmedChoices
            let proposals = observed?.answeredProposals
            let rejected = spent?.rejectedProposals
            let seconds = spent?.iphoneSeconds
            let union = spent?.badProposalsObserved
            if choices == nil, proposals == nil, rejected == nil, seconds == nil, union == nil { return true }
            guard version == Format.v2.rawValue, let choices, let proposals, let rejected,
                  choices > 0, proposals > 0, proposals <= choices, rejected >= 0, rejected <= proposals,
                  seconds.map({ $0 >= 0 }) ?? true else { return false }
            if let union {
                guard let regenerated = spent?.regeneratedProposals, regenerated >= 0,
                      union >= rejected, union >= regenerated, union - rejected <= regenerated else { return false }
            }
            return true
        }

        var consistent: Bool {
            guard validChoices, fromUTC >= 0, untilUTC > fromUTC, untilUTC - fromUTC == 604_800,
                  asOfUTC >= untilUTC, asOfUTC < Int64.max,
                  earned != nil || spent != nil || observed != nil else { return false }

            if let earned, earned.emptyDeltaBytes == nil && earned.citingProposals == nil { return false }
            if let spent, spent.modelRequests == nil && spent.regeneratedProposals == nil && spent.rejectedProposals == nil { return false }
            if let observed, observed.moves == nil && observed.emptyings == nil && observed.checkedProposals == nil
                && observed.confirmedChoices == nil {
                return false
            }

            guard (earned?.emptyDeltaBytes != nil) == (observed?.emptyings != nil),
                  (earned?.citingProposals != nil) == (observed?.checkedProposals != nil),
                  (spent?.regeneratedProposals != nil) == (observed?.mature24h != nil),
                  (observed?.moves != nil) == (observed?.movedBytes != nil) else { return false }
            if let count = observed?.emptyings, count <= 0 { return false }
            if let checked = observed?.checkedProposals {
                guard checked > 0, let cited = earned?.citingProposals, (0...checked).contains(cited) else { return false }
            }
            if let calls = spent?.modelRequests, calls <= 0 { return false }
            if let size = spent?.modelInputBytes, size < 0 || spent?.modelRequests == nil { return false }
            if let size = observed?.movedBytes, size < 0 { return false }
            if let count = observed?.moves, count <= 0 { return false }
            // Subtract bounded counts to avoid overflowing on malformed input.
            var remaining = observed?.moves ?? 0
            for value in [observed?.mature24h, observed?.pending24h, observed?.unknown24h].compactMap({ $0 }) {
                guard value > 0, value <= remaining else { return false }
                remaining -= value
            }
            if let regenerated = spent?.regeneratedProposals {
                guard let measured = observed?.mature24h, (0...measured).contains(regenerated) else { return false }
            }
            return remaining == 0
        }
    }

    /// Check authorization both before reading and immediately before returning.
    /// Only the exact, canonical payload is admitted. Omitted rows stay absent.
    public static func read(_ data: Data, fromUTC: Int64, asOfUTC: Int64,
                            current: () -> Bool) -> Self? {
        read(data, fromUTC: fromUTC, asOfUTC: asOfUTC, format: .v1, current: current)
    }

    /// The caller supplies the negotiated format. Never infer it from received bytes.
    public static func read(_ data: Data, fromUTC: Int64, asOfUTC: Int64, format: Format,
                            current: () -> Bool) -> Self? {
        guard !data.isEmpty, data.count <= maximumBytes, current(),
              let value = try? JSONDecoder().decode(Payload.self, from: data),
              value.version == format.rawValue, value.fromUTC == fromUTC, value.asOfUTC == asOfUTC, value.consistent else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard (try? encoder.encode(value)) == data, current() else { return nil }
        return .init(fromUTC: value.fromUTC, untilUTC: value.untilUTC, asOfUTC: value.asOfUTC,
                     earned: value.earned, spent: value.spent, observed: value.observed)
    }
}
