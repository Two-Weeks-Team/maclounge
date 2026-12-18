import AppKit
import SwiftUI

/// Lossless compression of files in a folder the person picks: a sample first, the rest only when the sample saved
/// 10% or more, each file checked before and after it is swapped in, the uncompressed one moved to the Trash.
struct CompressReview: View {
    let korean: Bool
    let done: () -> Void
    var setMoving: (Bool) -> Void = { _ in }
    var preset: (URL, [CompressionCandidate], [CompressionTrial], CompressionReceipt?)?

    @State private var folder: URL?
    @State private var rows: [CompressionCandidate] = []
    @State private var trials: [CompressionTrial] = []
    @State private var receipt: CompressionReceipt?
    @State private var message: String?
    @State private var busy = false

    static let sampleSize = 5

    private func t(_ ko: String, _ en: String) -> String { korean ? ko : en }
    private func amount(_ n: Int64?) -> String { n.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—" }
    private func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    func reason(_ r: CompressionCandidate.Reason) -> String {
        switch r {
        case .alreadyCompressed: return t("이미 압축됨", "Already compressed")
        case .hardLinked: return t("하드 링크로 공유됨", "Shared through a hard link")
        case .openFile: return t("열려 있음", "Open")
        case .recentlyChanged: return t("10분 안에 바뀜", "Changed in the last 10 minutes")
        case .resourceFork: return t("리소스 포크가 있음", "Has a resource fork")
        case .unreadable: return t("읽거나 확인할 수 없음", "Cannot be read or checked")
        case .tooSmall: return t("너무 작음", "Too small")
        case .sharedBlocks: return t("다른 파일과 블록을 공유하거나 공유 여부를 알 수 없음", "Shares blocks with a clone, or that cannot be told")
        case .signatureUnknown: return t("서명을 확인할 수 없음", "Its signature cannot be checked")
        }
    }

    private var ready: [String] { rows.filter { $0.status == .ready }.map(\.path) }
    private var saving: Double? { Compression.saving(trials) }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = t("검사", "Inspect")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url; trials = []; receipt = nil; message = nil
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Compression.scan(url)
            DispatchQueue.main.async { rows = found; busy = false }
        }
    }

    private func sample() {
        let picked = Array(ready.prefix(Self.sampleSize))
        busy = true; message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Compression.trial(picked)
            DispatchQueue.main.async { trials = result; busy = false }
        }
    }

    private func apply() {
        guard let folder else { return }
        // The files as the list showed them and the sample taken from them: a file changed since stays as it is.
        let approval = CompressionApproval(rows, sample: trials)
        busy = true; setMoving(true)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Compression.apply(approval, now: Date())
            let fresh = Compression.scan(folder)
            DispatchQueue.main.async {
                busy = false; setMoving(false); rows = fresh
                switch result {
                case let .success(r): receipt = r
                case .failure(.expired): message = t("확인한 지 10분이 지났습니다. 다시 시험하세요.", "The check is over 10 minutes old. Sample again.")
                case .failure(.alreadyUsed): message = t("이 승인은 이미 사용했습니다.", "This approval was already used.")
                case .failure(.sampleTooSmall), .failure(.sampleNotShown):
                    message = t("표본이 목록의 파일과 다르거나 10% 미만이라 압축하지 않았습니다. 다시 검사하세요.",
                                "The sample did not match the list or saved under 10%; nothing was compressed. Inspect again.")
                }
            }
        }
    }

    /// Where each kept version is and what to do with it: nothing kept is ever described as something to put back
    /// over a newer file.
    func recovery(_ l: CompressionReceipt.Left) -> [String] {
        var out: [String] = []
        if let at = l.originalAt {
            if l.newerInPlace {
                out.append(t("다른 앱이 새로 저장한 파일이 제자리에 있습니다. 이전 내용은 여기 따로 보관했으니 새 파일을 덮어쓰지 말고, 필요하면 다른 이름으로 꺼내세요: ",
                             "Another app's newer save is in place. The earlier version is kept here; do not put it over the new file, take it out under another name if needed: ") + at)
            } else if l.changedAt == l.path {
                out.append(t("제자리 파일은 압축 중 내용이 바뀌었습니다(손상인지 다른 앱의 저장인지 알 수 없음). 원래 내용은 여기 있습니다. 제자리 파일을 열어 확인한 뒤, 필요할 때만 다른 이름으로 꺼내 쓰세요: ",
                             "The file in place changed during compression (a fault or another app's save; it cannot be told). The original content is here; check the file in place first, and take this out under another name only if needed: ") + at)
            } else {
                out.append(t("압축 전 원본이 여기 있습니다. Finder에서 원래 이름으로 되돌리세요: ", "The original is kept here; rename it back in Finder: ") + at)
            }
        } else if let at = l.changedAt, at != l.path {
            out.append(t("원본은 제자리에 있습니다. 압축 중 바뀐 내용(손상 또는 다른 앱의 저장)은 지우지 않고 여기 따로 보관했습니다: ",
                         "The original is in place. Content that changed during compression (a fault or another app's save) is kept here: ") + at)
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button(action: done) { Label(t("돌아가기", "Back"), systemImage: "chevron.left") }.disabled(busy)
                Spacer()
                Label("Disk Space  /  Developer", systemImage: "archivebox").foregroundStyle(.secondary)
            }
            Divider()
            Text(t("무손실 압축", "Lossless compression")).font(.largeTitle.bold())
            Text(t("고른 폴더의 1MB 이상 파일을 APFS 투명 압축합니다. 내용·권한·소유자·시간·확장 속성·서명이 같은지 사본에서 확인한 뒤 한 번에 맞바꾸고, 압축 전 파일은 휴지통으로 옮깁니다. 열린 파일, 이미 압축된 파일, 하드 링크, 최근 변경된 파일은 그대로 둡니다.",
                   "Compresses files of 1 MB or more in a folder with APFS. A copy is checked for the same content, permissions, owner, times, extended attributes and signature, then swapped in at once; the uncompressed file goes to the Trash. Open, already compressed, hard-linked and recently changed files stay."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(folder == nil ? t("폴더 선택…", "Choose folder…") : t("다른 폴더…", "Another folder…"), action: choose).disabled(busy)
                if let folder { Text(folder.path).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                if busy { ProgressView().controlSize(.small) }
            }
            if let message { Text(message).foregroundStyle(.orange) }
            if folder != nil {
                Text(t("압축할 수 있음 \(ready.count)개 · 보존 \(rows.count - ready.count)개", "Can compress: \(ready.count) · Kept: \(rows.count - ready.count)"))
                    .font(.headline)
                ForEach(rows, id: \.path) { r in
                    HStack {
                        Text(name(r.path)).fontWeight(.medium)
                        if case let .keep(why) = r.status {
                            Text(why.map(reason).joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(amount(r.allocated)).monospacedDigit()
                    }
                }
                HStack {
                    Button(t("표본 \(min(Self.sampleSize, ready.count))개 시험(사본만)", "Sample \(min(Self.sampleSize, ready.count)) (copies only)"), action: sample)
                        .disabled(busy || ready.isEmpty)
                    Button(t("모두 압축", "Compress all"), action: apply)
                        .disabled(busy || (saving ?? 0) < Compression.minimumSaving || receipt != nil)
                }
            }
            if !trials.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(trials, id: \.path) { tr in
                        Text(name(tr.path) + "  " + amount(tr.before) + " → " + (tr.after.map(amount) ?? (t("실패: ", "failed: ") + (tr.problem ?? ""))))
                            .monospacedDigit()
                    }
                    let s = saving
                    Text(s.map { t("표본 절감 \(Int(($0 * 100).rounded()))%", "Sample saved \(Int(($0 * 100).rounded()))%") } ?? t("표본에 실패가 있습니다", "The sample had failures"))
                        .font(.headline)
                    Text((s ?? 0) >= Compression.minimumSaving ? t("10% 이상이라 나머지도 압축할 수 있습니다.", "10% or more: the rest may be compressed.")
                         : t("10% 미만이라 더 진행하지 않습니다.", "Under 10%: nothing more is compressed."))
                        .foregroundStyle((s ?? 0) >= Compression.minimumSaving ? Color.accentColor : .orange)
                }.padding(12).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            if let receipt {
                VStack(alignment: .leading, spacing: 4) {
                    Label(t("압축함 \(receipt.done.count)개 · 할당 감소 ", "Compressed \(receipt.done.count) · allocation down ") + amount(receipt.saved),
                          systemImage: "archivebox").font(.headline)
                    if !receipt.done.isEmpty {
                        Text(t("압축한 \(receipt.done.count)개의 압축 전 파일은 휴지통에 있습니다. 비우기 전에는 여유 공간이 늘지 않습니다.",
                               "The \(receipt.done.count) compressed files' uncompressed versions are in the Trash; free space grows once it is emptied."))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(receipt.left, id: \.path) { l in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name(l.path) + ": " + (l.originalAt == nil && l.changedAt == nil ? t("그대로 둠", "left as it was") : t("일부 실패", "partly failed"))
                                 + " (" + l.why + ")").foregroundStyle(.orange)
                            ForEach(recovery(l), id: \.self) { line in
                                Text(line).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                }.padding(12).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            Spacer(minLength: 0)
        }.padding(34).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear { if let (f, r, tr, rc) = preset { folder = f; rows = r; trials = tr; receipt = rc } }
    }
}
