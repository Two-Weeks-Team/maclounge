import AppKit
import SwiftUI

/// Virtual machine disks: which tool owns each, the size the guest sees and what the host holds. Cleaning inside a
/// guest cannot be undone from here, so the app only guides it: it records the guest before, and after the person
/// cleans it compares images, containers, power state and the host's measured space. It never changes a disk file,
/// starts, stops or prunes anything.
struct VMReview: View {
    let korean: Bool
    let done: () -> Void
    var preset: ([VMDisk], GuestSnapshot?, GuestSnapshot?)?

    @State private var disks: [VMDisk] = []
    @State private var selected: String?
    @State private var before: GuestSnapshot?
    @State private var after: GuestSnapshot?
    @State private var busy = false

    private func t(_ ko: String, _ en: String) -> String { korean ? ko : en }
    private func amount(_ n: Int64?) -> String {
        n.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? t("미상", "unknown")
    }
    private func change(_ n: Int64?) -> String {
        guard let n else { return t("미상", "unknown") }
        return (n > 0 ? "+" : n < 0 ? "−" : "") + amount(abs(n))
    }

    func tool(_ d: VMDisk) -> String {
        switch d.tool {
        case .docker: return "Docker Desktop"
        case .tart: return "Tart"
        case .lima: return "Lima"
        case .utm: return "UTM"
        case .unknown: return t("소유 도구 미상", "Owner unknown")
        }
    }

    func steps(_ d: VMDisk) -> [String] {
        switch d.tool {
        case .docker:
            return [t("Docker에서 실행 중인 빌드·시험이 없는지 확인하고 ‘정리 전 기록’을 누릅니다.",
                      "Check that no build or test runs in Docker, then press Record before."),
                    t("이미지와 컨테이너는 두고 빌드 캐시만 정리합니다. 이 디스크의 Docker를 가리키도록 소켓을 지정한 명령: ",
                      "Clean only the build cache, keeping images and containers, with the command pinned to this disk's Docker: ")
                        + "docker " + GuestCheck.Desktop.current.host.joined(separator: " ") + " builder prune",
                    t("Docker Desktop이 비운 블록을 호스트에 돌려줄 때까지 잠시 기다립니다.",
                      "Wait a little while Docker Desktop hands the freed blocks back to the Mac."),
                    t("처음과 같은 전원 상태로 두고 ‘정리 후 측정’을 누릅니다.", "Leave it on or off as it was, then press Measure after.")]
        case .tart, .lima, .utm:
            return [t("이 가상 머신을 쓰는 작업이 없는지 확인하고 ‘정리 전 기록’을 누릅니다.",
                      "Check that nothing uses this machine, then press Record before."),
                    t("게스트 안에서 패키지·빌드 캐시를 정리합니다.", "Inside the guest, clean package and build caches."),
                    t("도구가 지원하면 게스트에서 fstrim으로 빈 블록을 돌려줍니다.",
                      "Where the tool supports it, run fstrim in the guest to hand free blocks back."),
                    t("처음과 같은 전원 상태로 두고 ‘정리 후 측정’을 누릅니다.", "Leave it on or off as it was, then press Measure after.")]
        case .unknown:
            return [t("소유 도구를 확인하기 전에는 측정만 합니다.", "Until its owner is known, only measure it.")]
        }
    }

