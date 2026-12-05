import MacLoungeKit
import SwiftUI

struct DashboardView: View {
    @ObservedObject var link: PhoneLink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected = MacAction.openFolder
    @State private var confirmReset = false

    private let accent = Color(red: 0.72, green: 0.89, blue: 0.74)
    private let surface = Color(red: 0.12, green: 0.15, blue: 0.15)
    private let background = Color(red: 0.07, green: 0.09, blue: 0.09)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                header
                if let error = link.errorMessage {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                }
                if link.isPaired {
                    display
                    favorites
                } else {
                    pairing
                }
            }
            .frame(maxWidth: 460)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(background.ignoresSafeArea())
        .confirmationDialog("Mac 등록을 해제할까요?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("등록 해제", role: .destructive) { link.forgetMac() }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("MacLounge")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if link.isPaired {
                Menu {
                    Button("Mac 등록 해제", role: .destructive) { confirmReset = true }
                } label: {
                    Image(systemName: "ellipsis")
                        .padding(.horizontal, 9)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("등록 설정")
            }
        }
        .foregroundStyle(accent)
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 18) {
            PixelApple(cpu: nil, staticColors: true)
                .frame(width: 57, height: 57)
                .accessibilityHidden(true)
            Text("Mac 등록").font(.title.bold())
            Text("USB 케이블을 연결하고 Mac에서 MacLounge를 여세요.")
                .foregroundStyle(.secondary)
            if let code = link.pairingCode {
                Text(code)
                    .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                    .foregroundStyle(accent)
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
                    .accessibilityIdentifier("pairingCode")
                Text("Mac의 등록 화면에 이 코드를 입력하세요. 코드는 2분 동안 유효합니다.")
                    .foregroundStyle(.secondary)
            }
            Button(link.pairingCode == nil ? "등록 코드 표시" : "새 등록 코드") { link.beginPairing() }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .foregroundStyle(.black)
                .accessibilityIdentifier("pairingButton")
        }
        .padding(23)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(surface, in: RoundedRectangle(cornerRadius: 22))
    }

    private var display: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                PixelApple(cpu: link.metrics?.cpuPercent, staticColors: reduceMotion || link.status != .live)
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
                Spacer()
                Label(statusTitle, systemImage: link.status == .live ? "cable.connector" : "clock")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(link.status == .live ? accent : Color.orange)
                    .accessibilityIdentifier("linkStatus")
            }
            if link.status == .stale {
                Text("마지막으로 받은 지표를 표시 중입니다.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Divider()
            metric("CPU", value: cpu)
            metric("메모리", value: memory)
            metric("디스크 여유", value: capacity(link.metrics?.diskFree))
        }
        .padding(20)
        .background(surface, in: RoundedRectangle(cornerRadius: 22))
    }

    private var favorites: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("즐겨찾기")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                ForEach(MacAction.allCases) { action in
                    Button { selected = action } label: {
                        Image(systemName: action.icon)
                            .font(.body.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(selected == action ? accent.opacity(0.18) : surface,
                                        in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(selected == action ? accent : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(action.title)
                    .accessibilityAddTraits(selected == action ? .isSelected : [])
                    .accessibilityIdentifier(action.rawValue)
                }
            }
            Text(selected.title)
                .font(.callout.weight(.semibold))
                .frame(maxWidth: .infinity)
            ControlWheel(
                tint: accent,
                canRun: link.status == .live && !link.actionQueue.isPending,
                select: move,
                run: { link.request(selected) }
            )
            .frame(maxWidth: .infinity)
            if let feedback = link.actionQueue.feedback {
                Text(feedback.title)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("actionFeedback")
            }
        }
    }

    private func move(_ offset: Int) {
        let actions = MacAction.allCases
        guard let index = actions.firstIndex(of: selected) else { return }
        selected = actions[(index + offset + actions.count) % actions.count]
    }

    private var statusTitle: String {
        switch link.status {
        case .waiting: "USB 대기"
        case .live: "USB 연결"
        case .stale: "갱신 중단"
        }
    }

    private var cpu: String {
        guard let value = link.metrics?.cpuPercent else { return "—" }
        return (min(100, max(0, value)) / 100).formatted(.percent.precision(.fractionLength(0)))
    }

    private var memory: String {
        guard let metrics = link.metrics, let used = metrics.memoryUsed else { return "—" }
        return "\(capacity(used)) / \(capacity(metrics.memoryTotal))"
    }

    private func capacity(_ value: UInt64?) -> String {
        guard let value else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .decimal)
    }

    private func metric(_ title: String, value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(value).font(.system(.body, design: .monospaced).weight(.semibold))
            }
            VStack(alignment: .leading) {
                Text(title).foregroundStyle(.secondary)
                Text(value).font(.system(.body, design: .monospaced).weight(.semibold))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityIdentifier("metric-\(title)")
    }
}

private extension MacAction {
    var title: String {
        switch self {
        case .openFolder: "폴더 열기"
        case .showWindows: "모든 창 보기"
        case .captureScreen: "화면 캡처"
        }
    }

    var icon: String {
        switch self {
        case .openFolder: "folder"
        case .showWindows: "rectangle.3.group"
        case .captureScreen: "camera"
        }
    }
}

private extension ActionQueue.Feedback {
    var title: String {
        switch self {
        case .sending: "Mac에 요청 중"
        case .result(.completed): "실행 완료"
        case .result(.screenRecordingDenied): "Mac에서 화면 기록 권한을 허용하세요."
        case .result(.failed): "실행하지 못했습니다. Mac에서 설정을 확인하세요."
        case .unconfirmed: "실행 결과를 확인하지 못했습니다."
        }
    }
}
