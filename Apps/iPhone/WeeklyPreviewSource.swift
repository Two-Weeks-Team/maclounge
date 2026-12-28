#if DEBUG
import Foundation
import MacLoungeKit

/// UI tests opt into a separate, local sheet. The test supplies both the
/// independent scope and the canonical reply. This source never uses PhoneLink.
@MainActor final class WeeklyPreviewSource: WeeklySource {
    private struct Input: Decodable {
        let device, registration, reader, sharing, selection, connection, publication: UUID
        let name, zone: String
        let fromUTC, asOfUTC, lifetime: Int64
        let paired, live, shared, reduced: Bool
        let reply: Data?
        let format: Int?
    }
    static var requested: Bool {
        ProcessInfo.processInfo.arguments.contains("-MacLoungeUITestWeeklyReview")
    }

    static func load() -> WeeklyPreviewSource? {
        guard requested, let sample = ProcessInfo.processInfo.environment["MACLOUNGE_WEEK_TEST"],
              let input = try? JSONDecoder().decode(Input.self, from: Data(sample.utf8)),
              let format = CacheMetricSummary.Format(rawValue: input.format ?? CacheMetricSummary.Format.v1.rawValue),
              let zone = TimeZone(identifier: input.zone), (0...3600).contains(input.lifetime) else { return nil }
        return WeeklyPreviewSource(input, zone: zone, format: format)
    }

    private let input: Input
    private let context: WeeklyAccess
    var changed: (@MainActor () -> Void)?
    var paired: Bool { input.paired }
    var live: Bool { input.live }
    var reduced: Bool { input.reduced }

    private init(_ input: Input, zone: TimeZone, format: CacheMetricSummary.Format) {
        self.input = input
        context = WeeklyAccess(device: input.device, registration: input.registration, reader: input.reader,
                               sharing: input.sharing, selection: input.selection, connection: input.connection,
                               publication: input.publication, name: input.name, zone: zone, fromUTC: input.fromUTC,
                               asOfUTC: input.asOfUTC, deadline: .now + .seconds(input.lifetime), format: format)
    }

    func access() -> WeeklyAccess? { input.shared ? context : nil }

    func read(_ question: WeeklyQuestion, completion: @escaping @MainActor (WeeklyAnswer?) -> Void) {
        completion(input.reply.map { WeeklyAnswer(question: question, data: $0, decision: nil) })
    }
}
#endif
