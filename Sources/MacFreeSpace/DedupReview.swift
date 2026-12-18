import AppKit
import SwiftUI

/// Identical large files (models, packages, archives) in a folder the person picks: each copy that nothing needs as its
/// own file can become an APFS clone of one kept copy. What comes back is what each copy held alone, once its old file
/// leaves the Trash; shared or unreadable blocks are never counted.
struct DedupReview: View {
    let korean: Bool
    let done: () -> Void
    var setMoving: (Bool) -> Void = { _ in }
    var preset: (URL, DedupScan, DedupReceipt?)?

    @State private var folder: URL?
    @State private var scan: DedupScan?
    @State private var receipt: DedupReceipt?
    @State private var message: String?
    @State private var busy = false

    private func t(_ ko: String, _ en: String) -> String { korean ? ko : en }
    private func amount(_ n: Int64?) -> String { n.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? t("미상", "unknown") }
    private func name(_ path: String) -> String {
        guard let folder else { return (path as NSString).lastPathComponent }
        let base = (BuildCaches.realRoot(folder)?.path ?? folder.path) + "/"
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
    }

    func reason(_ r: DedupFile.Reason) -> String {
        switch r {
        case .hardLinked: return t("하드 링크로 이름이 여럿", "Has other names (hard link)")
        case .sharedBlocks: return t("이미 블록을 공유하거나 독점량을 알 수 없음", "Already shares blocks, or what it holds alone is unknown")
        case .referenced: return t("폴더 안 링크가 가리킴", "A link in the folder points at it")
        case .openFile: return t("사용 중(열림)", "In use (open)")
        case .recentlyChanged: return t("10분 안에 바뀜", "Changed in the last 10 minutes")
        case .unreadable: return t("읽거나 확인할 수 없음", "Cannot be read or checked")
        case .recoveryCopy: return t("복구용 사본", "Kept for recovery")
        case .changedDuringScan: return t("검사 중 바뀜", "Changed while read")
        case .otherVolume: return t("다른 볼륨", "On another volume")
        case .metadataDiffers: return t("권한·소유자·플래그·속성이 다름", "Permissions, owner, flags or attributes differ")
        case .modelFolder: return t("모델 설정(config.json 등)과 함께 있는 가중치: 쓰일 수 있어 검토만, 회수량에 넣지 않음", "Weights beside the model's settings: review only, not counted")
        case .linksUnknown: return t("읽지 못한 폴더가 있어 링크를 다 확인하지 못함: 검토만", "Some folders unread, links not all known: review only")
        case .environment: return t("파이썬·Conda 환경 안: 쓰일 수 있어 검토만, 회수량에 넣지 않음", "Inside a Python or Conda environment: review only, not counted")
        }
    }

