import AppKit
import SwiftUI

/// Test results, recordings and logs in a folder the person picks, grouped by run. Failures, undetermined runs,
/// anything a report names, the newest pass of each test and anything still being written stay; an older passing run
/// can go to the Trash after a fresh check, and comes back from the receipt.
struct ResultReview: View {
    let korean: Bool
    let done: () -> Void
    var setMoving: (Bool) -> Void = { _ in }
    var preset: (URL, [ResultCandidate])?
    var presetSelection: String?

    @State private var folder: URL?
    @State private var candidates: [ResultCandidate] = []
    @State private var busy = false
    @State private var selected: String?
    @State private var message: String?
    @State private var receipt: ResultReceipt?
    @State private var restored: Bool?
    /// Files still away after a move stopped or a restore did not fully work: kept on screen until they are back.
    @State private var away: [Unrestored] = []

    private func t(_ ko: String, _ en: String) -> String { korean ? ko : en }
    private func amount(_ n: Int64?) -> String {
        n.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? t("미상", "unknown")
    }

    func reason(_ r: ResultCandidate.Reason) -> String {
        switch r {
        case .running: return t("기록 중", "Still recording")
        case .failed: return t("실패한 실행의 증거", "Evidence of a failed run")
        case .outcomeUnknown: return t("결과 미확정", "Outcome undetermined")
        case .referenced: return t("다른 문서가 참조", "Named by another file")
        case .referencesUnchecked: return t("참조 여부를 끝까지 확인하지 못함", "Could not finish checking whether a file names it")
        case .onlyCopy: return t("이 시험·기기의 최신 녹화나 로그(최신 통과본에는 없음)", "Newest recording or log of this test and device (the newest pass has none)")
        case .unexpectedKind: return t("이름과 다른 종류의 파일", "A file is not what its name says")
        case .representative: return t("이 시험·기기의 최신 통과본", "Newest pass of this test and device")
        case .recentlyChanged: return t("10분 안에 바뀜", "Changed in the last 10 minutes")
        case .shared: return t("다른 곳과 공유된 파일", "Shares a file with another place")
        }
    }

    func held(_ h: ResultCleanup.Held) -> String {
        switch h {
        case .expired: return t("확인한 지 10분이 지났습니다. 다시 확인하세요.", "The check is over 10 minutes old. Check again.")
        case .wrongFolder: return t("다른 폴더입니다.", "A different folder.")
        case .gone: return t("이 실행의 파일이 더 이상 없습니다.", "This run's files are no longer there.")
        case .changed: return t("확인 뒤 파일이 바뀌었습니다. 다시 확인하세요.", "Its files changed since the check. Check again.")
        case let .notReady(why): return t("지금은 보존합니다: ", "Kept for now: ") + why.map(reason).joined(separator: ", ")
        case .moveFailed: return t("옮기지 못해 옮긴 파일을 되돌렸습니다.", "A file could not be moved; the ones moved were put back.")
        case .unreadable: return t("폴더를 읽지 못했습니다.", "Could not read the folder.")
        case .alreadyUsed: return t("이 승인은 이미 사용했습니다. 다시 확인하세요.", "This approval was already used. Check again.")
        case let .incomplete(first, _):
            return held(first) + " " + t("다만 아래 파일은 되돌리지 못해 아직 휴지통에 있습니다.",
                                         "But the files below could not be put back and are still in the Trash.")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = t("검사", "Inspect")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url
        refresh()
    }

    /// Reads the folder again; the message about what just happened stays.
    private func refresh() {
        guard let folder else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let bundles = try? ResultBundles.scan(folder)
            let rows = bundles.map { ResultBundles.classify($0, in: folder, now: Date()) }
            DispatchQueue.main.async {
                candidates = rows ?? []
                if rows == nil { message = t("폴더를 읽지 못했습니다.", "Could not read the folder.") }
                busy = false
            }
        }
    }

