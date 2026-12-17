import SwiftUI

/// The simulators on this Mac, which of them may go and why the rest stay. Removing one cannot be undone, so the window
/// never removes it: it checks the device again and shows the command to run, then measures again when asked.
struct SimulatorReview: View {
    let korean: Bool
    let done: () -> Void
    /// The set to look at: MACLOUNGE_SIMULATOR_SET when given, else the person's own.
    var set: URL = ProcessInfo.processInfo.environment["MACLOUNGE_SIMULATOR_SET"].map { URL(fileURLWithPath: $0) }
        ?? SimulatorCleanup.userSet
    var ledger: SimulatorLedger = .standard
    /// For a picture of the window without simctl: the rows, and what is open.
    var preset: [SimulatorCandidate]?
    var presetSelection: String?
    var presetGuidance: SimulatorGuidance?

    @State private var candidates: [SimulatorCandidate] = []
    @State private var recordProblem: String?
    @State private var busy = true
    @State private var selected: String?
    @State private var approval: SimulatorApproval?
    @State private var guidance: SimulatorGuidance?
    @State private var receipt: SimulatorReceipt?
    @State private var message: String?

    private func t(_ ko: String, _ en: String) -> String { korean ? ko : en }
    private func amount(_ n: Int64?) -> String {
        n.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? t("미상", "unknown")
    }

    func reason(_ r: SimulatorCandidate.Reason) -> String {
        switch r {
        case .running: return t("실행 중", "Running")
        case .unknownOwner: return t("만든 작업 기록 없음", "No job recorded making it")
        case .ownerAmbiguous: return t("여러 작업이 만든 것으로 기록됨", "Recorded by more than one job")
        case .ownerUnproven: return t("작업이 만든 증거(이름 표시·묶음)가 없음", "No proof a job made it (name tag and set)")
        case .failureEvidence: return t("실패한 작업이 남긴 증거", "Left by a failed job")
        case .ownerJobRunning: return t("만든 작업이 실행 중", "Its job is running")
        case .recentlyUsed: return t("최근 24시간 안에 사용하거나 만듦", "Used or made in the last 24 hours")
        case .bootTimeUnreadable: return t("마지막 부팅 시각을 읽지 못함", "Last boot time unreadable")
        case .unavailable: return t("런타임을 쓸 수 없음", "Runtime unavailable")
        case .sizeUnknown: return t("크기 미상", "Size unknown")
        }
    }

    func held(_ h: SimulatorCleanup.Held) -> String {
        switch h {
        case .expired: return t("승인한 지 10분이 지났습니다. 다시 확인하세요.", "The approval expired after 10 minutes. Check again.")
        case .wrongSet: return t("다른 기기 묶음입니다.", "A different device set.")
        case .gone: return t("이 기기는 이미 목록에 없습니다.", "This device is no longer listed.")
        case .changed: return t("승인한 뒤 기기 상태가 바뀌었습니다. 다시 확인하세요.", "The device changed since approval. Check again.")
        case let .notReady(why): return t("지금은 보존합니다: ", "Kept for now: ") + why.map(reason).joined(separator: ", ")
        case .listFailed: return t("시뮬레이터 목록을 읽지 못했습니다.", "Could not read the simulator list.")
        }
    }

