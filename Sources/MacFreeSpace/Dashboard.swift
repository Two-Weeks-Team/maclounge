import AppKit
import SwiftUI

private let dataVolume = URL(fileURLWithPath: "/System/Volumes/Data")
private let downloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")

struct CapacityDial: View {
    let usage: DiskUsage
    let accent: Color
    let label: String
    var body: some View {
        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width, size.height) / 2 - 3
                let steps = 96
                for i in 0..<steps {
                    let progress = Double(i) / Double(steps)
                    let angle = CGFloat(progress * .pi * 2 - .pi / 2)
                    func point(_ distance: CGFloat) -> CGPoint {
                        CGPoint(x: center.x + CoreGraphics.cos(angle) * distance,
                                y: center.y + CoreGraphics.sin(angle) * distance)
                    }
                    var path = Path()
                    path.move(to: point(radius - 17))
                    path.addLine(to: point(radius))
                    let filled = Double(i) + 0.5 <= usage.fraction * Double(steps)
                    context.stroke(path, with: .color(filled ? accent : .secondary.opacity(0.23)),
                                   style: StrokeStyle(lineWidth: 2.55, lineCap: .round))
                }
            }
            VStack(spacing: 2) {
                Text(usage.fraction.formatted(.percent.precision(.fractionLength(1))))
                    .font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(label).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }.frame(width: 146, height: 146).accessibilityElement(children: .combine)
    }
}

struct ContentView: View {
    @ObservedObject var model: Inspector
    @Environment(\.colorScheme) var scheme
    @State private var selected: String?
    @State private var filter: ReviewFilter = .all
    @State private var bookmarks = Set<String>()
    @State private var options = false
    @State private var showTools = false
    @State private var showGroups = false
    @State private var reviewBuilds = false
    @State private var reviewDownloads = false
    @State private var reviewSimulators = false
    @State private var reviewResults = false
    @State private var reviewCaches = false
    @State private var reviewVMs = false
    @State private var reviewCompression = false
    @State private var reviewDedup = false
    @State private var coverage = false
    @State private var live = DiskUsage.current()
    @State private var hovered: String?
    var dark: Bool { scheme == .dark }
    var accent: Color { dark ? Color(red: 0.38, green: 0.84, blue: 0.74) : Color(red: 0.01, green: 0.39, blue: 0.33) }
    var ink: Color { dark ? Color(white: 0.94) : Color(red: 0.085, green: 0.14, blue: 0.15) }
    var muted: Color { dark ? Color(white: 0.73) : Color(red: 0.34, green: 0.39, blue: 0.40) }
    var panel: Color { dark ? Color(red: 0.12, green: 0.15, blue: 0.15) : Color(red: 0.947, green: 0.962, blue: 0.958) }
    var line: Color { ink.opacity(0.11) }
    var amber: Color { dark ? .orange : Color(red: 0.61, green: 0.31, blue: 0.035) }
    var rows: ReviewList { ReviewList(model.report?.groups ?? [], pending: bookmarks) }
    var current: ReportGroup? { rows.chosen(selected, filter: filter) }
    var usage: DiskUsage? {
        if let report = model.report { return DiskUsage(free: report.free, capacity: report.capacity) }
        return live
    }