    private func load() {
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let found = VMDisks.known(home: FileManager.default.homeDirectoryForCurrentUser)
            DispatchQueue.main.async { disks = found; busy = false }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = t("검사", "Inspect")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let found = VMDisks.find(in: url)
            DispatchQueue.main.async {
                disks += found.filter { f in !disks.contains { $0.path == f.path } }
                busy = false
            }
        }
    }

    private func snap(_ d: VMDisk, first: Bool) {
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let s = GuestCheck.snapshot(d)
            DispatchQueue.main.async {
                if first { before = s; after = nil } else { after = s }
                busy = false
            }
        }
    }

    private func power(_ s: GuestSnapshot) -> String {
        switch s.running {
        case true?: return t("켜짐(소유 도구가 디스크를 엶)", "On (its tool holds the disk)")
        case false?: return t("꺼짐(디스크를 연 프로세스 없음)", "Off (no process holds the disk)")
        case nil:
            let by = (s.openBy ?? []).joined(separator: ", ")
            return by.isEmpty ? t("확인 불가", "Could not tell") : t("확인 불가 · 연 프로세스: ", "Could not tell · held by: ") + by
        }
    }

    /// The cleanup steps are shown only once the guest was read well enough to compare afterwards.
    private func blocked(_ d: VMDisk) -> String? {
        guard let before else { return nil }
        if before.replaced || after?.replaced == true {
            return t("선택한 뒤 이 위치의 디스크 파일이 다른 파일로 바뀌었습니다. 비교하지 않으니 ‘폴더에서 찾기’로 다시 고르세요.",
                     "The disk file here was replaced after it was chosen. Nothing is compared; find it again.")
        }
        guard before.disk?.path == d.path else { return nil }
        if d.tool == .docker && before.listsFailed {
            return t("Docker가 이미지나 컨테이너 목록을 주지 않았습니다. 정리하지 말고 Docker 상태부터 확인하세요.",
                     "Docker did not list its images or containers. Do not clean anything; check Docker first.")
        }
        if d.tool == .docker && before.images == nil {
            return t("이 디스크가 지금 Docker CLI가 쓰는 Docker Desktop의 것인지, 켜져 있는지 확인되지 않아 목록을 읽지 않았습니다. 정리 결과를 대조할 수 없으니 정리하지 마세요.",
                     "This disk was not shown to be the running Docker Desktop the Docker CLI talks to, so nothing was listed. A cleanup could not be checked; do not clean.")
        }
        return nil
    }

    @ViewBuilder private func snapshotCard(_ s: GuestSnapshot, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(t("전원: ", "Power: ") + power(s) + " · " + t("호스트 할당 ", "On the Mac ") + amount(s.disk?.allocated)
                 + " · " + t("볼륨 여유 ", "Volume free ") + amount(s.free))
            if let images = s.images, let containers = s.containers {
                Text(t("이미지 \(images.count)개 · 컨테이너 \(containers.count)개", "\(images.count) images · \(containers.count) containers"))
            } else if s.listsFailed {
                Label(t("Docker 목록 실패", "Docker did not list"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            ForEach(Array((s.usage ?? []).enumerated()), id: \.offset) { _, line in
                Text(line.joined(separator: "  ")).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
    }

    private func mark(_ s: GuestComparison.Same, _ what: String) -> some View {
        let (icon, color, word): (String, Color, String) = {
            switch s {
            case .same: return ("checkmark.circle", .accentColor, t("같음", "same"))
            case .different: return ("exclamationmark.triangle", .orange, t("달라짐", "changed"))
            case .unknown: return ("questionmark.circle", .secondary, t("확인 불가", "not known"))
            }
        }()
        return Label(what + ": " + word, systemImage: icon).foregroundStyle(color)
    }

    @ViewBuilder private func detail(_ d: VMDisk) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tool(d) + " · " + d.name).font(.title2.bold())
            Text(d.path).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            Text(t("게스트가 보는 크기 ", "Size the guest sees ") + amount(d.logical) + " · " + t("호스트 할당 ", "On the Mac ")
                 + amount(d.allocated))
            Text(t("이 앱은 가상 디스크 파일을 바꾸거나 옮기지 않고, 게스트를 켜거나 끄거나 정리하지 않습니다. 게스트 안의 정리는 되돌릴 수 없어 순서만 안내합니다.",
                   "This app never changes or moves a virtual disk, and never starts, stops or cleans a guest. Cleaning inside a guest cannot be undone, so it is only guided."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let why = blocked(d) {
                Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else {
                let all = steps(d)
                ForEach(Array((before?.disk?.path == d.path ? all : Array(all.prefix(1))).enumerated()), id: \.offset) { i, step in
                    Text("\(i + 1). " + step).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button(t("정리 전 기록", "Record before")) { snap(d, first: true) }.disabled(busy)
                Button(t("정리 후 측정", "Measure after")) { snap(d, first: false) }.disabled(busy || before == nil)
            }
            if let before, before.disk?.path == d.path { snapshotCard(before, t("정리 전", "Before")) }
            if let before, let after, after.disk?.path == d.path || after.disk == nil {
                snapshotCard(after, t("정리 후", "After"))
                let c = GuestCheck.compare(before, after)
                VStack(alignment: .leading, spacing: 4) {
                    mark(c.images, t("이미지", "Images"))
                    mark(c.containers, t("컨테이너", "Containers"))
                    mark(c.power, t("전원 상태", "Power state"))
                    if !c.sameDisk { Label(t("같은 디스크 파일이 아닙니다", "Not the same disk file"), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange) }
                    Text(t("호스트 할당 변화 ", "Change on the Mac ") + change(c.allocatedChange) + " · " + t("볼륨 여유 변화 ", "Free space change ")
                         + change(c.freeChange)).monospacedDigit()
                    switch c.verdict {
                    case .kept: Text(t("이미지·컨테이너·전원 상태가 그대로입니다.", "Images, containers and power state are as they were."))
                        .foregroundStyle(Color.accentColor)
                    case .changed: Text(t("처음과 다른 점이 있습니다. 위 항목을 확인하세요.", "Something differs from before; check the items above."))
                        .foregroundStyle(.orange)
                    case .unknown: Text(t("게스트 안의 보존 여부는 확인할 수 없습니다. 크기만 측정했습니다.",
                                          "Whether the guest kept everything could not be checked; only sizes were measured."))
                        .foregroundStyle(.orange)
                    }
                    Text(t("볼륨 여유 변화는 같은 볼륨일 때만 보이며, 같은 시간의 다른 작업도 섞입니다.",
                           "Free space change shows only on the same volume, and other work there moves it too."))
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(12).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Button(action: done) { Label(t("돌아가기", "Back"), systemImage: "chevron.left") }.disabled(busy)
                Spacer()
                Label("Disk Space  /  Developer", systemImage: "shippingbox").foregroundStyle(.secondary)
            }
            Divider()
            Text(t("가상 머신 디스크", "Virtual machine disks")).font(.largeTitle.bold())
            Text(t("Docker Desktop·Tart·Lima·UTM이 자기 자리에 둔 디스크와 고른 폴더의 큰 디스크 이미지를 읽기만 합니다.",
                   "Reads, and only reads, the disks Docker Desktop, Tart, Lima and UTM keep in their places, and large disk images in a folder you choose."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(t("폴더에서 찾기…", "Find in a folder…"), action: choose).disabled(busy)
                if busy { ProgressView().controlSize(.small) }
            }
            if disks.isEmpty && !busy { Text(t("찾은 가상 디스크가 없습니다.", "No virtual disks found.")).foregroundStyle(.secondary) }
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 2) {
                    ForEach(disks, id: \.path) { d in
                        Button { selected = d.path; if before?.disk?.path != d.path { before = nil; after = nil } } label: {
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tool(d) + " · " + d.name).fontWeight(.medium)
                                    Text(t("게스트 크기 ", "Guest size ") + amount(d.logical)).font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(amount(d.allocated)).monospacedDigit()
                            }.padding(.vertical, 8).padding(.horizontal, 10)
                                .background(selected == d.path ? Color.accentColor.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.frame(minWidth: 320, maxWidth: .infinity)
                Divider()
                Group {
                    if let d = disks.first(where: { $0.path == selected }) { detail(d) }
                    else { Text(t("디스크를 고르세요.", "Choose a disk.")).foregroundStyle(.secondary) }
                }.frame(width: 440, alignment: .topLeading)
            }
            Spacer(minLength: 0)
        }.padding(34).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear {
                if let (d, b, a) = preset { disks = d; selected = d.first?.path; before = b; after = a } else { load() }
            }
    }
}
