import AppKit
import SwiftUI

/// Build caches under a folder the person picks, by tool and part. Products, results and sources are never listed;
/// a cache that is open, recently changed, shared or in a project a build tool is working in stays. A cache moves to
/// the Trash after a fresh check and comes back from the receipt; one the tool made again is marked and not counted
/// twice.
struct CacheReview: View {
    let korean: Bool
    let done: () -> Void
    var setMoving: (Bool) -> Void = { _ in }
    var preset: (URL, [CacheCandidate])?
    var presetSelection: String?

    @State private var folder: URL?
    @State private var candidates: [CacheCandidate] = []
    @State private var busy = false
    @State private var selected: String?
    @State private var message: String?
    @State private var receipt: CacheReceipt?
    @State private var restored: Bool?
    @State private var away: [Unrestored] = []
    @State private var counted: Int64?

    private func t(_ ko: String, _ en: String) -> String { korean ? ko : en }
    private func amount(_ n: Int64?) -> String {
        n.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? t("미상", "unknown")
    }

    func tool(_ c: BuildCache) -> String {
        switch c.tool {
        case .cargo: return "Cargo"
        case .swiftPM: return "SwiftPM"
        case .xcode: return "Xcode"
        }
    }

    func part(_ p: BuildCache.Part) -> String {
        switch p {
        case .incremental: return t("증분 컴파일", "Incremental")
        case .dependencies: return t("의존성 빌드", "Dependencies")
        case .buildScripts: return t("빌드 스크립트 출력", "Build script output")
        case .intermediates: return t("중간 파일", "Intermediates")
        case .index: return t("색인", "Index")
        case .moduleCache: return t("모듈·Clang 캐시", "Module and Clang cache")
        case .packageDownloads: return t("패키지 다운로드", "Package downloads")
        }
    }

    func reason(_ r: CacheCandidate.Reason) -> String {
        switch r {
        case .recentlyChanged: return t("10분 안에 바뀜", "Changed in the last 10 minutes")
        case .openFiles: return t("열린 파일이 있음", "A file in it is open")
        case .activeWork: return t("이 프로젝트에서 빌드 도구가 작업 중이거나 확인 불가", "A build tool works in this project, or that cannot be told")
        case .unchecked: return t("열린 파일을 확인하지 못함", "Open files could not be checked")
        case .shared: return t("다른 곳과 공유된 파일(하드 링크)", "Shares files with another place (hard links)")
        case .uniqueSource: return t("다시 받을 수 있는지 확인되지 않은 패키지 소스(변경·미추적·원격에 없는 커밋)",
                                     "Package sources not shown to come back as they are (changes, untracked files, unpushed commit)")
        case .holdsResults: return t("안에 시험 결과가 있음", "Test results inside")
        case .confirmedActivity: return t("최근 활동이 있다고 확인한 프로젝트라 남김", "Kept: you confirmed recent activity in this project")
        }
    }