    private var ready: Int { scan?.groups.map(\.ready.count).reduce(0, +) ?? 0 }
    private var expected: Int64 { scan?.groups.map(\.expected).reduce(0, +) ?? 0 }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = t("검사", "Inspect")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url; receipt = nil; message = nil
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Dedup.scan(url)
            DispatchQueue.main.async { scan = found; busy = false }
        }
    }

    private func apply() {
        guard let folder, let scan else { return }
        // Exactly the copies the list showed, against the copy kept, as they were then.
        let approval = DedupApproval(scan)
        busy = true; setMoving(true)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Dedup.apply(approval, now: Date())
            let fresh = Dedup.scan(folder)
            DispatchQueue.main.async {
                busy = false; setMoving(false); self.scan = fresh
                switch result {
                case let .success(r): receipt = r
                case .failure(.expired): message = t("검사한 지 10분이 지났습니다. 다시 검사하세요.", "The inspection is over 10 minutes old. Inspect again.")
                case .failure(.alreadyUsed): message = t("이 승인은 이미 사용했습니다.", "This approval was already used.")
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button(action: done) { Label(t("돌아가기", "Back"), systemImage: "chevron.left") }.disabled(busy)
                Spacer()
                Label("Disk Space  /  Developer", systemImage: "square.on.square").foregroundStyle(.secondary)
            }
            Divider()
            Text(t("같은 모델·패키지 파일", "Identical models and packages")).font(.largeTitle.bold())
            Text(t("고른 폴더의 50MB 이상 파일을 크기와 SHA-256으로 대조합니다. 하나는 그대로 두고, 다른 사본은 링크·사용 중·복구용·파이썬 환경·다른 볼륨·속성·플래그 차이가 없을 때만 같은 볼륨의 APFS 복제본으로 바꿉니다. 바뀐 파일은 휴지통으로 가며, 휴지통을 비우기 전에는 공간이 늘지 않습니다.",
                   "Matches files of 50 MB or more in a folder by size and SHA-256. One copy stays; another becomes an APFS clone of it on the same volume only when nothing links to it, uses it, keeps it for recovery, or gives it other attributes. The replaced file goes to the Trash; space comes back once it is emptied."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(folder == nil ? t("폴더 선택…", "Choose folder…") : t("다른 폴더…", "Another folder…"), action: choose).disabled(busy)
                if let folder { Text(folder.path).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                if busy { ProgressView().controlSize(.small) }
            }
            if let message { Text(message).foregroundStyle(.orange) }
            if let scan {
                Text(t("큰 파일 \(scan.looked)개 · 표시 크기 합계 \(amount(scan.listed)) (디스크에서 차지하는 양이 아님)",
                       "\(scan.looked) large files · \(amount(scan.listed)) as listed (not what the disk holds)"))
                    .foregroundStyle(.secondary)
                if !scan.complete || scan.changed > 0 {
                    // What was not read is said, so a short list is not taken for the whole folder.
                    Label(t("조사 한계: ", "Not all read: ")
                          + [scan.tooDeep > 0 ? t("\(Dedup.maximumDepth)단계보다 깊은 폴더 \(scan.tooDeep)개", "\(scan.tooDeep) folders deeper than \(Dedup.maximumDepth) levels") : nil,
                             scan.unreadable > 0 ? t("읽을 수 없는 폴더 \(scan.unreadable)개", "\(scan.unreadable) unreadable folders") : nil,
                             scan.cut ? t("항목 \(Dedup.maximumEntries)개 넘어 중단", "stopped after \(Dedup.maximumEntries) entries") : nil,
                             scan.changed > 0 ? t("읽는 중 바뀐 파일 \(scan.changed)개 제외", "\(scan.changed) files left out as they changed") : nil]
                            .compactMap { $0 }.joined(separator: ", ") + t(" · 이 부분의 파일은 목록에 없습니다.", " · files there are not listed."),
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Text(t("같은 파일 \(scan.groups.count)종 · 복제본으로 바꿀 수 있음 \(ready)개 · 휴지통을 비운 뒤 예상 \(amount(expected)) (미확정)",
                       "\(scan.groups.count) identical sets · \(ready) can become clones · about \(amount(expected)) once the Trash is emptied (not measured)"))
                    .font(.headline)
                ForEach(scan.groups, id: \.sha256) { g in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SHA-256 " + g.sha256.prefix(12) + " · " + amount(g.size)).font(.system(.callout, design: .monospaced))
                        ForEach(g.files, id: \.path) { f in
                            HStack(alignment: .firstTextBaseline) {
                                switch f.status {
                                case .keeper: Text(t("유지", "Kept")).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                                case .ready: Text(t("복제 가능", "Can clone")).foregroundStyle(.tint).frame(width: 64, alignment: .leading)
                                case .keep: Text(t("보존", "Stays")).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                                }
                                Text(name(f.path))
                                if case let .keep(why) = f.status {
                                    Text(why.map(reason).joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(t("독점 ", "alone ") + amount(f.alone)).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }.padding(10).background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
                Button(t("복제본으로 바꾸기 \(ready)개", "Make \(ready) clones"), action: apply).disabled(busy || ready == 0)
            }
            if let receipt {
                let helper = CompressReview(korean: korean, done: {})
                VStack(alignment: .leading, spacing: 4) {
                    Label(t("복제본으로 바꿈 \(receipt.done.count)개 · 휴지통을 비운 뒤 예상 ", "Cloned \(receipt.done.count) · expected once the Trash is emptied ")
                          + amount(receipt.expected), systemImage: "square.on.square").font(.headline)
                    if !receipt.done.isEmpty {
                        Text(t("바뀐 \(receipt.done.count)개의 이전 파일은 휴지통에 있습니다. 비우기 전에는 여유 공간이 늘지 않으며, 늘어난 양은 그때 다시 측정합니다.",
                               "The \(receipt.done.count) replaced files are in the Trash; free space grows only once it is emptied, and is measured then."))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(receipt.left, id: \.path) { l in
                        Text(name(l.path) + ": " + (l.originalAt == nil && l.changedAt == nil ? t("그대로 둠", "left as it was") : t("일부 실패", "partly failed"))
                             + " (" + l.why + ")").foregroundStyle(.orange)
                        ForEach(helper.recovery(l), id: \.self) { line in
                            Text(line).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }.padding(12).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            Spacer(minLength: 0)
        }.padding(34).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear { if let (f, s, r) = preset { folder = f; scan = s; receipt = r } }
    }
}
