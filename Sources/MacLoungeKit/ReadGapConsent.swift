import Foundation

/// One optional signal on one Mac. Only explicitly failed free-space reads qualify.
/// No sampler, permission request, executable action or session approval lives here.
public struct ReadGapConsent: Sendable {
    public static let signal = "free_read_gap"

    public enum Reading: Codable, Equatable, Sendable {
        case bytes(UInt64), failed, unknown
    }

    public struct Sample: Codable, Equatable, Sendable {
        public let mac, volume: String
        public let sequence: UInt64
        public let measuredAt: TimeInterval
        public let result: Reading

        public init(mac: String, volume: String, sequence: UInt64, measuredAt: TimeInterval, result: Reading) {
            self.mac = mac
            self.volume = volume
            self.sequence = sequence
            self.measuredAt = measuredAt
            self.result = result
        }
    }

    /// Device facts. Agent identity and sample references come from the authorized host.
    public struct Finding: Codable, Equatable, Sendable {
        public let agent: String
        public let samples: [Sample]
    }

    public struct Phone: Codable, Equatable, Sendable {
        public let mac, registration, generation: String

        public init(mac: String, registration: String, generation: String) {
            self.mac = mac
            self.registration = registration
            self.generation = generation
        }
    }

    /// Trusted current scope, never populated from the reply. Use a common persistent
    /// clock for measurements, processing and expiry. Retain cited rows while pending.
    public struct Context: Sendable {
        public var mac, volume, agent, agentMac: String
        public var canRead, canPropose: Bool
        public var phone: Phone?
        public var alreadyListed: Bool
        public var requiredFailures: Int
        public var now: TimeInterval
        public var samples: [Sample]
        var comparingIntervals = false // Local sample provenance. Never supplied by the phone.
        var authorityEpoch: String?
        var permitsAnswer = true // The host's authenticated frame still covers this commit.

        public init(mac: String, volume: String, agent: String, agentMac: String,
                    canRead: Bool, canPropose: Bool, phone: Phone?, alreadyListed: Bool,
                    requiredFailures: Int, now: TimeInterval, samples: [Sample]) {
            self.mac = mac
            self.volume = volume
            self.agent = agent
            self.agentMac = agentMac
            self.canRead = canRead
            self.canPropose = canPropose
            self.phone = phone
            self.alreadyListed = alreadyListed
            self.requiredFailures = requiredFailures
            self.now = now
            self.samples = samples
        }

        fileprivate func evidence(through end: Int, intervals: Bool) -> Finding? {
            guard intervals == comparingIntervals, canRead, agentMac == mac, !agent.isEmpty, !volume.isEmpty, now.isFinite,
                  requiredFailures > 0, end >= requiredFailures else { return nil }
            let rows = samples[(intervals ? 0 : end - requiredFailures)..<end]
            if intervals {
                guard requiredFailures == 3, let first = rows.first, let last = rows.last,
                      first.measuredAt >= 0, last.measuredAt - first.measuredAt >= 120,
                      let id = UUID(uuidString: volume),
                      id.uuidString != "00000000-0000-0000-0000-000000000000" else { return nil }
            }
            guard rows.allSatisfy({ $0.mac == mac && $0.volume == volume && $0.result == .failed
                && $0.measuredAt.isFinite && $0.measuredAt <= now }),
                zip(rows, rows.dropFirst()).allSatisfy({ a, b in
                    a.sequence < b.sequence && b.sequence - a.sequence == 1 && a.measuredAt < b.measuredAt
                }) else { return nil }
            let refs = Set(rows.map(\.sequence))
            guard samples.filter({ refs.contains($0.sequence) }).count == rows.count else { return nil }
            return Finding(agent: agent, samples: Array(rows))
        }
    }

    /// No other signal or expansion of scope may ride along with a suggestion.
    public struct Claim: Sendable {
        public let signal: String
        public let references: [UInt64]
        public let extras: [String]

        public init(signal: String, references: [UInt64], extras: [String]) {
            self.signal = signal
            self.references = references
            self.extras = extras
        }
    }

    public struct Proposal: Codable, Equatable, Sendable {
        public let id: UUID
        public let revision: UInt64
        public let phone: Phone
        public let finding: Finding
        public let created, expires: TimeInterval
    }

    public enum Choice: String, Codable, Sendable { case accept, reject, revoke }
    public enum Event: Sendable {
        case discover(expires: TimeInterval, claim: Claim? = nil)
        case check
        case withdraw(UUID)
        /// Pass the exact offer and a separately authenticated sender, never a claimed identity.
        case answer(Proposal, Choice, id: UUID, explicit: Bool, sender: Phone?)
    }

    public enum Phase: String, Codable, Sendable {
        case pending, accepted, rejected, withdrawn, revoked, blocked
    }

    /// User choice and its receipt are kept apart from the device observation.
    private struct Record: Codable {
        let proposal: Proposal
        var comparison: Bool?
        var authorityEpoch: String?
        var phase = Phase.pending
        var answer: UUID?
        var revocation: UUID?

