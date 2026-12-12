import SwiftUI

struct BuildReview: View {
    let korean: Bool
    let done: () -> Void
    var setMoving: (Bool) -> Void = { _ in }
    @State private var copies: [BuildCopy] = []
    @State private var selected: BuildCopy?
    @State private var busy = true
    @State private var message: String?
    @State private var receipt: (BuildCopy, URL, Int64?, Int64?)?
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
        setMoving(true)
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let before = DiskUsage.current()?.free
            let result: Result<URL, Error> = Result { try item.execute() }
            let after = DiskUsage.current()?.free
            DispatchQueue.main.async {
                finish(item, result: result, before: before, after: after)
            }
        }
    }

    private func finish(_ item: BuildCopy, result: Result<URL, Error>, before: Int64?, after: Int64?) {
        selected = nil; copies = []; busy = false
        setMoving(false)
        switch result {
        case .success(let destination): receipt = (item, destination, before, after)
        case .failure(BuildCopy.Failure.busy):
            message = t("사용 중이거나 상태를 확인하지 못했습니다. 정리를 중단했습니다.", "A file may be in use. Cleanup stopped.")
        case .failure(TrashMove.Failure.inspectTrash(let path)):
            let reason = t("이동 결과를 확인할 수 없습니다. 원래 위치와 그 옆의 MacLounge Recovery 폴더, 휴지통을 확인하세요. ", "Move unverified. Check the original location, the adjacent MacLounge Recovery folder and Trash. ")
            let original = t("이동 전 위치 ", "Original location ") + item.remove.url.path
            let kept = t("보존 대상 ", "File to keep ") + item.keep.url.path
            message = [reason + path.path, original, kept].joined(separator: "\n")
        case .failure: message = t("파일이 바뀌었거나 접근할 수 없어 중단했습니다.", "A file changed or became unavailable. Cleanup stopped.")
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
            Text(t("Disk Space 테스트 패턴과 일치하는 임시 파일입니다. 출처를 확인하세요. 최신 사본은 보존합니다.",
                   "These temporary files match Disk Space test patterns. Check their origin. The newest copy stays in place."))
                .foregroundStyle(.secondary)
            if busy {
                ProgressView(t("파일 상태 확인 중", "Checking files"))
            } else if let (item, destination, before, after) = receipt {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Label(t("이전 사본 1개를 휴지통으로 옮겼습니다", "Moved one earlier copy to Trash"), systemImage: "checkmark.circle.fill").font(.title2).foregroundStyle(.tint)
                        location(t("보존한 파일", "Retained file"), item.keep)
                        location(t("이동 전 위치", "Original location"), item.remove)
                        Text(t("휴지통의 파일명 ", "Filename in Trash ") + destination.lastPathComponent)
                            .font(.headline).textSelection(.enabled)
                        Text(t("복원하려면 휴지통에서 원래 폴더로 드래그하세요. 기존 파일을 덮어쓰지 마세요.", "To restore, drag the file from Trash to its original folder without replacing any existing file.")).foregroundStyle(.secondary)
                        Divider()
                        Text(t("처리한 파일 크기 ", "File size ") + amount(item.remove.size))
                        if let before, let after {
                            Text(t("디스크 여유 공간 ", "Disk free ") + "\(before.formatted()) B  →  \(after.formatted()) B").monospacedDigit()
                        }
                        Text(t("디스크 전체의 변화에는 다른 앱의 작업도 포함됩니다.", "The change in free space includes activity from other apps.")).foregroundStyle(.secondary)
                        Button(t("다시 확인", "Check again"), action: refresh)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let item = selected {
                location(t("유지할 최신 사본", "Keep the newest copy"), item.keep)
                location(t("휴지통으로 옮길 사본", "Move this older copy to Trash"), item.remove)
                Text(t("SHA-256이 같습니다. 실행 직전 내용을 다시 대조합니다. 휴지통을 비우기 전에는 복구할 수 있습니다.",
                       "SHA-256 matches. Contents will be checked again. Recover the file from Trash before emptying it."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(t("취소", "Cancel")) { selected = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(t("이전 사본 휴지통으로 이동", "Move older copy to Trash") + " · " + amount(item.remove.size), role: .destructive) {
                        confirm(item)
                    }.controlSize(.large)
                }
            } else if let message {
                Text(message).textSelection(.enabled)
                Button(t("다시 확인", "Check again"), action: refresh)
            } else if copies.isEmpty {
                Label(t("확인된 중복 테스트 빌드가 없습니다.", "No verified duplicate test builds."), systemImage: "info.circle")
                Text(t("읽을 수 없거나 조건에 맞지 않는 파일은 제외합니다.", "Unreadable and unsupported files are skipped."))
                    .foregroundStyle(.secondary)
                Button(t("다시 확인", "Check again"), action: refresh)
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