    private func runtime(_ id: String) -> String {
        id.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
            .replacingOccurrences(of: "-", with: " ", options: [], range: nil)
            .replacingOccurrences(of: #"(\d+) (\d+)$"#, with: "$1.$2", options: .regularExpression)
    }

    private func refresh() {
        if let preset {
            candidates = preset; selected = presetSelection; guidance = presetGuidance; busy = false; return
        }
        busy = true; guidance = nil; receipt = nil; approval = nil; message = nil
        let set = set, ledger = ledger
        DispatchQueue.global(qos: .userInitiated).async {
            let devices = try? SimulatorCleanup.list(set)
            let facts = (try? ledger.read())
            let problem = facts == nil ? t("작업 기록을 읽지 못해 모든 기기를 보존합니다.", "The job record could not be read, so every device is kept.") : nil
            let record = facts ?? SimulatorRecord()
            let result = devices.map {
                Simulators.classify($0, set: set, owners: record.owners, failures: record.evidence(alive: SimulatorLedger.alive),
                                    runningJobs: record.runningJobs(alive: SimulatorLedger.alive), now: Date())
            }
            DispatchQueue.main.async {
                candidates = result ?? []
                recordProblem = problem
                if result == nil { message = t("시뮬레이터 목록을 읽지 못했습니다.", "Could not read the simulator list.") }
                busy = false
            }
        }
    }

    private func prepare(_ c: SimulatorCandidate) {
        let now = Date()
        let approved = SimulatorApproval(device: c.device, set: set, now: now)
        approval = approved
        busy = true
        let set = set, ledger = ledger
        DispatchQueue.global(qos: .userInitiated).async {
            // Read again right now; any record trouble keeps the device.
            let record = (try? ledger.read())
            let result: Result<SimulatorGuidance, SimulatorCleanup.Held> = record.map { record in
                SimulatorCleanup.prepare(approved, set: set, list: { try SimulatorCleanup.list(set) },
                                         owners: record.owners, failures: record.evidence(alive: SimulatorLedger.alive),
                                         runningJobs: record.runningJobs(alive: SimulatorLedger.alive), now: Date(),
                                         free: SimulatorCleanup.freeBytes)
            } ?? .failure(.listFailed)
            DispatchQueue.main.async {
                busy = false
                switch result {
                case let .success(g): guidance = g
                case let .failure(h): message = held(h); approval = nil
                }
            }
        }
    }

    private func measure(_ g: SimulatorGuidance) {
        busy = true
        let set = set
        DispatchQueue.global(qos: .userInitiated).async {
            let r = SimulatorCleanup.verify(g, list: { try SimulatorCleanup.list(set) }, set: set, now: Date(),
                                            free: SimulatorCleanup.freeBytes)
            DispatchQueue.main.async {
                busy = false
                if let r { receipt = r } else { message = t("다시 재지 못했습니다.", "Could not measure again.") }
            }
        }
    }

    private func command(_ words: [String]) -> String { SimulatorCleanup.shellLine(words) }

    /// Guidance lasts as long as its approval: past it, the commands close and the device has to be checked again.
    private func expireIfDue(_ now: Date = Date()) {
        guard let approval, !approval.valid(at: now), guidance != nil, receipt == nil else { return }
        guidance = nil
        self.approval = nil
        message = t("승인한 지 10분이 지나 명령을 닫았습니다. 다시 확인하세요.", "The approval expired after 10 minutes, so the command was closed. Check again.")
    }

    private func row(_ c: SimulatorCandidate) -> some View {
        let ready = c.status == .ready
        let why: [SimulatorCandidate.Reason]
        switch c.status {
        case let .keep(r), let .review(r): why = r
        case .ready: why = []
        }
        return Button { selected = c.device.udid; guidance = nil; receipt = nil; message = nil } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: ready ? "checkmark.circle" : "lock").foregroundStyle(ready ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(c.device.name).fontWeight(.medium)
                    Text("\(runtime(c.device.runtime)) · \(c.owner?.job ?? t("기록 없음", "no record"))")
                        .font(.callout).foregroundStyle(.secondary)
                    Text(ready ? t("정리 후보", "Candidate") : t("보존: ", "Kept: ") + why.map(reason).joined(separator: ", "))
                        .font(.callout).foregroundStyle(ready ? Color.accentColor : .secondary)
                }
                Spacer()
                Text(amount(c.device.dataBytes)).monospacedDigit()
            }.padding(.vertical, 8).padding(.horizontal, 10)
                .background(selected == c.device.udid ? Color.accentColor.opacity(0.10) : .clear,
                            in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("simulator-\(c.device.name)")
    }

