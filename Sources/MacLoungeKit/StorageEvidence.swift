import Foundation

/// What the Mac tells the lounge about disk pressure, as plain text the agent reads as evidence. Numbers only: no file,
/// folder or volume path, and no job's working path.
public enum StorageEvidence {
    static func gigabytes(_ bytes: UInt64) -> String { String(format: "%.2fGB", Double(bytes) / 1e9) }

    static let stageNames: [StorageStage: String] = [
        .clear: "정상", .attention: "관심", .caution: "주의", .warning: "경고", .urgent: "긴급",
    ]

    /// The stage, what is free, every reason with the policy version, and the trend when one is known.
    public static func pressure(_ alert: StorageAlert, outlook: StorageTrend.Outlook) -> String {
        var lines = ["단계: \(stageNames[alert.stage] ?? "?") (회차 \(alert.episode.uuidString.prefix(8)), 정책 판본 \(alert.policy))"]
        if let total = alert.total, total > 0 {
            let share = String(format: "%.1f", Double(alert.free) * 100 / Double(total))
            lines.append("여유: \(gigabytes(alert.free)) / 전체 \(gigabytes(total)) (\(share)%)")
        } else {
            lines.append("여유: \(gigabytes(alert.free)) (전체 용량을 읽지 못해 비율 판단 제외)")
        }
        for reason in alert.reasons {
            switch reason {
            case let .belowTarget(short): lines.append("사유: 개인 목표보다 \(gigabytes(short)) 부족")
            case let .ratio(stage, limit):
                lines.append("사유: 여유가 전체의 \(Int((limit * 100).rounded()))% 이하 (\(stageNames[stage] ?? "?"))")
            case let .absolute(threshold): lines.append("사유: 사용자 알림 기준 \(gigabytes(threshold)) 미만이 2분 이상 지속")
            case let .runsOut(hours): lines.append(String(format: "사유: 지금 속도면 약 %.1f시간 뒤 소진", hours))
            case let .jobNeeds(bytes): lines.append("사유: 진행 중 작업이 예비 포함 \(gigabytes(bytes))를 더 필요로 할 수 있음")
            case .jobUnknown: lines.append("사유: 필요량을 모르는 작업이 진행 중")
            }
        }
        switch outlook {
        case .unknown: lines.append("추세: 표본이 부족해 판단하지 않음")
        case .steady: lines.append("추세: 줄어들지 않음")
        case let .dropping(perHour): lines.append("추세: 최근 1시간 시간당 \(gigabytes(UInt64(perHour))) 감소, 하루 추세와 달라 소진 시각은 내지 않음")
        case let .runsOut(seconds, perHour, window):
            lines.append(String(format: "추세: 최근 %d시간 기준 시간당 %@ 감소, 약 %.1f시간 뒤 소진 예상",
                                Int(window / 3600), gigabytes(UInt64(perHour)), seconds / 3600))
        }
        lines.append("측정 시각: \(ISO8601DateFormatter().string(from: alert.date))")
        return lines.joined(separator: "\n")
    }

    /// A job's label as sent: a short plain word or it is left out. Anything that could be a path, a line break or
    /// another free-form text stays on the Mac.
    static func label(_ text: String) -> String? {
        guard (1...40).contains(text.count),
              text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else { return nil }
        return text
    }

    /// What the lounge is told when the jobs file could not be read: unknown, not "no jobs".
    public static let jobsUnknown = "작업 기록: 읽지 못함 (진행 중 작업과 이력 모두 미상)"

    /// Running jobs and the last finished runs: what each was expected to use and what it used.
    public static func jobs(_ jobs: StorageJobs, limit: Int = 5) -> String {
        func name(_ key: StorageJobKey) -> String {
            let parts = [key.project, key.tool, key.version, key.os, key.model].filter { !$0.isEmpty }
            let kept = parts.compactMap(label)
            let named = kept.isEmpty ? "이름 생략" : kept.joined(separator: " · ")
            return kept.count < parts.count ? named + " (일부 이름 생략)" : named
        }
        var lines: [String] = []
        if jobs.running.isEmpty {
            lines.append("진행 중 작업: 없음")
        }
        for run in jobs.running {
            let expected = run.expected.map(gigabytes) ?? "모름"
            lines.append("진행 중: \(name(run.key)), 예상 \(expected), 지금까지 \(gigabytes(run.peak)) 사용" + (run.forced ? ", 강제 실행" : ""))
        }
        lines.append("진행 중 작업의 남은 예상 사용량: \(gigabytes(jobs.reserved))" + (jobs.runningUnknown ? " (필요량을 모르는 작업 포함)" : ""))
        let recent = jobs.done.suffix(limit)
        if recent.isEmpty { lines.append("최근 완료 작업: 기록 없음") }
        for run in recent.reversed() {
            let result = run.exitCode.map { $0 == 0 ? "성공" : "실패(\($0))" } ?? "결과 모름"
            lines.append("완료: \(name(run.key)), 최대 \(gigabytes(run.peak)) 사용, \(result)")
        }
        if !jobs.abandoned.isEmpty { lines.append("중단되어 기록이 끊긴 작업: \(jobs.abandoned.count)건") }
        return lines.joined(separator: "\n")
    }
}