    func held(_ h: ResultCleanup.Held) -> String {
        switch h {
        case .expired: return t("확인한 지 10분이 지났습니다. 다시 확인하세요.", "The check is over 10 minutes old. Check again.")
        case .gone: return t("이 캐시가 더 이상 없습니다.", "This cache is no longer there.")
        case .changed: return t("확인 뒤 캐시가 바뀌었습니다. 다시 확인하세요.", "The cache changed since the check. Check again.")
        case .notReady: return t("지금은 보존합니다. 다시 확인하세요.", "Kept for now. Check again.")
        case .moveFailed: return t("옮기지 못해 옮긴 폴더를 되돌렸습니다.", "A folder could not be moved; the ones moved were put back.")
        case .unreadable: return t("기록을 읽지 못해 아무것도 옮기지 않았습니다.", "The record could not be read; nothing was moved.")
        case .alreadyUsed: return t("이 승인은 이미 사용했습니다. 다시 확인하세요.", "This approval was already used. Check again.")
        case .wrongFolder: return t("다른 폴더입니다.", "A different folder.")
        case let .incomplete(first, _):
            return held(first) + " " + t("다만 아래 폴더는 되돌리지 못해 아직 휴지통에 있습니다.",
                                         "But the folders below could not be put back and are still in the Trash.")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = t("검사", "Inspect")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url
        refresh()
    }

    nonisolated static func candidates(in folder: URL, now: Date, activity: CacheActivity = .system,
                                       record: CacheRecord, eligible: (BuildCache) -> Bool = { _ in true }) -> [CacheCandidate] {
        BuildCaches.classify(BuildCaches.discover(in: folder).filter(eligible), now: now, activity: activity, record: record)
    }

    private func refresh() {
        guard let folder else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let record = (try? CacheLedger.standard.read())
            let rows = Self.candidates(in: folder, now: Date(), record: record ?? CacheRecord())
            DispatchQueue.main.async {
                candidates = rows
                counted = record?.countedOnce
                if record == nil { message = t("정리 기록을 읽지 못했습니다. 옮기지 않습니다.", "The cleanup record could not be read. Nothing will move.") }
                busy = false
            }
        }
    }