    @ViewBuilder private func detail(_ c: SimulatorCandidate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(c.device.name).font(.title2.bold())
            Text(c.device.udid).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            if let receipt, receipt.udid == c.device.udid {
                Label(receipt.gone ? t("목록에서 사라졌습니다", "No longer listed") : t("아직 목록에 있습니다", "Still listed"),
                      systemImage: receipt.gone ? "checkmark.circle" : "exclamationmark.circle").font(.headline)
                Text(t("여유 공간: 전 ", "Free space: before ") + amount(receipt.freeBefore) + t(", 후 ", ", after ")
                     + amount(receipt.freeAfter))
                Text(t("측정된 변화 ", "Measured change ") + amount(receipt.measuredChange)
                     + t(" (같은 시간 다른 작업의 영향이 섞일 수 있음)", " (other work on the Mac in the meantime counts too)"))
                    .foregroundStyle(.secondary)
            } else if let g = guidance, g.device.udid == c.device.udid {
                Label(t("복원 불가 · MacLounge는 실행하지 않습니다", "Cannot be undone · MacLounge does not run this"),
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.headline)
                Text(t("이 명령은 기기와 그 안의 앱·데이터를 지웁니다. 휴지통으로 가지 않고 되돌릴 수 없습니다.",
                       "This command removes the device with its apps and data. It does not go to the Trash and cannot be undone."))
                commandBox(command(g.remove))
                if let recreate = g.recreate {
                    Text(t("같은 이름·기종·런타임의 빈 기기를 다시 만들 때 (데이터는 돌아오지 않음):",
                           "To make an empty device of the same name, type and runtime (its data does not come back):"))
                        .font(.callout).foregroundStyle(.secondary)
                    commandBox(command(recreate))
                }
                if let approval {
                    Text(t("이 안내는 ", "This guidance holds until ") + approval.expires.formatted(date: .omitted, time: .shortened)
                         + t("까지 이 기기에만 유효합니다.", " and for this device only.")).font(.callout).foregroundStyle(.secondary)
                }
                Button(t("실행했어요 · 다시 재기", "I ran it · Measure again")) { measure(g) }.disabled(busy)
            } else if c.status == .ready {
                Text(t("만든 작업: ", "Made by: ") + (c.owner?.job ?? "")).foregroundStyle(.secondary)
                Button(t("다시 확인하고 명령 보기", "Check again and show the command")) { prepare(c) }.disabled(busy)
            } else {
                Text(t("이 기기는 보존합니다. 정리 후보로 보이지 않습니다.", "This device is kept and is not offered.")).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func commandBox(_ text: String) -> some View {
        HStack(alignment: .top) {
            Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(t("복사", "Copy")) {
                // Copying is the same act as reading the command: not after the approval ran out.
                expireIfDue()
                guard guidance != nil else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }.padding(10).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Button(action: done) { Label(t("돌아가기", "Back"), systemImage: "chevron.left") }.disabled(busy && preset == nil)
                Spacer()
                Label("Disk Space  /  Developer", systemImage: "iphone").foregroundStyle(.secondary)
            }
            Divider()
            Text(t("테스트 시뮬레이터", "Test simulators")).font(.largeTitle.bold())
            Text(t("maclounge-job 기록에 만든 작업이 있고, 꺼져 있고, 24시간 넘게 쓰지 않은 기기만 후보입니다. 시뮬레이터 삭제는 되돌릴 수 없어 명령만 안내합니다.",
                   "Only devices a recorded maclounge-job made, shut down and unused for 24 hours, are offered. Removing a simulator cannot be undone, so only the command is shown."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let recordProblem { Text(recordProblem).foregroundStyle(.orange) }
            if let message { Text(message).foregroundStyle(.orange) }
            if busy && candidates.isEmpty {
                ProgressView(t("목록 확인 중", "Reading the list"))
            } else {
                let ready = candidates.filter { $0.status == .ready }
                Text(t("후보 \(ready.count)대 · \(amount(ready.compactMap(\.device.dataBytes).reduce(0, +))) · 보존 \(candidates.count - ready.count)대",
                       "Candidates: \(ready.count) · \(amount(ready.compactMap(\.device.dataBytes).reduce(0, +))) · Kept: \(candidates.count - ready.count)"))
                    .font(.headline)
                HStack(alignment: .top, spacing: 20) {
                    let list = VStack(spacing: 2) { ForEach(candidates, id: \.device.udid) { row($0) } }
                    // A picture draws the rows themselves; ImageRenderer leaves a scroll view empty.
                    Group { if preset == nil { ScrollView { list } } else { list } }
                        .frame(minWidth: 380, maxWidth: .infinity)
                    Divider()
                    Group {
                        if let c = candidates.first(where: { $0.device.udid == selected }) { detail(c) }
                        else { Text(t("기기를 고르세요.", "Choose a device.")).foregroundStyle(.secondary) }
                    }.frame(width: 360, alignment: .topLeading)
                }
            }
            Spacer(minLength: 0)
        }.padding(34).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear(perform: refresh)
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { expireIfDue($0) }
    }
}
