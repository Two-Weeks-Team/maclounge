import AppKit
import CryptoKit
import Darwin
import SwiftUI

enum DuplicateReviewError: Error {
    case unsafe, mismatch, attributesPending, changed, confirmationRequired
}

private struct DuplicateIdentity: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modified: timespec
    let changed: timespec
    let mode: mode_t
    let owner: uid_t
    let group: gid_t
    let links: nlink_t
    let flags: UInt32
    init(_ value: stat) {
        device = value.st_dev; inode = value.st_ino; size = value.st_size
        modified = value.st_mtimespec; changed = value.st_ctimespec
        mode = value.st_mode; owner = value.st_uid; group = value.st_gid
        links = value.st_nlink; flags = value.st_flags
    }
    static func == (a: Self, b: Self) -> Bool {
        a.device == b.device && a.inode == b.inode && a.size == b.size &&
        a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec &&
        a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec &&
        a.mode == b.mode && a.owner == b.owner && a.group == b.group &&
        a.links == b.links && a.flags == b.flags
    }
}

struct DuplicatePair {
    let keeper: URL
    let discard: URL
    let bytes: Int64
    private let root: URL
    private let keeperIdentity: DuplicateIdentity
    private let discardIdentity: DuplicateIdentity
    private let digest: Data
    private let attributes: [String: Data]

    func modified(keeping: Bool) -> Date {
        let stamp = keeping ? keeperIdentity.modified : discardIdentity.modified
        return Date(timeIntervalSince1970: Double(stamp.tv_sec) + Double(stamp.tv_nsec) / 1e9)
    }

    static var downloads: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads") }
    private static let extensions: Set<String> = ["txt", "md", "log", "csv", "json", "pdf", "png", "jpg", "jpeg", "zip"]

    private static func openFile(_ url: URL, root: URL) throws -> Int32 {
        guard url.isFileURL, url.standardizedFileURL == url,
              url.deletingLastPathComponent().path == root.path,
              root.standardizedFileURL.path == root.resolvingSymlinksInPath().path,
              !url.lastPathComponent.hasPrefix("."), extensions.contains(url.pathExtension.lowercased()),
              !root.pathComponents.contains(where: { component in
                  ["CloudStorage", "Mobile Documents", "Dropbox", "OneDrive", "Google Drive"].contains(component)
              }) else { throw DuplicateReviewError.unsafe }
        let values = try url.resourceValues(forKeys: [.isUbiquitousItemKey, .volumeIsLocalKey, .isAliasFileKey])
        guard values.volumeIsLocal == true, values.isUbiquitousItem != true,
              values.isAliasFile != true else { throw DuplicateReviewError.unsafe }
        let parent = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { throw DuplicateReviewError.unsafe }
        defer { close(parent) }
        var directory = stat()
        guard fstat(parent, &directory) == 0, directory.st_uid == getuid(), directory.st_flags == 0,
              directory.st_mode & 0o022 == 0 else { throw DuplicateReviewError.unsafe }
        let fd = openat(parent, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw DuplicateReviewError.unsafe }
        do {
            let value = try identity(fd)
            guard value.device == directory.st_dev else { throw DuplicateReviewError.unsafe }
            return fd
        } catch { close(fd); throw error }
    }

