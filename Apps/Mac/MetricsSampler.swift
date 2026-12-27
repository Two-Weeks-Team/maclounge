import Darwin
import Foundation
import MacLoungeKit

struct MetricsSampler {
    private var cpuTicks: (busy: UInt32, idle: UInt32)?
    /// The volume the home folder is on, so readings from another volume are never mixed in.
    private(set) var volume = "home"
    private(set) var disk = DiskReading.notCollected

    mutating func snapshot(pressure: MemoryPressure? = nil) -> Metrics {
        let total = ProcessInfo.processInfo.physicalMemory
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let id = try? home.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        volume = id ?? "home" // Legacy storage identity, never evidence of a known disk.
        disk = DiskReading.read(volume: { id }, capacity: {
            try FileManager.default.attributesOfFileSystem(forPath: home.path)
        })
        return Metrics(
            cpuPercent: cpuPercent(),
            memoryUsed: usedMemory().map { min($0, total) },
            memoryTotal: total,
            diskFree: disk.free,
            memoryPressure: pressure,
            diskTotal: disk.total
        )
    }

    private mutating func cpuPercent() -> Double? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            cpuTicks = nil
            return nil
        }
        let (user, system, idle, nice) = info.cpu_ticks
        let busy = user &+ system &+ nice
        defer { cpuTicks = (busy, idle) }
        guard let old = cpuTicks else { return nil }
        let busyDelta = Double(busy &- old.busy)
        let total = busyDelta + Double(idle &- old.idle)
        return total > 0 ? busyDelta * 100 / total : nil
    }

    private func usedMemory() -> UInt64? {
        var info = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pages = UInt64(info.internal_page_count) + UInt64(info.wire_count) + UInt64(info.compressor_page_count)
        return (pages - min(pages, UInt64(info.purgeable_count))) * UInt64(vm_kernel_page_size)
    }
}
