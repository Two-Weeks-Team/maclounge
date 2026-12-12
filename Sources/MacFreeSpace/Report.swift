import Foundation
import Darwin

enum ContentInspection: String, CaseIterable {
    case off, duplicates, logs, documents
    var arguments: [String] {
        switch self {
        case .off: return []
        case .duplicates: return ["--duplicates"]
        case .logs: return ["--archive", "logs"]
        case .documents: return ["--archive", "documents"]
        }
    }
    static func parse(duplicates: Bool, archive: String?) throws -> ContentInspection {
        guard !(duplicates && archive != nil), archive == nil || ["logs", "documents"].contains(archive!) else {
            throw NSError(domain: "Options", code: 1, userInfo: [NSLocalizedDescriptionKey: "내용 검사 옵션 충돌 또는 잘못된 값 / Invalid content inspection options"])
        }
        return archive.flatMap(ContentInspection.init(rawValue:)) ?? (duplicates ? .duplicates : .off)
    }
}

enum RenderOutput {
    static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .withoutOverwriting)
    }
}

struct ArchiveSummary: Decodable {
    let excluded: [String: Int64]?
    let measurements: [String: Int64]
    let estimatedAllocation: Int64
    let reserve: Int64
    let eligibleToReplace: Bool
}

enum Decision: String, Decodable { case protect, hold, keep, review }
enum Reason: String, Decodable { case protected, unknown, reuse, needsCheck = "needs-check", partial }
struct CopyGroup: Decodable {
    let copies: Int64
    let size: Int64
}
struct DuplicateSummary: Decodable {
    let excluded: [String: Int64]?
    let hashed: Int64?
    let matches: [CopyGroup]?
    let extraCopies: Int64
    let extraLogical: Int64
    let reclaimable: Int64
    let selected: Int64
}
struct GitObservation: Decodable { let decision: String }
struct DeveloperSummary: Decodable {
    let truncated: Bool?
    let protected_tool_directories: Int64?
    var totalExcluded: Int64 { excluded + (protected_tool_directories ?? 0) }
    let git: [GitObservation]
    let directories_observed: Int64
    let failures: Int64
    let excluded: Int64
    let complete: Bool
}
struct ReportGroup: Decodable, Identifiable {
    let id: String
    let files: Int64
    let `private`: Int64
    let decision: Decision
    let reason: Reason
}
struct Report: Decodable {
    static let snapshotLimit = 8_000_000
    private static let protected: Set<String> = [
        "backups", "system-data", "recovery", "ai-history", "ai-profiles", "orca-app",
        "workspace-history", "workspaces", "docker", "system-variable", "other-users"
    ]

    var analysisSkipped: Int64 {
        (duplicates?.excluded ?? archive?.excluded ?? [:]).values.reduce(0, +)
    }
    var analysisErrors: Int64 {
        (duplicates?.excluded ?? archive?.excluded ?? [:]).filter { $0.key.hasPrefix("errno") }.values.reduce(0, +)
    }
    var incomplete: Bool {
        partial || (unknownFiles ?? 0) > 0 ||
            exclusions?.contains(where: { $0.value > 0 && !["duplicateLink", "linkOrSpecial"].contains($0.key) }) == true ||
            analysisSkipped > 0 || developer?.truncated == true ||
            (developer?.failures ?? 0) > 0 || (developer?.totalExcluded ?? 0) > 0
    }
    let schema: Int
    let free: Int64
    let projectedFree: Int64
    let conditionalBytes: Int64
    let files: Int64
    let `private`: Int64
    let allocated: Int64
    let logical: Int64
    let partial: Bool
    let skipped: Int64
    let groups: [ReportGroup]
    let duplicates: DuplicateSummary?
    let developer: DeveloperSummary?
    let archive: ArchiveSummary?
    let capacity: Int64?
    let endUTC: String?
    let exclusions: [String: Int64]?
    let volumeUsed: Int64?
    let unattributed: Int64?
    let unknownFiles: Int64?

    static func snapshot(at url: URL) throws -> Report {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size > 0, before.st_size <= snapshotLimit,
              let data = try file.read(upToCount: snapshotLimit + 1), data.count == before.st_size,
              fstat(fd, &after) == 0, after.st_size == before.st_size,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try read(data)
    }

