import Foundation

struct DiskUsage {
    let free: Int64
    let capacity: Int64
    var used: Int64 { capacity - free }
    var fraction: Double { Double(used) / Double(capacity) }

    init?(free: Int64, capacity: Int64?) {
        guard let capacity, capacity > 0, free >= 0, free <= capacity else { return nil }
        self.free = free
        self.capacity = capacity
    }

    static func current() -> DiskUsage? {
        var data = statvfs()
        guard statvfs("/System/Volumes/Data", &data) == 0 else { return nil }
        return DiskUsage(free: Int64(data.f_bavail) * Int64(data.f_frsize),
                         capacity: Int64(data.f_blocks) * Int64(data.f_frsize))
    }
}

enum ReviewFilter: CaseIterable {
    case all, check, protected, later
}

struct ReviewList {
    let groups: [ReportGroup]
    let pending: Set<String>
    init(_ groups: [ReportGroup], pending: Set<String>) {
        self.groups = groups.sorted {
            $0.private == $1.private ? $0.id < $1.id : $0.private > $1.private
        }
        self.pending = pending.intersection(groups.filter { $0.decision != .protect }.map(\.id))
    }

    func rows(_ filter: ReviewFilter) -> [ReportGroup] {
        switch filter {
        case .all: return groups
        case .check: return groups.filter { $0.decision == .review || $0.decision == .hold }
        case .protected: return groups.filter { $0.decision == .protect }
        case .later: return groups.filter { pending.contains($0.id) }
        }
    }

    func chosen(_ id: String?, filter: ReviewFilter) -> ReportGroup? {
        let available = rows(filter)
        return available.first { $0.id == id } ?? available.first
    }
}
