import CoreGraphics
import MacLoungeKit
import SwiftUI

@main
struct MacLoungeMacApp: App {
    @StateObject private var link = MacLink()

    var body: some Scene {
        Window("MacLounge", id: "dashboard") {
            MacView(link: link)
                .frame(minWidth: 450)
                .padding(24)
                .task { await link.run() }
        }
        .defaultSize(width: 510, height: 500)
    }
}

private struct MacView: View {
    @ObservedObject var link: MacLink
    @State private var selectedDevice = ""
    @State private var code = ""
    @State private var confirmReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("MacLounge").font(.largeTitle.weight(.semibold))
                Label(statusTitle, systemImage: link.status == .live ? "cable.connector" : "iphone")
                    .foregroundStyle(.secondary)
                if let message = link.message {
                    Text(message).font(.callout).foregroundStyle(.orange)
                }
            }
            if link.needsPairing {
                pairing
            } else {
                Text("USB 갱신 \(link.pollCount)회").monospacedDigit()
                Button("iPhone 등록 해제", role: .destructive) { confirmReset = true }
            }
            Toggle("iPhone에 디스크 여유 공간 표시", isOn: $link.sharesDiskSpace)
            if let free = link.metrics?.diskFree {
                Text("Mac 디스크 여유 \(ByteCountFormatter.string(fromByteCount: Int64(clamping: free), countStyle: .decimal))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("즐겨찾기 폴더").font(.headline)
                Text(link.folder.path(percentEncoded: false)).textSelection(.enabled)
                HStack {
                    Button("폴더 선택…") { link.pickFolder() }
                    Button("다운로드로 복원") { link.useDownloads() }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text("화면 캡처").font(.headline)
                Text("캡처한 PNG는 이 Mac의 그림/MacLounge 폴더에 저장됩니다.")
                    .foregroundStyle(.secondary)
                Button("화면 기록 권한 요청") { _ = CGRequestScreenCaptureAccess() }
            }
            Spacer(minLength: 0)
        }
        .confirmationDialog("iPhone 등록을 해제할까요?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("등록 해제", role: .destructive) { link.forgetDevice() }
        } message: {
            Text("다시 등록하려면 iPhone에서도 기존 등록을 해제하세요.")
        }
        .onChange(of: link.devices, initial: true) { _, devices in
            if !devices.contains(where: { $0.id == selectedDevice }) {
                selectedDevice = devices.first?.id ?? ""
            }
        }
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("iPhone에 Mac 상태를 표시하고 Mac 동작을 실행합니다. iPhone에 표시된 등록 코드를 입력하세요.")
                .foregroundStyle(.secondary)
            if !link.devices.isEmpty {
                Picker("USB 기기", selection: $selectedDevice) {
                    ForEach(link.devices) { device in Text(device.label).tag(device.id) }
                }
                HStack {
                    TextField("6자리 등록 코드", text: $code)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("pairingCodeField")
                        .onSubmit(register)
                    Button("등록", action: register)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canRegister)
                }
            }
        }
    }

    private var canRegister: Bool {
        link.canPair && !selectedDevice.isEmpty && code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    private func register() {
        guard canRegister else { return }
        Task {
            await link.pair(deviceID: selectedDevice, code: code)
            if !link.needsPairing { code = "" }
        }
    }

    private var statusTitle: String {
        switch link.status {
        case .waiting: "USB 기기 등록 대기"
        case .paired: "등록 완료 · 첫 갱신 대기"
        case .live: "USB 연결"
        case .disconnected: "연결 대기 · iPhone에서 앱을 열고 케이블을 확인하세요"
        case .rejected: "iPhone이 등록을 확인하지 못했습니다"
        }
    }
}