    private func move(_ c: CacheCandidate) {
        guard let folder else { return }
        let approval = CacheApproval(c.cache, now: Date())
        busy = true; setMoving(true); message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = CacheCleanup.run(approval, root: folder, now: Date())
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
                    : t("되돌리지 못한 폴더가 있습니다. 아래에서 위치를 확인하고 다시 시도하세요.",
                        "Some folders could not be put back. See where they are below, then try again.")
                refresh()
            }
        }
    }

    private func row(_ c: CacheCandidate) -> some View {
        let ready = c.status == .ready
        let why: [CacheCandidate.Reason] = { if case let .keep(r) = c.status { return r }; return [] }()
        return Button { selected = c.cache.id; message = nil } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: ready ? "checkmark.circle" : "lock").foregroundStyle(ready ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(tool(c.cache) + " · " + part(c.cache.part)).fontWeight(.medium)
                    Text(c.cache.project).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Text(ready ? t("휴지통으로 옮길 수 있음 · 다음 빌드 때 다시 만들어짐", "Can go to the Trash · made again on the next build")
                         : t("보존: ", "Kept: ") + why.map(reason).joined(separator: ", "))
                        .font(.callout).foregroundStyle(ready ? Color.accentColor : .secondary)
                    if c.regenerated {
                        Text(t("다시 생긴 캐시 · 회수 실적에 다시 넣지 않음", "Made again · not counted again as recovered"))
                            .font(.callout).foregroundStyle(.orange)
                    }
                }
                Spacer()
                Text(amount(c.cache.allocated)).monospacedDigit()
            }.padding(.vertical, 8).padding(.horizontal, 10)
                .background(selected == c.cache.id ? Color.accentColor.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func detail(_ c: CacheCandidate) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tool(c.cache) + " · " + part(c.cache.part)).font(.title2.bold())
            Text(t("프로젝트: ", "Project: ") + c.cache.project).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            ForEach(Array(zip(c.cache.folders, c.cache.items)), id: \.0) { f, item in
                HStack { Text(URL(fileURLWithPath: f).lastPathComponent).font(.system(.callout, design: .monospaced)); Spacer()
                    Text(amount(item.allocated)).monospacedDigit() }
            }
            Text(t("빌드 결과물(Products·실행 파일), 시험 결과, 소스는 목록에 넣지 않습니다.",
                   "Products, test results and sources are never listed."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if c.status == .ready {
                Text(t("휴지통에서 되돌릴 수 있습니다. 휴지통을 비우기 전에는 공간이 늘지 않고, 다음 빌드는 더 오래 걸립니다.",
                       "Recoverable from the Trash. No space is freed until the Trash is emptied, and the next build takes longer."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(t("다시 확인하고 휴지통으로", "Check again and move to Trash")) { move(c) }.disabled(busy)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Button(action: done) { Label(t("돌아가기", "Back"), systemImage: "chevron.left") }.disabled(busy)
                Spacer()
                Label("Disk Space  /  Developer", systemImage: "hammer").foregroundStyle(.secondary)
            }
            Divider()
            Text(t("빌드 캐시", "Build caches")).font(.largeTitle.bold())
            Text(t("고른 폴더에서 Cargo·SwiftPM·Xcode가 자기 표지로 남긴 캐시만 찾습니다. 열려 있거나, 10분 안에 바뀌었거나, 공유되었거나, 그 프로젝트에서 빌드 도구가 작업 중인 캐시는 보존합니다.",
                   "Finds only caches Cargo, SwiftPM and Xcode mark as theirs. Open, recently changed, shared caches and those of a project a build tool works in stay."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(folder == nil ? t("폴더 선택…", "Choose folder…") : t("다른 폴더…", "Another folder…"), action: choose).disabled(busy)
                if let folder { Text(folder.path).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                if busy { ProgressView().controlSize(.small) }
            }
            if let message { Text(message).foregroundStyle(.orange) }
            if let receipt {
                VStack(alignment: .leading, spacing: 8) {
                    Label(t("휴지통으로 옮김", "Moved to Trash"), systemImage: "trash").font(.headline)
                    Text(t("폴더 \(receipt.moved.count)개 · 할당량 ", "\(receipt.moved.count) folders · allocated ") + amount(receipt.allocated)
                         + (receipt.regenerated ? t(" · 다시 생긴 캐시라 회수 실적에 다시 넣지 않음", " · made again, not counted again") : ""))
                    Text(t("여유 공간 전 ", "Free before ") + amount(receipt.freeBefore) + t(", 후 ", ", after ") + amount(receipt.freeAfter)
                         + t(" · 측정 변화 ", " · measured change ") + amount(receipt.measuredChange)).foregroundStyle(.secondary)
                    if restored == true { Text(t("원래 자리로 되돌렸습니다.", "Put back where it was.")).foregroundStyle(Color.accentColor) }
                    else if restored == nil { Button(t("되돌리기", "Put back")) { putBack(receipt.moved, receipt: true) }.disabled(busy) }
                }.padding(14).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            if !away.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(away, id: \.item.trashed) { u in
                        Text(u.item.original + " → " + u.item.trashed).font(.system(.callout, design: .monospaced))
                    }
                    Button(t("다시 되돌리기", "Try putting back again")) { putBack(away.map(\.item), receipt: false) }.disabled(busy)
                }.padding(14).background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            if folder != nil {
                let ready = candidates.filter { $0.status == .ready }
                Text(t("옮길 수 있음 \(ready.count)개 · \(amount(ready.map(\.cache.allocated).reduce(0, +))) · 보존 \(candidates.count - ready.count)개",
                       "Can go: \(ready.count) · \(amount(ready.map(\.cache.allocated).reduce(0, +))) · Kept: \(candidates.count - ready.count)"))
                    .font(.headline)
                if let counted, counted > 0 {
                    Text(t("지금까지 휴지통으로 옮긴 캐시(같은 폴더는 한 번만): ", "Caches moved to the Trash so far (each folder once): ") + amount(counted))
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 20) {
                    let list = VStack(spacing: 2) { ForEach(candidates, id: \.cache.id) { row($0) } }
                    Group { if preset == nil { ScrollView { list } } else { list } }.frame(minWidth: 380, maxWidth: .infinity)
                    Divider()
                    Group {
                        if let c = candidates.first(where: { $0.cache.id == selected }) { detail(c) }
                        else { Text(t("캐시를 고르세요.", "Choose a cache.")).foregroundStyle(.secondary) }
                    }.frame(width: 360, alignment: .topLeading)
                }
            }
            Spacer(minLength: 0)
        }.padding(34).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear { if let (url, rows) = preset { folder = url; candidates = rows; selected = presetSelection } }
    }
}