    private func move(_ c: ResultCandidate) {
        guard let folder else { return }
        // The approval is what was shown now; the move reads everything again first.
        let approval = ResultApproval(c.bundle, folder: folder, now: Date())
        busy = true; setMoving(true); message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = ResultCleanup.run(approval, folder: folder, now: Date())
            DispatchQueue.main.async {
                busy = false; setMoving(false)
                switch result {
                case let .success(r): receipt = r; restored = nil
                case let .failure(h):
                    message = held(h)
                    if case let .incomplete(_, left) = h { away = left }
                }
                refresh()
            }
        }
    }

    private func putBack(_ items: [ResultReceipt.Moved], receipt: Bool) {
        busy = true; message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let left = ResultCleanup.restore(items)
            DispatchQueue.main.async {
                busy = false
                away = left
                if receipt { restored = left.isEmpty }
                message = left.isEmpty ? t("모두 원래 자리로 되돌렸습니다.", "All put back where they were.")
                    : t("되돌리지 못한 파일이 있습니다. 아래에서 위치와 이유를 확인하고 다시 시도하세요.",
                        "Some files could not be put back. See where they are and why below, then try again.")
                refresh()
            }
        }
    }

    private func why(_ w: Unrestored.Why) -> String {
        switch w {
        case .occupied: return t("원래 자리에 다른 파일이 있음", "something else is at its original place")
        case .missing: return t("휴지통에서 사라짐", "no longer in the Trash")
        case .replaced: return t("휴지통의 파일이 옮긴 파일과 다름", "what is in the Trash is not the file that moved")
        case .failed: return t("옮기지 못함", "could not be moved")
        }
    }

    @ViewBuilder private func awayView() -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(t("아직 되돌리지 못한 파일 \(away.count)개", "\(away.count) files not yet put back"), systemImage: "exclamationmark.triangle")
                .font(.headline).foregroundStyle(.orange)
            ForEach(away, id: \.item.trashed) { u in
                VStack(alignment: .leading, spacing: 2) {
                    Text(u.item.original).font(.system(.callout, design: .monospaced))
                    Text(t("지금 위치: ", "Now at: ") + u.item.trashed + " · " + why(u.why))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(t("다시 되돌리기", "Try putting back again")) { putBack(away.map(\.item), receipt: false) }.disabled(busy)
        }.padding(14).background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func row(_ c: ResultCandidate) -> some View {
        let ready = c.status == .ready
        let why: [ResultCandidate.Reason] = { if case let .keep(r) = c.status { return r }; return [] }()
        return Button { selected = c.bundle.id; message = nil } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: ready ? "checkmark.circle" : "lock").foregroundStyle(ready ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(c.bundle.id).fontWeight(.medium)
                    Text(c.bundle.files.map(\.name).joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Text(ready ? t("휴지통으로 옮길 수 있음", "Can go to the Trash")
                         : t("보존: ", "Kept: ") + why.map(reason).joined(separator: ", "))
                        .font(.callout).foregroundStyle(ready ? Color.accentColor : .secondary)
                }
                Spacer()
                Text(amount(c.bundle.allocated)).monospacedDigit()
            }.padding(.vertical, 8).padding(.horizontal, 10)
                .background(selected == c.bundle.id ? Color.accentColor.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func detail(_ c: ResultCandidate) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(c.bundle.id).font(.title2.bold())
            Text(t("결과: ", "Outcome: ") + (c.bundle.outcome == .passed ? t("통과", "Passed")
                    : c.bundle.outcome == .failed ? t("실패", "Failed") : t("미확정", "Undetermined")))
            if let key = c.bundle.key { Text(key).font(.callout).foregroundStyle(.secondary).lineLimit(3) }
            ForEach(c.bundle.files, id: \.name) { f in
                HStack { Text(f.name).font(.system(.callout, design: .monospaced)); Spacer(); Text(amount(f.allocated)).monospacedDigit() }
            }
            if !c.referencedBy.isEmpty {
                Text(t("참조한 파일: ", "Named in: ") + c.referencedBy.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
            }
            if c.status == .ready {
                Text(t("휴지통에서 되돌릴 수 있습니다. 휴지통을 비우기 전에는 공간이 늘지 않습니다.",
                       "Recoverable from the Trash. No space is freed until the Trash is emptied."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(t("다시 확인하고 휴지통으로", "Check again and move to Trash")) { move(c) }.disabled(busy)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func receiptView(_ r: ResultReceipt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(t("휴지통으로 옮김: ", "Moved to Trash: ") + r.bundle, systemImage: "trash").font(.headline)
            Text(t("파일 \(r.moved.count)개 · 할당량 ", "\(r.moved.count) files · allocated ") + amount(r.allocated))
            Text(t("여유 공간 전 ", "Free before ") + amount(r.freeBefore) + t(", 후 ", ", after ") + amount(r.freeAfter)
                 + t(" · 측정 변화 ", " · measured change ") + amount(r.measuredChange))
                .foregroundStyle(.secondary)
            if restored == true {
                Text(t("원래 자리로 되돌렸습니다.", "Put back where it was.")).foregroundStyle(Color.accentColor)
            } else if restored == nil {
                Button(t("되돌리기", "Put back")) { putBack(r.moved, receipt: true) }.disabled(busy)
            }
        }.padding(14).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Button(action: done) { Label(t("돌아가기", "Back"), systemImage: "chevron.left") }.disabled(busy)
                Spacer()
                Label("Disk Space  /  Developer", systemImage: "film.stack").foregroundStyle(.secondary)
            }
            Divider()
            Text(t("시험 결과와 녹화", "Test results and recordings")).font(.largeTitle.bold())
            Text(t("고른 폴더에서 같은 이름의 결과(.xcresult)·녹화·로그를 한 실행으로 묶습니다. 실패·미확정·기록 중·다른 문서가 참조한 실행과 시험·기기별 최신 통과본은 보존하고, 그보다 오래된 통과 실행만 휴지통으로 옮길 수 있습니다.",
                   "Groups results (.xcresult), recordings and logs sharing a name into runs. Failed, undetermined, recording, named and the newest pass of each test and device stay; only older passing runs can go to the Trash."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(folder == nil ? t("폴더 선택…", "Choose folder…") : t("다른 폴더…", "Another folder…"), action: choose).disabled(busy)
                if let folder { Text(folder.path).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                if busy { ProgressView().controlSize(.small) }
            }
            if let message { Text(message).foregroundStyle(.orange) }
            if let receipt { receiptView(receipt) }
            if !away.isEmpty { awayView() }
            if folder != nil {
                let ready = candidates.filter { $0.status == .ready }
                Text(t("옮길 수 있음 \(ready.count)개 · \(amount(ready.map(\.bundle.allocated).reduce(0, +))) · 보존 \(candidates.count - ready.count)개",
                       "Can go: \(ready.count) · \(amount(ready.map(\.bundle.allocated).reduce(0, +))) · Kept: \(candidates.count - ready.count)"))
                    .font(.headline)
                HStack(alignment: .top, spacing: 20) {
                    let list = VStack(spacing: 2) { ForEach(candidates, id: \.bundle.id) { row($0) } }
                    Group { if preset == nil { ScrollView { list } } else { list } }.frame(minWidth: 380, maxWidth: .infinity)
                    Divider()
                    Group {
                        if let c = candidates.first(where: { $0.bundle.id == selected }) { detail(c) }
                        else { Text(t("실행을 고르세요.", "Choose a run.")).foregroundStyle(.secondary) }
                    }.frame(width: 360, alignment: .topLeading)
                }
            }
            Spacer(minLength: 0)
        }.padding(34).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear {
                if let (url, rows) = preset { folder = url; candidates = rows; selected = presetSelection }
            }
    }
}