    func t(_ ko: String, _ en: String) -> String { model.t(ko, en) }
    func bytes(_ value: Int64) -> String {
        value == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
    func decision(_ value: Decision) -> String {
        switch value {
        case .protect: return model.t("보호", "Protected")
        case .hold: return model.t("판단 보류", "On hold")
        case .keep: return model.t("유지", "Keep")
        case .review: return model.t("검토 필요", "Review")
        }
    }
    func category(_ id: String) -> String {
        let names: [String: (String, String)] = [
            "other-home": ("기타 개인 폴더", "Other personal folders"), "backups": ("백업", "Backups"),
            "system-data": ("시스템 자료", "System data"), "recovery": ("복구 자료", "Recovery data"),
            "ai-history": ("AI 작업 기록", "AI work history"), "ai-profiles": ("AI 설정", "AI profiles"),
            "orca-app": ("Orca 앱 자료", "Orca app data"), "workspace-history": ("이전 작업공간", "Workspace history"),
            "workspaces": ("작업공간", "Workspaces"), "docker": ("Docker 자료", "Docker data"),
            "system-variable": ("시스템 가변 자료", "System variable data"), "other-users": ("다른 계정 자료", "Other accounts"),
            "downloads": ("다운로드", "Downloads"), "ci": ("자동 빌드 자료", "CI data"), "npm": ("npm 캐시", "npm cache"),
            "app-cache": ("앱 캐시", "App caches"), "other-cache": ("기타 캐시", "Other caches"),
            "evidence": ("진단·검증 기록", "Diagnostic records"), "models": ("AI 모델", "AI models"),
            "apps": ("앱", "Applications"), "apple-dev": ("Apple 개발 도구", "Apple developer tools"),
            "git-projects": ("Git 프로젝트", "Git projects"), "android": ("Android 개발 자료", "Android tools"),
            "ai-tools": ("AI 도구 자료", "AI tool data"), "local-tools": ("로컬 도구", "Local tools"),
            "documents": ("문서", "Documents"), "media": ("사진·영상·음악", "Photos, videos and music"),
            "desktop": ("데스크탑", "Desktop"), "library": ("개인 라이브러리", "Personal library"),
            "orca": ("Orca 자료", "Orca data"), "trash": ("휴지통", "Trash"),
            "app-support": ("앱 지원 자료", "Application support"), "temporary": ("임시 자료", "Temporary data"),
            "shared-library": ("공유 라이브러리", "Shared library"), "other-volume": ("기타 볼륨 자료", "Other volume data")
        ]
        guard let name = names[id] else { return model.t("기타 분류", "Other category") }
        return model.t(name.0, name.1)
    }

    func filterName(_ value: ReviewFilter) -> String {
        switch value {
        case .all: return t("전체", "All")
        case .check: return t("확인 필요", "Needs review")
        case .protected: return t("보호", "Protected")
        case .later: return t("저장한 항목", "Saved")
        }
    }
    func modeName(_ mode: ContentInspection) -> String {
        switch mode {
        case .off: return t("공간 분석", "Storage")
        case .duplicates: return t("중복 대조", "Duplicates")
        case .logs: return t("로그 압축 분석", "Log estimate")
        case .documents: return t("문서 압축 분석", "Document estimate")
        }
    }
    var estimateScope: String? {
        let limit = "16\u{00A0}MiB"
        let scope: String
        switch model.contentInspection {
        case .off, .duplicates: return nil
        case .logs:
            scope = t("선택한 폴더 바로 아래의 .log 파일\n수정 후 90일 이상 · 파일당 \(limit) 이하",
                      ".log files directly in this folder\nLast modified 90+ days ago · Up to \(limit) each")
        case .documents:
            let types = ".md  .rst  .py  .js  .jsx  .ts  .tsx  .css"
            scope = t("하위 폴더 포함 · 파일당 \(limit) 이하\n수정 후 30일 이상 지난 파일\n\(types)",
                      "Includes subfolders · Up to \(limit) each\nLast modified 30+ days ago\n\(types)")
        }
        return scope + t("\n보호 폴더와 .git이 있는 폴더는 제외합니다.",
                         "\nSkips protected folders and folders containing .git.")
    }

    func fileCount(_ count: Int64) -> String {
        t("파일 \(count.formatted())개", count == 1 ? "1 file" : "\(count.formatted()) files")
    }

    var scope: String {
        if model.fixture { return t("예시 데이터 · 실제 측정 아님", "Sample data · not a live scan") }
        if model.imported { return t("저장된 보고서", "Saved report") }
        guard let folder = model.folder else { return t("이 Mac", "This Mac") }
        if folder.path == dataVolume.path { return t("내장 디스크", "Internal disk") }
        return folder.lastPathComponent
    }

    var brand: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7).fill(Color(red: 0.015, green: 0.35, blue: 0.30))
            HStack(spacing: 2.5) {
                ForEach(0..<3) { i in
                    Capsule().fill(.white.opacity(1 - Double(i) * 0.18))
                        .frame(width: 3, height: [10, 16, 12][i])
                }
            }.rotationEffect(.degrees(24))
        }.frame(width: 28, height: 28).accessibilityHidden(true)
    }

    var toolbar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 9) {
                brand
                Text("Disk Space").font(.system(size: 16, weight: .semibold))
            }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(muted)
            Text(scope).lineLimit(1).truncationMode(.middle).help(model.folder?.path ?? scope)
            Spacer()
            if model.running {
                ProgressView().controlSize(.small)
                Button(t("취소", "Cancel"), action: model.cancel).keyboardShortcut(.cancelAction)
            } else {
                if model.report != nil {
                    Button {
                        model.target(dataVolume); model.folder = nil; live = DiskUsage.current()
                    } label: { Image(systemName: "house").font(.system(size: 15)) }
                    .buttonStyle(.plain).help(t("시작 화면으로", "Return to start"))
                    .accessibilityLabel(t("시작 화면으로", "Return to start"))
                }
                if !model.fixture && !model.imported {
                    Button { model.cancelPendingImport(); showTools = true } label: {
                        Label(t("정리 도구", "Cleanup tools"), systemImage: "tray.2")
                    }.buttonStyle(.plain)
                }
                Button(action: model.choose) { Label(t("폴더 선택", "Choose folder"), systemImage: "folder") }
                    .keyboardShortcut("o").buttonStyle(.plain)
                Button { options.toggle() } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 16)).frame(width: 27, height: 27)
                }.buttonStyle(.plain).help(t("검사 설정 및 언어", "Inspection settings and language"))
                    .accessibilityLabel(t("검사 설정 및 언어", "Inspection settings and language"))
                    .popover(isPresented: $options, arrowEdge: .bottom) { preferences }
                if model.folder != nil && !model.needsPythonSetup {
                    Button(action: model.scan) {
                        Label(model.report == nil ? t("검사 시작", "Inspect") : t("다시 검사", "Rescan"),
                              systemImage: model.report == nil ? "play.fill" : "arrow.clockwise")
                            .fontWeight(.medium).padding(.horizontal, 14).frame(height: 31)
                            .background(accent, in: RoundedRectangle(cornerRadius: 7))
                            .foregroundStyle(dark ? Color.black : .white)
                    }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
                }
            }
        }.padding(.horizontal, 24).frame(height: 59)
    }

    var preferences: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(t("검사 설정", "Inspection settings")).font(.headline)
            Picker(t("언어", "Language"), selection: $model.korean) {
                Text("English").tag(false); Text(t("한국어", "Korean")).tag(true)
            }
            Toggle(t("개발자 정보 표시", "Show technical details"), isOn: $model.developer)
            Divider()
            if model.folder != nil {
                Picker(t("검사 방식", "Inspection"), selection: $model.contentInspection) {
                    ForEach(ContentInspection.allCases, id: \.self) { mode in
                        Text(modeName(mode)).tag(mode)
                    }
                }.disabled(model.folder?.path == dataVolume.path)
                if model.folder?.path != dataVolume.path {
                    if let estimateScope {
                        Text(estimateScope).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    Toggle(t("개발 도구도 조사", "Inspect developer tools"), isOn: $model.inspectDeveloper)
                }
                Text(t("중복·압축 분석은 파일 내용을 읽습니다. 동기화되지 않는 로컬 폴더를 선택하세요.", "Duplicate and archive checks read content. Choose a local, unsynced folder."))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if model.liveData != nil {
                Button(t("검사 보고서 저장…", "Save inspection report…")) {
                    options = false
                    DispatchQueue.main.async { model.saveSnapshot() }
                }
            }
            Button(t("저장된 보고서 열기…", "Open saved report…")) {
                options = false
                DispatchQueue.main.async { model.loadSnapshot() }
            }
            if model.folder != nil || model.report != nil {
                Button(t("시작 화면으로", "Return to start")) {
                    options = false; model.target(dataVolume); model.folder = nil; live = DiskUsage.current()
                }
            }
        }.padding(20).frame(width: 308)
    }

    var overview: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 11) {
                Text(model.report == nil ? t("사용 가능한 공간", "Available space") : t("검사 시점의 여유 공간", "Free at inspection"))
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(muted)
                if let free = model.report?.free ?? live?.free {
                    Text(bytes(free)).font(.system(size: 49, weight: .semibold, design: .rounded))
                        .tracking(-1.5).lineLimit(1).minimumScaleFactor(0.62)
                } else { Text(t("확인 불가", "Unavailable")).font(.title) }
                if let disk = usage {
                    Text(t("전체 \(bytes(disk.capacity)) 중 \(bytes(disk.used)) 사용", "\(bytes(disk.used)) used of \(bytes(disk.capacity))"))
                        .font(.system(size: 13)).foregroundStyle(muted)
                }
            }
            Spacer()
            if let disk = usage { CapacityDial(usage: disk, accent: accent, label: t("사용 중", "Used")) }
        }.padding(.horizontal, 32).frame(height: 186)
    }

    func actionRow(_ icon: String, _ title: String, _ detail: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.system(size: 21, weight: .medium))
                    .foregroundStyle(accent).frame(width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Text(detail).font(.system(size: 13)).foregroundStyle(muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(muted)
            }.padding(.vertical, 15).padding(.horizontal, 10)
                .background(hovered == title ? accent.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { over in hovered = over ? title : nil }
    }

    var start: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text(t("어디부터 살펴볼까요?", "Where would you like to start?"))
                    .font(.system(size: 21, weight: .semibold)).padding(.bottom, 10)
                actionRow("internaldrive",t("내장 디스크 분석", "Inspect internal disk"),
                          t("개인 폴더를 제외하고 용도별로 분류합니다. 몇 분 걸릴 수 있습니다.", "Group files by purpose, excluding personal folders. Allow several minutes.")) {
                    model.target(dataVolume); model.scan()
                }
                Divider()
                actionRow("arrow.down.circle", t("다운로드 중복 대조", "Compare downloads"),
                          t("다운로드 폴더의 로컬 파일 내용을 읽어 사본을 찾습니다.", "Read local files in Downloads to find exact copies.")) {
                    model.target(downloads); model.contentInspection = .duplicates; model.scan()
                }
                Divider()
                actionRow("folder", t("폴더 직접 선택", "Choose a folder"),
                          t("특정 폴더의 크기나 압축 효과를 확인합니다.", "Inspect a folder or estimate archive savings."), model.choose)
                Divider()
                actionRow("doc.text", t("지난 검사 결과 열기", "Open a previous report"),
                          t("저장한 JSON을 새 검사 없이 확인합니다.", "View a saved JSON report without scanning again."), model.loadSnapshot)
            }.padding(.horizontal, 30).padding(.vertical, 22)
        }
    }

    func categoryRow(_ group: ReportGroup, maxBytes: Int64) -> some View {
        let active = current?.id == group.id
        let name = category(group.id)
        let info = Guidance(group, korean: model.korean)
        return Button { selected = group.id } label: {
            HStack(spacing: 10) {
                Image(systemName: info.symbol).font(.system(size: 15, weight: .medium))
                    .frame(width: 22).foregroundStyle(active ? accent : muted)
                Text(name).fontWeight(active ? .semibold : .medium).lineLimit(1)
                    .frame(width: model.korean ? 122 : 150, alignment: .leading).help(name)
                GeometryReader { size in
                    let width = size.size.width * CGFloat(group.private) / CGFloat(max(1, maxBytes))
                    ZStack(alignment: .leading) {
                        Capsule().fill(ink.opacity(0.07))
                        Capsule().fill(active ? accent : accent.opacity(0.55)).frame(width: width)
                    }
                }.frame(height: 6).accessibilityHidden(true)
                Text(bytes(group.private)).monospacedDigit().frame(width: 89, alignment: .trailing)
                HStack(spacing: 5) {
                    if rows.pending.contains(group.id) { Image(systemName: "bookmark.fill").foregroundStyle(accent) }
                    if group.decision == .protect { Image(systemName: "lock").font(.caption) }
                    Text(decision(group.decision)).font(.system(size: 12, weight: .medium))
                }.frame(width: 92, alignment: .trailing).foregroundStyle(group.decision == .review ? amber : muted)
            }.padding(.horizontal, 11).frame(height: 43)
                .background(active ? accent.opacity(0.12) : hovered == group.id ? ink.opacity(0.045) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { over in hovered = over ? group.id : nil }
            .accessibilityLabel("\(name), \(bytes(group.private)), \(decision(group.decision))")
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    func table(_ report: Report) -> some View {
        let shown = rows.rows(filter)
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Text(t("용도별 사용량", "Storage by category")).font(.system(size: 19, weight: .semibold))
                Text("\(shown.count)").monospacedDigit().foregroundStyle(muted)
                Spacer()
                Picker(t("보기", "View"), selection: $filter) {
                    ForEach(ReviewFilter.allCases, id: \.self) { key in
                        Text(filterName(key) + (key == .later ? " \(rows.pending.count)" : "")).tag(key)
                    }
                }.labelsHidden().frame(width: 156)
            }.padding(.horizontal, 30).padding(.top, 20)
            HStack {
                Text(t("확인된 고유 공간 \(bytes(report.private))", "\(bytes(report.private)) verified private storage"))
                Spacer()
                Text(t("크기", "Size")).frame(width: 89, alignment: .trailing)
                Text(t("권장 판단", "Assessment")).frame(width: 92, alignment: .trailing)
            }.font(.system(size: 12)).foregroundStyle(muted).padding(.horizontal, 32).padding(.vertical, 12)
            if shown.isEmpty {
                VStack(spacing: 10) {
                    Text(filter == .later ? t("저장한 항목이 없습니다.", "No saved items.") : t("표시할 항목이 없습니다.", "No matching items."))
                    if filter != .all { Button(t("전체 보기", "Show all")) { filter = .all } }
                }.foregroundStyle(muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(shown) { group in categoryRow(group, maxBytes: rows.groups.first?.private ?? 1) }
                    }.padding(.horizontal, 20).padding(.bottom, 16)
                }.id(filter)
            }
        }
    }

    func pair(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).foregroundStyle(muted)
            Spacer(minLength: 4)
            Text(value).fontWeight(.medium).monospacedDigit()
        }.accessibilityElement(children: .combine)
    }
    func note(_ title: String, _ copy: String, warning: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(warning ? amber : ink)
            Text(copy).font(.system(size: 14)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(muted).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder func findings(_ report: Report) -> some View {
        if let archive = report.archive {
            VStack(alignment: .leading, spacing: 9) {
                Text(t("압축 효과 추정", "Archive estimate")).font(.headline)
                pair(t("검사 파일", "Files checked"), (archive.measurements["files"] ?? 0).formatted())
                pair(t("보관본 예상 크기", "Estimated archive"), bytes(archive.estimatedAllocation))
                pair(t("원본도 보관하면", "Keeping originals"),
                     "−" + bytes(archive.estimatedAllocation + archive.reserve))
                let cost = archive.estimatedAllocation + archive.reserve
                let original = archive.measurements["private"] ?? 0
                if cost > original {
                    pair(t("교체 시 여유 공간 감소", "Less free after replacement"), bytes(cost - original))
                } else {
                    pair(t("검증 후 교체 시 여유", "Free after replacement"), bytes(report.free + report.conditionalBytes))
                }
                Text(t("약 \(bytes(report.conditionalBytes)) 절감 예상. 복원 검증 전이며 원본은 그대로입니다.", "Potential saving of \(bytes(report.conditionalBytes)). Restore unverified. Originals unchanged."))
                    .foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
        }
        if let duplicate = report.duplicates {
            VStack(alignment: .leading, spacing: 8) {
                Text(t("중복 대조 결과", "Exact copies")).font(.headline)
                pair(t("추가 사본", "Extra copies"), duplicate.extraCopies.formatted())
                pair(t("사본의 논리 크기", "Logical size"), bytes(duplicate.extraLogical))
                Text(t("남길 사본과 연결된 앱을 확인하기 전에는 모두 유지하세요. 휴지통 이동만으로는 공간이 늘지 않습니다.", "Keep copies until their locations and links are checked. Moving to Trash does not free space."))
                    .foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
        }
        if let dev = report.developer {
            pair(t("Git 저장소", "Git repositories"), dev.git.count.formatted())
            pair(t("조사 폴더 / 실패 / 제외", "Inspected / failed / excluded"), "\(dev.directories_observed) / \(dev.failures) / \(dev.totalExcluded)")
            Text(t("실행 중이거나 예약된 작업은 확인하지 못했습니다.", "Active and scheduled tasks are unverified.")).foregroundStyle(muted)
            Divider()
        }
    }


    func measureBar(_ title: String, size: Int64, largest: Int64, shade: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            pair(title, bytes(size))
            GeometryReader { box in
                ZStack(alignment: .leading) {
                    Capsule().fill(ink.opacity(0.06))
                    Capsule().fill(shade).frame(width: box.size.width * CGFloat(size) / CGFloat(max(largest, 1)))
                }
            }.frame(height: 9)
        }
    }

    func focus(_ report: Report) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 17) {
                if let archive = report.archive {
                    let source = archive.measurements["private"] ?? 0
                    let cost = archive.estimatedAllocation + archive.reserve
                    let largest = max(source, cost)
                    HStack(alignment: .firstTextBaseline) {
                        Text(t("압축 효과", "Archive estimate")).font(.title2.bold())
                        Spacer()
                        let count = archive.measurements["files"] ?? 0
                        Text(t("분석한 파일 \(count.formatted())개", "\(fileCount(count)) analyzed")).foregroundStyle(muted)
                    }
                    measureBar(t("원본 고유 공간", "Original private size"), size: source, largest: largest, shade: muted)
                    measureBar(t("예상 보관 비용", "Estimated space required"), size: cost, largest: largest, shade: accent)
                    Divider()
                    pair(t("원본과 압축본을 함께 두면", "Keep both copies"),
                         cost == 0 ? "0 B" : t("여유 \(bytes(cost)) 감소", "\(bytes(cost)) less free"))
                    if (archive.measurements["files"] ?? 0) == 0 {
                        Text(t("분석 조건을 충족한 파일이 없습니다.", "No eligible files were analyzed."))
                    } else if report.conditionalBytes > 0 {
                        pair(t("검증 후 원본을 교체하면", "After verified replacement"),
                             t("약 \(bytes(report.conditionalBytes)) 확보", "Save about \(bytes(report.conditionalBytes))"))
                        pair(t("교체 후 예상 여유", "Estimated free after replacement"), bytes(report.free + report.conditionalBytes))
                            .font(.system(size: 16, weight: .semibold)).foregroundStyle(accent)
                    } else {
                        Text(t("이번 검사에서 압축으로 줄어드는 공간은 없습니다.", "No savings estimated for this sample."))
                    }
                    Text(t("보관 비용에는 색인과 추가 여유가 포함됩니다. 메모리에서만 대조했으며 원본 교체는 잠겨 있습니다.", "Includes the index and overhead. Only verified in memory. Replacement is disabled."))
                        .font(.callout).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                } else if let duplicates = report.duplicates {
                    Text(t("같은 내용의 파일", "Identical files")).font(.title2.bold())
                    if let hashed = duplicates.hashed {
                        pair(t("내용을 대조한 파일", "Files compared"), hashed.formatted())
                    }
                    HStack(spacing: 8) {
                        Text(t("추가 사본 \(duplicates.extraCopies.formatted())개",
                               duplicates.extraCopies == 1 ? "1 extra copy" : "\(duplicates.extraCopies.formatted()) extra copies"))
                        Spacer()
                        Text(bytes(duplicates.extraLogical)).font(.title2.monospacedDigit()).foregroundStyle(accent)
                    }
                    if let matches = duplicates.matches, !matches.isEmpty {
                        HStack {
                            Text(t("파일 하나의 크기", "Single file"))
                            Spacer()
                            Text(t("전체 사본", "Copies")).frame(width: 94, alignment: .trailing)
                            Text(t("추가 사본 크기", "Extra bytes")).frame(width: 140, alignment: .trailing)
                        }.font(.callout).foregroundStyle(muted)
                        Divider()
                        ForEach(matches.indices.sorted { matches[$0].size > matches[$1].size }, id: \.self) { index in
                            let entry = matches[index]
                            HStack {
                                Text(bytes(entry.size))
                                Spacer()
                                if let urls = model.copies(at: index) {
                                    Button(t("Finder에서 보기", "Show in Finder")) {
                                        NSWorkspace.shared.activateFileViewerSelecting(urls)
                                    }
                                }
                                Text(entry.copies.formatted()).frame(width: 94, alignment: .trailing)
                                Text(bytes((entry.copies - 1) * entry.size)).frame(width: 140, alignment: .trailing)
                            }.monospacedDigit()
                        }
                        if model.folder?.path == downloads.path {
                            Button(t("다운로드 사본 정리…", "Review download copies…")) {
                                model.cancelPendingImport()
                                reviewDownloads = true
                            }
                        }
                    }
                    Text(t("추가 사본은 한 개를 남겼을 때의 논리 크기입니다. 휴지통으로 옮겨도 바로 늘어나는 공간은 0B입니다.", "Extra size counts all but one copy per set. Moving to Trash releases no space immediately."))
                        .foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(t("선택한 폴더", "Selected folder")).font(.title2.bold())
                    let highest = max(report.logical, report.allocated, report.private)
                    measureBar(t("파일 내용의 크기", "Logical file size"), size: report.logical, largest: highest, shade: muted)
                    measureBar(t("디스크에 할당된 공간", "Allocated on disk"), size: report.allocated, largest: highest, shade: muted)
                    measureBar(t("확인된 고유 공간", "Verified private size"), size: report.private, largest: highest, shade: accent)
                    Text(t("공유 블록이나 스냅샷 때문에 실제로 늘어나는 여유와 다를 수 있습니다.", "Shared blocks and snapshots can change how much space is actually returned."))
                        .foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                }
                if let dev = report.developer {
                    Divider()
                    pair(t("Git 저장소", "Git repositories"), dev.git.count.formatted())
                    pair(t("조사 폴더 / 실패 / 제외", "Inspected / failed / excluded"), "\(dev.directories_observed) / \(dev.failures) / \(dev.totalExcluded)")
                    Text(t("실행 중이거나 예약된 작업은 확인하지 못했습니다.", "Active and scheduled tasks are unverified.")).foregroundStyle(muted)
                }
            }.padding(.horizontal, 32).padding(.vertical, 22)
        }
    }

    func detail(_ group: ReportGroup, _ report: Report) -> some View {
        let info = Guidance(group, korean: model.korean)
        let saved = rows.pending.contains(group.id)
        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: info.symbol).font(.system(size: 23)).foregroundStyle(accent)
                Spacer()
                Text(decision(group.decision)).fontWeight(.semibold).foregroundStyle(group.decision == .review ? amber : accent)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(category(group.id)).font(.system(size: 23, weight: .semibold))
                Text("\(bytes(group.private))  ·  \(fileCount(group.files))")
                    .foregroundStyle(muted).monospacedDigit()
            }
            Divider()

            note(t("어디에 쓰이나요?", "What is it for?"), info.purpose)
            Label(t("폴더 기준 분류 · 현재 사용 여부 미확인", "By location · Current use unverified"), systemImage: "info.circle")
                .font(.system(size: 12)).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
            note(t("정리하면 생길 수 있는 일", "What could change?"), info.impact, warning: true)
            note(t("먼저 확인할 것", "What to check first"), info.next)
            if group.decision != .protect && report.groups.count > 1 {
                Button {
                    if saved { bookmarks.remove(group.id) } else { bookmarks.insert(group.id) }
                } label: {
                    Label(saved ? t("목록에서 빼기", "Remove from saved") : t("나중에 검토", "Save for review"),
                          systemImage: saved ? "bookmark.fill" : "bookmark")
                        .fontWeight(.medium).foregroundStyle(accent).frame(maxWidth: .infinity).frame(height: 35)
                        .background(accent.opacity(0.085), in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain).help(t("다음 검사 전까지만 표시합니다.", "Saved until the next scan."))
            }
            if model.developer {
                Divider()
                pair(t("범주", "Category"), group.id)
                pair(t("판정 근거", "Reason"), group.reason.rawValue)
            }
        }
    }

    var idlePanel: some View {
        VStack(alignment: .leading, spacing: 21) {
            Label(t("검사 범위", "Inspection scope"), systemImage: "scope").font(.headline)
            Text(model.folder?.lastPathComponent ?? t("내장 디스크", "Internal disk"))
                .font(.system(size: 24, weight: .semibold)).lineLimit(2).truncationMode(.middle)
            if model.folder?.path == dataVolume.path || model.folder == nil {
                Text(t("사진·음악·동영상·데스크탑·문서·다운로드와 일부 앱 보관함은 제외합니다. 필요한 폴더는 직접 선택하세요.", "Photos, Music, Movies, Desktop, Documents, Downloads and some app libraries are skipped. Choose a folder to inspect separately."))
                    .foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
            }
            if let folder = model.folder {
                Text(folder.path).font(.callout).foregroundStyle(muted).textSelection(.enabled)
                if folder.path != dataVolume.path {
                    Picker(t("검사 방식", "Inspection"), selection: $model.contentInspection) {
                        ForEach(ContentInspection.allCases, id: \.self) { mode in Text(modeName(mode)).tag(mode) }
                    }.pickerStyle(.radioGroup).disabled(model.running)
                    Toggle(t("개발 도구 조사", "Inspect developer tools"), isOn: $model.inspectDeveloper).disabled(model.running)
                }
            }
            Divider()
            if model.inspectDeveloper {
                note(t("개발 도구 조사", "Developer inspection"),
                     t("Git의 HEAD와 작업 트리 연결 파일도 읽습니다.", "Also reads Git HEAD and worktree reference files."))
            }
            switch model.contentInspection {
            case .off:
                note(model.inspectDeveloper ? t("공간 분석", "Storage inspection") : t("파일 내용은 읽지 않습니다", "Metadata only"),
                     t("폴더 위치와 파일 크기로 공간을 분류합니다. 사용 기록이 없을 때는 정리를 권하지 않습니다.", "Folder locations and sizes help group files. Missing usage evidence does not imply disuse."))
            case .duplicates:
                note(t("파일 내용을 비교합니다", "Read file contents"),
                     t("폴더 바로 아래의 일반 파일을 대조합니다. 같은 내용이어도 위치가 다르면 용도가 다를 수 있습니다.", "Compare regular files directly in this folder. Different locations may have separate uses."))
            case .logs, .documents:
                if let estimateScope {
                    note(t("메모리에서만 압축·복원 검사", "Compression and restore in memory"),
                         estimateScope)
                }
            }
            note(t("검사 중에는 변경하지 않습니다", "Read-only inspection"),
                 t("파일을 만들거나 옮기거나 삭제하지 않습니다.", "No files are created, moved or deleted."))
            if model.folder == nil {
                Divider()
                Button(action: model.showExample) {
                    Label(t("예시로 둘러보기", "Explore a sample"), systemImage: "rectangle.on.rectangle")
                        .foregroundStyle(accent).fontWeight(.medium)
                }.buttonStyle(.plain)
                note(t("개발자용 분석", "Developer details"),t("폴더를 고르면 Git 저장소와 빌드 도구의 흔적도 살펴볼 수 있습니다.", "Choose a folder to inspect Git repositories and build tools."))
            }
        }
    }

    var panelContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let report = model.report {
                    if report.groups.count > 1 || report.groups.isEmpty { findings(report) }
                    if let group = current { detail(group, report) }
                    else { Text(t("목록에서 확인할 항목을 선택하세요.", "Choose a category to inspect.")).foregroundStyle(muted) }
                    if model.developer {
                        Divider()
                        Text(t("검사 범위 전체", "Entire inspection")).font(.headline)
                        pair(t("논리 크기", "Logical size"), bytes(report.logical))
                        pair(t("할당 크기", "Allocated size"), bytes(report.allocated))
                        pair(t("고유 크기 미상", "Unknown size"), (report.unknownFiles ?? 0).formatted())
                        if let used = report.volumeUsed { pair(t("Data 볼륨 사용량", "Data volume usage"), bytes(used)) }
                        if let gap = report.unattributed { pair(t("파일 집계와 차이", "Inventory difference"), bytes(gap)) }
                    }
                } else { idlePanel }
            }.padding(26).frame(maxWidth: .infinity, alignment: .leading)
        }.id(current?.id).background(panel)
    }

    var footer: some View {
        HStack(spacing: 12) {
            Label(t("읽기 전용", "Read only"), systemImage: "lock").foregroundStyle(accent)
            if let report = model.report {
                Text(fileCount(report.files))
                if report.incomplete || report.skipped > 0 {
                    Button { coverage.toggle() } label: {
                        Label(report.incomplete ? t("부분 조사", "Partial scan") : t("제외 내역", "Exclusions"), systemImage: "info.circle")
                            .foregroundStyle(amber)
                    }.buttonStyle(.plain).popover(isPresented: $coverage) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(t("조사 범위", "Coverage")).font(.headline)
                            pair(t("제외된 항목", "Skipped entries"), report.skipped.formatted())
                            if report.analysisSkipped > 0 {
                                pair(t("내용 검사 제외", "Skipped in content analysis"), report.analysisSkipped.formatted())
                            }
                            if let dev = report.developer {
                                pair(t("개발 검사 실패 / 제외", "Developer errors / exclusions"), "\(dev.failures) / \(dev.totalExcluded)")
                                if dev.truncated == true { Text(t("개발 도구 조사 한도에 도달했습니다.", "Developer inspection reached its limit.")) }
                            }
                            if let x = report.exclusions {
                                let failed = x.filter { $0.key.hasPrefix("errno") }.values.reduce(0, +)
                                if let count = x["privateFolder"] {
                                    pair(t("개인 폴더·보관함", "Personal folders and libraries"), count.formatted())
                                }
                                pair(t("목록 접근 오류", "Inventory access errors"), failed.formatted())
                                pair(t("중복 링크", "Repeated links"), (x["duplicateLink"] ?? 0).formatted())
                                pair(t("보호·제외 경로", "Excluded paths"), (x["excluded"] ?? 0).formatted())
                            }
                            if report.analysisErrors > 0 {
                                pair(t("내용 접근 오류", "Content access errors"), report.analysisErrors.formatted())
                            }
                            Text(t("접근할 수 없는 영역과 공유 공간은 정리 예상량에 포함하지 않습니다.", "Inaccessible and shared space is excluded from estimated savings."))
                                .fixedSize(horizontal: false, vertical: true)
                        }.padding(20).frame(width: 295)
                    }
                }
                Spacer()
                if let end = report.endUTC, let date = try? Date(end, strategy: Date.ISO8601FormatStyle.iso8601WithFractional) {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                } else if let date = model.finished, !model.fixture, !model.imported {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                }
            } else {
                Spacer()
                Text(t("이 Mac에서만 분석합니다", "Processed locally on this Mac"))
            }
        }.font(.system(size: 12)).foregroundStyle(muted).padding(.horizontal, 24).frame(height: 36)
    }

    func pythonSetup(_ message: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(t("검사 준비", "Set up live inspections"), systemImage: "externaldrive")
                    .font(.title2.bold())
                Text(message)
                Text(t("python.org에서 Python 3.14 버전 중 가장 최근의 macOS 설치 프로그램을 선택하세요. 이 계정의 Homebrew로 설치해도 됩니다.",
                       "On python.org, choose the newest macOS installer in the Python 3.14 series. You can also use Homebrew under your account."))
                    .foregroundStyle(muted)
                Link(destination: URL(string: "https://www.python.org/downloads/macos/")!) {
                    Label(t("python.org에서 macOS 설치 프로그램 보기", "View macOS installers on python.org"),
                          systemImage: "arrow.up.right.square")
                }
                Text(t("설치 후 다시 시도하면 현재 선택한 폴더와 검사 방식으로 진행합니다.",
                       "After installation, retry with the folder and options shown on the right."))
                HStack(spacing: 12) {
                    Button(t("다시 시도", "Retry inspection"), action: model.scan)
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    Button(t("예시로 둘러보기", "Explore a sample"), action: model.showExample)
                    Button(t("처음으로", "Back to start")) { model.target(dataVolume); model.folder = nil }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(26)
        }
    }

    @ViewBuilder var mainPane: some View {
        if model.running {
            VStack(spacing: 14) {
                ProgressView()
                Text(t("공간을 분석하고 있습니다", "Inspecting storage")).font(.title3)
                Text(modeName(model.contentInspection)).foregroundStyle(muted)
                if model.folder?.path == dataVolume.path {
                    if model.inspectedFiles > 0 {
                        Text(t("파일 \(model.inspectedFiles.formatted())개 확인함",
                               "\(model.inspectedFiles.formatted()) files checked")).monospacedDigit()
                    }
                    Text(t("미디어 접근 요청이 나타나면 ‘허용 안 함’을 선택해도 검사는 계속됩니다.",
                           "If macOS asks for media access, choose Don’t Allow. The scan can continue without it."))
                        .foregroundStyle(muted).multilineTextAlignment(.center).frame(maxWidth: 340)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let report = model.report {
            if report.groups.count > 1 && (report.duplicates != nil || report.archive != nil) {
                Picker(t("결과", "Results"), selection: $showGroups) {
                    Text(t("검사 결과", "Findings")).tag(false)
                    Text(t("분류별 사용량", "Categories")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 30).padding(.top, 10)
                if showGroups { table(report) } else { focus(report) }
            } else if report.groups.count == 1 || report.duplicates != nil || report.archive != nil {
                focus(report)
            } else { table(report) }
        } else if model.needsPythonSetup, let message = model.error {
            pythonSetup(message)
        } else if model.folder != nil {
            VStack(alignment: .leading, spacing: 16) {
                Text(t("검사 방식", "Inspection")).font(.title2).bold()
                Text(modeName(model.contentInspection)).foregroundStyle(accent).font(.title3)
                Text(t("오른쪽에서 검사 방식을 선택하고 위의 ‘검사 시작’을 누르세요.", "Choose options on the right and select Inspect above."))
                    .foregroundStyle(muted)
                Button(t("처음으로", "Back to start")) { model.target(dataVolume); model.folder = nil }
                Spacer()
            }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else { start }
    }
    func returnFromCleanup() {
        showTools = false; reviewBuilds = false; reviewDownloads = false; reviewSimulators = false; reviewResults = false; reviewCaches = false; reviewVMs = false; reviewCompression = false; reviewDedup = false
        live = DiskUsage.current()
    }

    func setMoving(_ moving: Bool) {
        model.moving = moving
        // Once a move is attempted, the previous inspection may be stale.
        if moving { model.target(dataVolume); model.folder = nil }
    }

    @ViewBuilder var body: some View {
        if reviewBuilds {
            BuildReview(korean: model.korean, done: returnFromCleanup, setMoving: setMoving).tint(accent)
        } else if reviewDownloads {
            DuplicateReview(korean: model.korean, done: returnFromCleanup, setMoving: setMoving).tint(accent)
        } else if reviewDedup {
            DedupReview(korean: model.korean, done: returnFromCleanup, setMoving: setMoving).tint(accent)
        } else if reviewCompression {
            CompressReview(korean: model.korean, done: returnFromCleanup, setMoving: setMoving).tint(accent)
        } else if reviewVMs {
            VMReview(korean: model.korean, done: returnFromCleanup).tint(accent)
        } else if reviewCaches {
            CacheReview(korean: model.korean, done: returnFromCleanup, setMoving: setMoving).tint(accent)
        } else if reviewResults {
            ResultReview(korean: model.korean, done: returnFromCleanup, setMoving: setMoving).tint(accent)
        } else if reviewSimulators {
            SimulatorReview(korean: model.korean, done: returnFromCleanup).tint(accent)
        } else if showTools {
            cleanupTools
        } else {
            inspection
        }
    }

    var cleanupTools: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Button { showTools = false } label: {
                    Label(t("검사로 돌아가기", "Back to inspection"), systemImage: "chevron.left")
                }.buttonStyle(.plain).foregroundStyle(accent)
                Spacer()
                brand
                Text("Disk Space").font(.headline)
            }
            Divider()
            Text(t("정리 도구", "Cleanup tools")).font(.largeTitle.bold())
            Text(t("보관할 파일을 먼저 확인하세요. 각 단계에서 처리할 사본 한 개를 직접 선택합니다.",
                   "Check what you’ll keep first. You choose one copy at a time.")).foregroundStyle(muted)
            VStack(alignment: .leading, spacing: 12) {
                Label(t("휴지통에서 복원 가능", "Recoverable from Trash"), systemImage: "arrow.uturn.backward").foregroundStyle(accent).font(.headline)
                actionRow("arrow.down.circle", t("다운로드 사본 정리", "Review download copies"),
                          t("내용과 속성이 같은 두 파일 중 하나를 휴지통으로 옮깁니다. 즉시 확보되는 공간은 0 B입니다.",
                            "Move one of two matching files to Trash. No space is reclaimed yet.")) { reviewDownloads = true }
            }.padding(20).background(panel, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 12) {
                Label(t("휴지통에서 복원 가능 · 개발자용", "Recoverable from Trash · Developers"), systemImage: "exclamationmark.triangle").foregroundStyle(amber).font(.headline)
                actionRow("hammer", t("테스트 빌드 정리", "Clean test builds"),
                          t("Disk Space 테스트 패턴과 일치하는 중복 임시 실행 파일을 검토합니다. 최신 사본은 보존합니다.",
                            "Review duplicate temporary binaries matching Disk Space test patterns. The newest stays in place.")) { reviewBuilds = true }
                Divider()
                actionRow("film.stack", t("시험 결과와 녹화", "Test results and recordings"),
                          t("고른 폴더의 결과·녹화·로그를 실행별로 묶어, 실패·참조·최신 통과본은 두고 오래된 통과 실행만 옮깁니다.",
                            "Groups a folder's results, recordings and logs by run; failed, named and newest passes stay.")) { reviewResults = true }
                Divider()
                actionRow("hammer", t("빌드 캐시", "Build caches"),
                          t("Cargo·SwiftPM·Xcode 캐시를 도구 표지로 찾아, 사용 중인 것은 두고 다시 만들 수 있는 것만 옮깁니다.",
                            "Finds Cargo, SwiftPM and Xcode caches by their own marks; ones in use stay.")) { reviewCaches = true }
                Divider()
                actionRow("shippingbox", t("가상 머신 디스크", "Virtual machine disks"),
                          t("Docker·Tart·Lima·UTM 디스크를 읽기만 하고, 게스트 정리 전후의 이미지·전원·실측 변화를 비교합니다.",
                            "Reads Docker, Tart, Lima and UTM disks and compares images, power and measured space around a guest cleanup.")) { reviewVMs = true }
                Divider()
                actionRow("archivebox", t("무손실 압축", "Lossless compression"),
                          t("표본을 먼저 사본으로 압축해 보고, 10% 이상 줄 때만 내용·서명을 확인하며 제자리에서 압축합니다.",
                            "Tries a sample on copies first; only at 10% or more saved are files compressed in place, each checked.")) { reviewCompression = true }
                actionRow("square.on.square", t("같은 모델·패키지 파일", "Identical models and packages"),
                          t("50MB 이상 같은 파일을 찾아, 링크·사용 중·복구용이 아닌 사본만 APFS 복제본으로 바꿉니다. 예상 회수량은 독점 할당만 셉니다.",
                            "Finds identical files of 50 MB or more and turns only copies nothing links to, uses or keeps for recovery into APFS clones. Only bytes held alone are counted.")) { reviewDedup = true }
            }.padding(20).background(panel, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 12) {
                Label(t("복원 불가 · 명령 안내만 · 개발자용", "Cannot be undone · Guidance only · Developers"), systemImage: "exclamationmark.triangle").foregroundStyle(amber).font(.headline)
                actionRow("iphone", t("테스트 시뮬레이터", "Test simulators"),
                          t("작업 기록으로 만든 곳을 아는 꺼진 기기만 제안합니다. MacLounge는 지우지 않고 명령을 보여 줍니다.",
                            "Offers only shut-down devices a recorded job made. MacLounge shows the command and removes nothing.")) { reviewSimulators = true }
            }.padding(20).background(panel, in: RoundedRectangle(cornerRadius: 12))
            Spacer(minLength: 0)
        }.frame(maxWidth: 820, maxHeight: .infinity, alignment: .topLeading).padding(34)
            .frame(maxWidth: .infinity).foregroundStyle(ink).tint(accent)
            .background(dark ? Color(red: 0.085, green: 0.10, blue: 0.11) : .white)
    }

    var inspection: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                toolbar
                if let error = model.error, !model.needsPythonSetup {
                    Text(error).foregroundStyle(amber).padding(8).frame(maxWidth: .infinity).background(amber.opacity(0.08))
                }
                Divider()
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        overview
                        Divider().padding(.horizontal, 30)
                        mainPane
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    panelContent.frame(width: max(320, min(425, geo.size.width * 0.34)))
                }
                Divider()
                footer
            }.foregroundStyle(ink).background(dark ? Color(red: 0.085, green: 0.10, blue: 0.11) : .white)
        }.frame(minWidth: 940, minHeight: 600).tint(accent)
        .onChange(of: model.generation) {
            showGroups = false
            selected = nil; filter = .all; bookmarks.removeAll(); live = DiskUsage.current()
        }
    }
}

private extension Date.ISO8601FormatStyle {
    static var iso8601WithFractional: Self { .init(includingFractionalSeconds: true) }
}