        func validate() throws {
            if comparison == true {
                let f = proposal.finding
                let phone = proposal.phone
                guard proposal.revision == 1, !phone.mac.isEmpty, !phone.registration.isEmpty, !phone.generation.isEmpty,
                      proposal.expires.isFinite, proposal.created < proposal.expires, let last = f.samples.last,
                      proposal.expires <= last.measuredAt + 900 else { throw CocoaError(.fileReadCorruptFile) }
                var c = Context(mac: phone.mac, volume: last.volume, agent: f.agent, agentMac: phone.mac,
                                canRead: true, canPropose: true, phone: phone, alreadyListed: false,
                                requiredFailures: 3, now: proposal.created, samples: f.samples)
                c.comparingIntervals = true
                guard c.evidence(through: f.samples.count, intervals: true) == f else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            let needsAnswer = phase == .accepted || phase == .rejected || phase == .revoked
            guard phase == .blocked || needsAnswer == (answer != nil),
                  (phase == .revoked) == (revocation != nil),
                  revocation == nil || revocation != answer else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
    }

    public struct View: Sendable {
        public let proposal: Proposal
        public let phase: Phase
        public let answer, revocation: UUID?
        public let bell: CatSignal?
        public let active: Bool
        public let detection: Finding?
    }

    private let file: DurableFile
    private let intervals: Bool
    private static let lock = NSLock()

    /// One dedicated file per Mac and registration generation. Single Mac process.
    public init(file: DurableFile, comparingIntervals: Bool = false) {
        self.file = file
        intervals = comparingIntervals
    }

    // The host may learn of a new registration before the first sample
    // after launch. Retire the last named file without inventing a sample.
    func retire() throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard let data = try file.read() else { return }
        let record = try JSONDecoder().decode(Record.self, from: data)
        try record.validate()
        try retire(record)
    }

    private func retire(_ record: Record) throws {
        guard record.phase == .pending || record.phase == .accepted else { return }
        var stopped = record
        stopped.phase = .blocked
        try file.write(JSONEncoder().encode(stopped), permissions: 0o600)
    }

    /// The accepted record itself is the list entry. Commit it before emitting a new bell
    /// or acknowledging a choice. Read the current local snapshot inside the same lock.
    public func update(_ event: Event, current: () -> Context) throws -> View? {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let previous = try file.read().map { try JSONDecoder().decode(Record.self, from: $0) }
        try previous?.validate()
        let c = current()
        // Only the host can report loss of the current binding. A bad reply cannot
        // cancel the legitimate offer. Never return an old user's record to a new one.
        if let old = previous, old.proposal.phone.mac == c.mac, old.proposal.phone != c.phone {
            try retire(old)
            return nil
        }
        guard let phone = c.phone, !c.mac.isEmpty, phone.mac == c.mac,
              !phone.registration.isEmpty, !phone.generation.isEmpty else { return nil }
        var record: Record
        if let previous {
            guard previous.proposal.phone == phone else { return nil }
            record = previous
        } else {
            guard case let .discover(expires, claim) = event, expires.isFinite, c.now < expires,
                  c.canPropose, !c.alreadyListed, let proof = c.evidence(through: c.samples.count, intervals: intervals) else { return nil }
            if let claim {
                guard claim.signal == Self.signal, claim.extras.isEmpty,
                      claim.references == proof.samples.map(\.sequence) else { return nil }
            }
            // Do not extend the decision window by replaying a delayed discovery.
            var deadline = expires
            if intervals, let measured = proof.samples.last?.measuredAt {
                deadline = min(deadline, measured + 900)
                guard c.now < deadline else { return nil }
            }
            record = Record(proposal: Proposal(id: UUID(), revision: 1, phone: phone, finding: proof,
                                               created: c.now, expires: deadline), comparison: intervals,
                            authorityEpoch: c.authorityEpoch)
        }

        let offer = record.proposal
        // A restored decision belongs only to the original grant. Seeing a replacement
        // permanently retires that binding, even if an earlier snapshot is replayed.
        if record.authorityEpoch != c.authorityEpoch && (record.phase == .pending || record.phase == .accepted) {
            record.phase = .blocked
        }
        if record.phase == .pending {
            let last = c.samples.firstIndex { $0.sequence == offer.finding.samples.last?.sequence }
            if (record.comparison ?? false) != intervals
                || (intervals && c.evidence(through: c.samples.count, intervals: true) == nil)
                || !c.canPropose || c.alreadyListed || !(offer.created <= c.now && c.now < offer.expires)
                || last.flatMap({ c.evidence(through: $0 + 1, intervals: intervals) }) != offer.finding {
                record.phase = .blocked
            }
        }
        switch event {
        case let .withdraw(id) where id == offer.id && record.phase == .pending:
            record.phase = .withdrawn
        case let .answer(sent, choice, id, explicit, sender) where c.permitsAnswer && explicit && sender == phone && sent == offer:
            switch (record.phase, choice) {
            case (.pending, .accept), (.pending, .reject):
                record.phase = choice == .accept ? .accepted : .rejected
                record.answer = id
            case (.accepted, .revoke) where id != record.answer:
                record.phase = .revoked
                record.revocation = id
            default: break
            }
        default: break
        }

        if previous?.phase != record.phase {
            try file.write(JSONEncoder().encode(record), permissions: 0o600)
        }
        let active = record.phase == .accepted && intervals == c.comparingIntervals && c.canRead && c.agentMac == c.mac
            && c.now.isFinite && c.now >= offer.created
            && c.agent == offer.finding.agent && c.volume == offer.finding.samples.last?.volume
            && (record.comparison ?? false) == intervals
            && (intervals ? c.requiredFailures == 3 : c.requiredFailures == offer.finding.samples.count)
        let next = active ? c.evidence(through: c.samples.count, intervals: intervals) : nil
        let fresh = next.flatMap { finding -> Finding? in
            guard let before = offer.finding.samples.last, let after = finding.samples.first,
                  after.sequence > before.sequence, after.measuredAt > offer.created else { return nil }
            return finding
        }
        return View(proposal: offer, phase: record.phase, answer: record.answer, revocation: record.revocation,
                    bell: previous == nil ? .bell : nil, active: active, detection: fresh)
    }
}