    static func read(_ data: Data) throws -> Report {
        let report = try JSONDecoder().decode(Report.self, from: data)
        guard report.groups.count <= 128, (report.developer?.git.count ?? 0) <= 5000,
              (report.duplicates?.hashed ?? 0) >= 0 else { throw CocoaError(.fileReadCorruptFile) }
        var budget = Int64.max
        for value in (report.duplicates?.excluded ?? report.archive?.excluded ?? [:]).values {
            guard value >= 0, value <= budget else { throw CocoaError(.fileReadCorruptFile) }
            budget -= value
        }
        var remainingFiles = report.files
        var remainingBytes = report.private
        for group in report.groups {
            guard group.id.utf8.count <= 80,
                  !protected.contains(group.id) || (group.decision == .protect && group.reason == .protected),
                  group.files >= 0, group.private >= 0,
                  group.files <= remainingFiles, group.private <= remainingBytes else {
                throw NSError(domain: "Report", code: 5)
            }
            remainingFiles -= group.files
            remainingBytes -= group.private
        }
        guard report.schema == 1,
              remainingFiles == 0, remainingBytes == 0, report.projectedFree == report.free,
              [report.free, report.projectedFree, report.conditionalBytes, report.files,
               report.private, report.allocated, report.logical, report.skipped].allSatisfy({ $0 >= 0 }),
              report.groups.allSatisfy({ !$0.id.isEmpty && $0.files >= 0 && $0.private >= 0 }),
              Set(report.groups.map(\.id)).count == report.groups.count,
              !report.projectedFree.addingReportingOverflow(report.conditionalBytes).overflow
        else { throw NSError(domain: "Report", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid report contract / 보고서 계약 오류"]) }
        if let capacity = report.capacity, capacity < report.free + report.conditionalBytes || capacity <= 0 {
            throw NSError(domain: "Report", code: 6)
        }
        if let exclusions = report.exclusions {
            var remaining = report.skipped
            for value in exclusions.values {
                guard value >= 0, value <= remaining else { throw NSError(domain: "Report", code: 7) }
                remaining -= value
            }
            guard remaining == 0 else { throw NSError(domain: "Report", code: 7) }
        }
        if let duplicate = report.duplicates {
            var compared = duplicate.hashed ?? report.files
            var logical = report.logical
            guard duplicate.extraCopies == 0 || duplicate.matches != nil,
                  compared <= report.files, (duplicate.extraCopies == 0 || duplicate.extraCopies < compared),
                  (duplicate.extraCopies == 0) == (duplicate.extraLogical == 0),
                  duplicate.extraLogical >= duplicate.extraCopies,
                  duplicate.extraLogical <= report.logical else { throw CocoaError(.fileReadCorruptFile) }
            if let matches = duplicate.matches {
                var copies = duplicate.extraCopies
                var bytes = duplicate.extraLogical
                for group in matches {
                    guard group.copies >= 2, group.copies <= compared, group.size > 0,
                          group.copies <= logical / group.size, group.copies - 1 <= copies,
                          (group.copies - 1) <= bytes / group.size else { throw NSError(domain: "Report", code: 8) }
                    compared -= group.copies
                    logical -= group.copies * group.size
                    copies -= group.copies - 1
                    bytes -= (group.copies - 1) * group.size
                }
                guard copies == 0, bytes == 0 else { throw NSError(domain: "Report", code: 8) }
            }
            guard [duplicate.extraCopies, duplicate.extraLogical, duplicate.reclaimable, duplicate.selected].allSatisfy({ $0 >= 0 }), duplicate.selected == 0, duplicate.reclaimable == 0 else {
                throw NSError(domain: "Report", code: 2)
            }
        }
        if let developer = report.developer {
            let protectedCount = developer.protected_tool_directories ?? 0
            guard [developer.directories_observed, developer.failures, developer.excluded, protectedCount].allSatisfy({ $0 >= 0 }),
                  !developer.excluded.addingReportingOverflow(protectedCount).overflow else { throw NSError(domain: "Report", code: 3) }
        }
        if let archive = report.archive {
            guard report.duplicates == nil,
                  !archive.estimatedAllocation.addingReportingOverflow(archive.reserve).overflow,
                  archive.measurements.values.allSatisfy({ $0 >= 0 }), archive.estimatedAllocation >= 0, archive.reserve >= 0, !archive.eligibleToReplace else { throw NSError(domain: "Report", code: 4) }
            let source = archive.measurements["private"] ?? 0
            let cost = archive.estimatedAllocation + archive.reserve
            let files = archive.measurements["files"] ?? 0
            let frames = archive.measurements["frameBytes"] ?? 0
            let index = archive.measurements["indexBytes"] ?? 0
            guard (archive.measurements["verifiedPaths"] ?? 0) == files,
                  archive.reserve == (files > 0 ? 1_048_576 : 0),
                  frames <= archive.estimatedAllocation, index <= archive.estimatedAllocation - frames,
                  files > 0 ? (frames > 0 && index > 0) : (source == 0 && cost == 0) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard source <= report.private, (archive.measurements["files"] ?? 0) <= report.files,
                  (archive.measurements["logical"] ?? 0) <= report.logical,
                  report.conditionalBytes == max(0, source - cost),
                  report.conditionalBytes == 0 || (archive.measurements["files"] ?? 0) > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
        } else if report.conditionalBytes != 0 {
            throw CocoaError(.fileReadCorruptFile)
        }
        return report
    }
}
