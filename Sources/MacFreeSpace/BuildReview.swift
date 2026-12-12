import SwiftUI

struct BuildReview: View {
    let korean: Bool
    let done: () -> Void
    @State private var copies: [BuildCopy] = []
    @State private var selected: BuildCopy?
    @State private var busy = true
    @State private var message: String?
    @State private var receipt: (BuildCopy, Int64?, Int64?)?
    private func t(_ ko: String, _ en: String) -> String { korean ? ko : en }
    private func amount(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    private func refresh() {
        busy = true; selected = nil; receipt = nil; message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let items = try? BuildCopy.discover()
            DispatchQueue.main.async {
                if items == nil { message = t("임시 폴더를 확인할 수 없습니다.", "Temporary folder unavailable.") }
                copies = items ?? []
                busy = false
            }
        }
    }

    private func confirm(_ item: BuildCopy) {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let before = DiskUsage.current()?.free
            let result = Result { try item.execute() }
            let after = DiskUsage.current()?.free
            DispatchQueue.main.async {
                selected = nil; copies = []; busy = false
                switch result {
                case .success: receipt = (item, before, after)
                case .failure(BuildCopy.Failure.busy):
                    message = t("사용 중이거나 상태를 확인하지 못했습니다. 정리를 중단했습니다.", "A file may be in use. Cleanup stopped.")
                case .failure(BuildCopy.Failure.recovery(let path)):
                    message = t("원래 위치에 돌려놓을 수 없어 이 경로에 보존했습니다. ", "Kept at the following path because rollback failed. ") + path.path
                case .failure: message = t("파일이 바뀌었거나 접근할 수 없어 중단했습니다.", "A file changed or became unavailable. Cleanup stopped.")
                }
            }
        }
    }
    private func location(_ label: String, _ entry: BuildCopy.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.headline)
            Text(entry.url.path).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Button(action: done) { Label(t("돌아가기", "Back"), systemImage: "chevron.left") }.disabled(busy)
                Spacer()
                Label("Disk Space  /  Developer", systemImage: "hammer").foregroundStyle(.secondary)
            }
            Divider()
            Text(t("테스트 빌드 정리", "Clean test builds")).font(.largeTitle.bold())
            Text(t("Disk Space의 자체 테스트 실행 파일만 비교합니다. 같은 내용의 최신 사본은 보존합니다.",
                   "Only Disk Space’s own test binaries are compared. The newest matching copy stays in place."))
                .foregroundStyle(.secondary)
            if busy {
                ProgressView(t("파일 상태 확인 중", "Checking files"))
            } else if let (item, before, after) = receipt {
                Label(t("이전 사본 1개를 삭제했습니다", "Removed one earlier copy"), systemImage: "checkmark.circle.fill").font(.title2).foregroundStyle(.tint)
                location(t("보존한 파일", "Retained file"), item.keep)
                Divider()
                Text(t("처리한 파일 크기 ", "File size ") + amount(item.remove.size))
                if let before, let after {
                    Text(t("디스크 여유 공간 ", "Disk free ") + "\(before.formatted()) B  →  \(after.formatted()) B").monospacedDigit()
                }
                Text(t("디스크 전체의 변화에는 다른 앱의 작업도 포함됩니다.", "The change in free space includes activity from other apps.")).foregroundStyle(.secondary)
                Button(t("다시 확인", "Check again"), action: refresh)
            } else if let item = selected {
                location(t("유지할 최신 사본", "Keep the newest copy"), item.keep)
                location(t("삭제할 이전 사본", "Remove this older copy"), item.remove)
                Text(t("SHA-256이 같습니다. 실행 직전 내용을 다시 대조합니다. 휴지통을 거치지 않으며, 필요하면 보존한 파일을 복사해 복구할 수 있습니다.",
                       "SHA-256 matches. Contents will be checked again. Removal bypasses Trash. To recover, copy the retained file back."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(t("취소", "Cancel")) { selected = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(t("이전 사본 영구 삭제", "Permanently remove older copy") + " · " + amount(item.remove.size), role: .destructive) {
                        confirm(item)
                    }.controlSize(.large)
                }
            } else if let message {
                Text(message).textSelection(.enabled)
                Button(t("다시 확인", "Check again"), action: refresh)
            } else if copies.isEmpty {
                Label(t("정리할 중복 실행 파일이 없습니다.", "No duplicate test binaries found."), systemImage: "checkmark.circle")
            } else {
                Text(t("이전 사본 \(copies.count)개 · 한 번에 한 항목씩 확인합니다.", "\(copies.count) older copies · Review one file at a time.")).font(.headline)
                ScrollView {
                    ForEach(copies) { copy in
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(copy.remove.url.lastPathComponent).font(.headline)
                                Text(copy.remove.url.deletingLastPathComponent().lastPathComponent).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(amount(copy.remove.size)).monospacedDigit()
                            Button(t("검토", "Review") + " · " + copy.remove.url.lastPathComponent) { selected = copy }
                        }.padding(.vertical, 8)
                        Divider()
                    }
                }
            }
            Spacer(minLength: 0)
        }.padding(36).frame(maxWidth: 920, maxHeight: .infinity, alignment: .topLeading).onAppear(perform: refresh)
    }
}
