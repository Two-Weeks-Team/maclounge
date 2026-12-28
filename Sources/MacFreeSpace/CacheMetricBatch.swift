import Foundation
import MacLoungeKit

/// Local projection for the paired C8 reader. Never send this batch to the phone.
/// The host independently reopens each original binding and the entire authorized
/// list of moves. Missing entries, incomplete storage and withdrawal hold the batch.
public struct CacheMetricBatch: Encodable, Sendable {
    public struct Scope: Equatable, Encodable, Sendable {
        let device, registration, phone, grant: String
        let selection: Int

        public init(device: String, registration: String, phone: String, grant: String, selection: Int) {
            self.device = device
            self.registration = registration
            self.phone = phone
            self.grant = grant
            self.selection = selection
        }
    }

    public struct Target: Equatable, Sendable {
        let original: Scope
        let offer: UUID
        let target, project: String
        let requiresPlan: Bool

        /// Supply the original locally verified context. Never copy the current epoch
        /// over an unbound historical receipt. A plan requires separate C5 read rights.
        public init(original: Scope, offer: UUID, target: String, project: String, requiresPlan: Bool) {
            self.original = original
            self.offer = offer
            self.target = target
            self.project = project
            self.requiresPlan = requiresPlan
        }
    }

    public struct Access: Equatable, Sendable {
        let scope: Scope
        let live: PhoneCacheDesk.Live
        let through: Int
        let targets: [Target]
        let complete: Bool

        public init(scope: Scope, live: PhoneCacheDesk.Live, through: Int, targets: [Target], complete: Bool) {
            self.scope = scope
            self.live = live
            self.through = through
            self.targets = targets
            self.complete = complete
        }

        fileprivate func selection(_ item: Target, _ survey: CacheSurvey) -> PhoneCacheOffer.Scope? {
            guard item.original == scope, let path = live.folders[item.project],
                  ReadableProject.id(path: path) == item.project,
                  let current = live.scope(URL(fileURLWithPath: path)),
                  current.projectBinding?.isEmpty == false, current.revision == scope.selection,
                  let job = survey.jobScope(project: item.project), job.project == item.project,
                  job.deviceID == scope.device, job.grant == scope.grant else { return nil }
            return current
        }
    }

    let scope: Scope
    let through: Int
    let receipts: [CacheMetricReceipt]
    let plans: [CacheMoveBridge.PlanRow]

    /// Serialize with C4 commits and changes of sharing. current() returns nil on
    /// lost access. The supplied C6 survey is never restarted or advanced here.
    public static func read(ledger: CacheLedger, survey: CacheSurvey, current: () -> Access?) -> Self? {
        guard let access = current(), access.complete, !access.targets.isEmpty,
              access.through > 0, access.through < Int.max,
              access.scope.selection >= 0, !access.live.registration.isEmpty,
              [access.scope.device, access.scope.registration, access.scope.phone, access.scope.grant].allSatisfy({
                  !$0.isEmpty && $0 != access.live.registration
                      && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
                      && $0.rangeOfCharacter(from: .controlCharacters) == nil
                      && !$0.contains("/") && !$0.contains("\\") && !$0.contains("@")
              }),
              let book = try? ledger.read(), book.hostSequence == access.through else { return nil }

        var targets = [UUID: Target]()
        for item in access.targets {
            if let prior = targets[item.offer], prior != item { return nil }
            targets[item.offer] = item
        }
        var receipts = [CacheMetricReceipt](), plans = [CacheMoveBridge.PlanRow]()
        for item in targets.values.sorted(by: { $0.offer.uuidString < $1.offer.uuidString }) {
            func selection() -> PhoneCacheOffer.Scope? {
                current() == access ? access.selection(item, survey) : nil
            }
            guard let original = selection(),
                  let whole = book.trialReceipt(offer: item.offer, target: item.target, current: selection),
                  let metric = book.metricReceipt(offer: item.offer, target: item.target, current: selection),
                  whole.through == access.through,
                  metric.moved?.seq == whole.moved.seq, metric.moved?.at == whole.moved.at,
                  metric.proposed?.seq == whole.proposed.seq, metric.proposed?.at == whole.proposed.at else { return nil }
            if item.requiresPlan {
                guard let pin = PhoneCacheOffer.recordedPlan(in: book, id: item.offer),
                      pin.offer == item.offer, metric.sample.rows == 1, pin.index == 0,
                      pin.selection == CacheMoveBridge.selectionKey(offer: item.offer, scope: original,
                                                                    target: item.target, index: 0) else { return nil }
                plans.append(pin)
            }
            receipts.append(metric)
        }
        guard (try? ledger.read()) == book, current() == access,
              targets.values.allSatisfy({ access.selection($0, survey) != nil }) else { return nil }
        return .init(scope: access.scope, through: access.through, receipts: receipts, plans: plans)
    }
}