    private static func identity(_ fd: Int32) throws -> DuplicateIdentity {
        var value = stat()
        guard fstat(fd, &value) == 0, value.st_mode & S_IFMT == S_IFREG,
              value.st_mode & 0o7111 == 0, value.st_uid == getuid(), value.st_nlink == 1,
              value.st_flags == 0, value.st_size > 0, value.st_size <= 512 * 1024 * 1024 else {
            throw DuplicateReviewError.unsafe
        }
        errno = 0
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
            guard errno == ENOENT else { throw DuplicateReviewError.unsafe }
            return DuplicateIdentity(value)
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        guard acl_valid(acl) == 0,
              acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) != 0 else { throw DuplicateReviewError.unsafe }
        return DuplicateIdentity(value)
    }

    static func xattrs(_ fd: Int32) throws -> [String: Data] {
        let size = flistxattr(fd, nil, 0, 0)
        guard size >= 0, size <= 64 * 1024 else { throw DuplicateReviewError.unsafe }
        if size == 0 { return [:] }
        var buffer = [CChar](repeating: 0, count: size)
        guard flistxattr(fd, &buffer, size, 0) == size else { throw DuplicateReviewError.changed }
        let names = buffer.split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        var result: [String: Data] = [:]
        var total = 0
        for name in names {
            guard !name.lowercased().contains("fileprovider"), !name.lowercased().contains("cloud"),
                  !name.lowercased().contains("ubiquity") else { throw DuplicateReviewError.unsafe }
            let count = fgetxattr(fd, name, nil, 0, 0, 0)
            total += max(0, count)
            guard count >= 0, count <= 1024 * 1024, total <= 4 * 1024 * 1024 else { throw DuplicateReviewError.unsafe }
            var data = Data(count: count)
            let readCount = data.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, count, 0, 0) }
            guard readCount == count else { throw DuplicateReviewError.changed }
            result[name] = data
        }
        return result
    }

    static func inspect(keeper: URL, discard: URL, root: URL = downloads) throws -> DuplicatePair {
        guard keeper != discard else { throw DuplicateReviewError.unsafe }
        let a = try openFile(keeper, root: root)
        defer { close(a) }
        let b = try openFile(discard, root: root)
        defer { close(b) }
        let first = try identity(a), second = try identity(b)
        guard first.device == second.device, first.inode != second.inode,
              first.size == second.size, first.mode == second.mode, first.group == second.group else {
            throw DuplicateReviewError.mismatch
        }
        let attrs = try xattrs(a)
        guard attrs == (try xattrs(b)) else { throw DuplicateReviewError.attributesPending }
        var hasher = SHA256()
        var remaining = first.size
        var left = [UInt8](repeating: 0, count: 1024 * 1024)
        var right = left
        while remaining > 0 {
            let count = min(left.count, Int(remaining))
            let na = Darwin.read(a, &left, count), nb = Darwin.read(b, &right, count)
            guard na == count, nb == count, left.prefix(count).elementsEqual(right.prefix(count)) else {
                throw DuplicateReviewError.mismatch
            }
            hasher.update(data: Data(left.prefix(count)))
            remaining -= off_t(count)
        }
        guard try identity(a) == first, try identity(b) == second,
              try xattrs(a) == attrs, try xattrs(b) == attrs else { throw DuplicateReviewError.changed }
        let aa = try openFile(keeper, root: root)
        defer { close(aa) }
        let bb = try openFile(discard, root: root)
        defer { close(bb) }
        guard try identity(aa) == first, try identity(bb) == second else { throw DuplicateReviewError.changed }
        return DuplicatePair(keeper: keeper, discard: discard, bytes: Int64(first.size), root: root,
                             keeperIdentity: first, discardIdentity: second,
                             digest: Data(hasher.finalize()), attributes: attrs)
    }

    // NSOpenPanel can finish recording access attributes after it returns.
    // Only retry the initial, read-only preview on its background queue.
    static func afterSelection(_ compare: () throws -> DuplicatePair) throws -> DuplicatePair {
        for delay in [0.15, 0.35] {
            do { return try compare() }
            catch DuplicateReviewError.attributesPending, DuplicateReviewError.changed {
                Thread.sleep(forTimeInterval: delay)
            }
        }
        return try compare()
    }

    func moveToTrash(confirmed: Bool, mover: (URL) throws -> URL = TrashMove.recycle) throws -> URL {
        guard confirmed else { throw DuplicateReviewError.confirmationRequired }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<URL, Error>?
        // 협력하는 문서 앱의 쓰기를 조율한다. 파일 경로를 사용하는 모든 프로세스를 탐지하지는 않는다.
        coordinator.coordinate(readingItemAt: keeper, options: [], writingItemAt: discard,
                               options: .forMoving, error: &coordinationError) { keepURL, discardURL in
            result = Result {
                guard keepURL.path == keeper.path, discardURL.path == discard.path else {
                    throw DuplicateReviewError.changed
                }
                let latest = try Self.inspect(keeper: keepURL, discard: discardURL, root: root)
                guard latest.keeperIdentity == keeperIdentity, latest.discardIdentity == discardIdentity,
                      latest.digest == digest, latest.attributes == attributes else { throw DuplicateReviewError.changed }
                func keeperIntact() -> Bool {
                    guard let fd = try? Self.openFile(keepURL, root: root) else { return false }
                    defer { close(fd) }
                    return (try? Self.identity(fd)) == keeperIdentity
                }
                let target = try TrashMove.perform(discardURL, volume: discardIdentity.device,
                                                   inode: discardIdentity.inode, size: bytes,
                                                   changed: discardIdentity.changed, digest: digest,
                                                   attributes: attributes, keeperIntact: keeperIntact,
                                                   didMove: { coordinator.item(at: discardURL, didMoveTo: $0) },
                                                   mover: mover)
                guard keeperIntact() else { throw TrashMove.Failure.inspectTrash(target) }
                return target
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw DuplicateReviewError.changed }
        return try result.get()
    }
}

struct DuplicateReview: View {
    let korean: Bool
    let done: () -> Void
    var setMoving: (Bool) -> Void = { _ in }
    @State private var keeper: URL?
    @State private var discard: URL?
    @State private var pair: DuplicatePair?
    @State private var confirmed = false
    @State private var working = false
    @State private var message: String?
    @State private var moved: URL?
    @Environment(\.colorScheme) private var scheme
    private var accent: Color { scheme == .dark ? Color(red: 0.38, green: 0.84, blue: 0.74) : Color(red: 0.01, green: 0.39, blue: 0.33) }
    private func t(_ ko: String, _ en: String) -> String { korean ? ko : en }

    private func choose(keeping: Bool) {
        let panel = NSOpenPanel()
        panel.directoryURL = DuplicatePair.downloads
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.title = keeping ? t("보존할 다운로드 선택", "Choose the download to keep") : t("휴지통으로 옮길 사본 선택", "Choose the copy to move to Trash")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if keeping { keeper = url } else { discard = url }
        pair = nil; confirmed = false; message = nil
        guard let keeper, let discard else { return }
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try DuplicatePair.afterSelection { try DuplicatePair.inspect(keeper: keeper, discard: discard) }
            }
            DispatchQueue.main.async {
                working = false
                switch result {
                case .success(let value): pair = value
                case .failure: message = t("안전하게 대조할 수 없습니다. 파일 내용·속성이 다르거나 지원 범위 밖입니다. 원본은 유지됩니다.", "The files differ in content or attributes, or are outside the supported scope. Both files remain in place.")
                }
            }
        }
    }

    private func move() {
        guard let pair, confirmed, !working else { return }
        setMoving(true)
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try pair.moveToTrash(confirmed: true) }
            DispatchQueue.main.async {
                working = false; confirmed = false
                setMoving(false)
                switch result {
                case .success(let url): moved = url
                case .failure(TrashMove.Failure.inspectTrash(let path)):
                    self.pair = nil
                    message = t("이동 결과를 확인할 수 없습니다. 원래 위치와 그 옆의 MacLounge Recovery 폴더, 휴지통을 확인하세요. ", "Move unverified. Check the original location, the adjacent MacLounge Recovery folder and Trash. ") + path.path
                case .failure:
                    self.pair = nil
                    message = t("재검증 또는 휴지통 이동에 실패했습니다. Finder에서 두 파일의 현재 위치를 확인하세요.", "Revalidation or the Trash operation failed. Check the current location of both files in Finder.")
                }
            }
        }
    }

    private func fileRow(keeping: Bool) -> some View {
        let url = keeping ? keeper : discard
        return HStack(spacing: 18) {
            Image(systemName: keeping ? "checkmark.shield" : "doc.on.doc").font(.system(size: 25)).foregroundStyle(accent).frame(width: 34)
            VStack(alignment: .leading, spacing: 6) {
                Text(keeping ? t("보존할 파일", "File to keep") : t("휴지통으로 옮길 사본", "Copy to move to Trash")).font(.headline)
                Text(url?.lastPathComponent ?? t("선택하지 않음", "No file selected")).font(.system(size: 15))
                if let url { Text(url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                if let pair {
                    let date = pair.modified(keeping: keeping).formatted(date: .abbreviated, time: .standard)
                    Text(t("수정일 ", "Modified ") + date).font(.callout)
                }
            }
            Spacer()
            Button(t("파일 선택", "Choose file")) { choose(keeping: keeping) }.disabled(working || moved != nil)
        }.padding(20).background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Button(action: done) { Label(t("돌아가기", "Back"), systemImage: "chevron.left") }.disabled(working)
                Spacer()
                Text(t("다운로드 사본 정리", "Review duplicate downloads")).font(.headline)
                Spacer()
                Text(t("영구 삭제 없음", "No permanent deletion")).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
            Text(t("남길 파일부터 선택하세요.", "Choose the file you want to keep.")).font(.system(size: 30, weight: .semibold))
            Text(t("다운로드 폴더 바로 아래의 파일 두 개를 대조합니다. 내용과 속성이 같아도 다른 앱이 파일 경로를 사용할 수 있습니다.", "Compare two files directly in your Downloads folder. Apps may rely on a particular path even when the content and attributes match."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            fileRow(keeping: true)
            fileRow(keeping: false)
            if working { HStack { ProgressView().controlSize(.small); Text(t("내용과 속성을 확인하고 있습니다…", "Checking content and attributes…")) } }
            if let message { Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            if let moved {
                Label(t("사본 한 개를 휴지통으로 옮겼습니다. 보존할 파일은 유지됩니다.", "One copy was moved to Trash. The file you chose to keep remains in place."), systemImage: "checkmark.circle").foregroundStyle(accent)
                Text(moved.lastPathComponent).font(.headline).textSelection(.enabled)
                Text(t("복원하려면 휴지통에서 위 파일을 다운로드 폴더로 드래그하세요. 같은 이름의 파일이 있으면 두 파일을 모두 유지하세요.", "To restore, drag this file from Trash to Downloads. If the name is already in use, keep both files.")).foregroundStyle(.secondary)
            } else if let pair {
                Label(t("내용과 권한, 확장 속성이 일치합니다", "Content, permissions and extended attributes match"), systemImage: "checkmark.circle").foregroundStyle(accent)
                Text(ByteCountFormatter.string(fromByteCount: pair.bytes, countStyle: .file) + t(" 사본 · 이동 직전에 두 파일을 다시 검사합니다.", " copy · Both files are checked again before the move.")).font(.caption).foregroundStyle(.secondary)
                Toggle(t("보존할 파일과 다른 앱의 경로 의존성을 확인했습니다.", "I checked the file to keep and whether another app needs this copy’s path."), isOn: $confirmed).disabled(working)
            }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(t("확보한 공간 0 B", "Space reclaimed 0 B")).font(.headline)
                    Text(t("휴지통도 디스크 공간을 사용합니다. 이 앱은 휴지통을 비우지 않습니다.", "Trash still occupies disk space. This app does not empty it.")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if moved != nil { Button(t("완료", "Done"), action: done).buttonStyle(.borderedProminent).tint(accent) }
                else { Button(t("사본을 휴지통으로 이동", "Move copy to Trash"), action: move).buttonStyle(.borderedProminent).tint(accent).disabled(pair == nil || !confirmed || working) }
            }
        }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity).background(scheme == .dark ? Color(red: 0.085, green: 0.10, blue: 0.11) : .white)
    }
}
