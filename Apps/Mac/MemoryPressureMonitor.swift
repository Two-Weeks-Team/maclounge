import Darwin
import Foundation
import MacLoungeKit

@MainActor
final class MemoryPressureMonitor {
    private let source: DispatchSourceMemoryPressure
    private var latestEvent: MemoryPressure?

    init() {
        source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.latestEvent = MemoryPressure(systemFlags: self.source.data.rawValue)
            }
        }
        source.activate()
    }

    deinit { source.cancel() }

    func current() -> MemoryPressure? {
        var flags: Int32 = 0
        var count = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &flags, &count, nil, 0) == 0 else {
            return latestEvent
        }
        guard count == MemoryLayout<Int32>.size, flags >= 0 else { return nil }
        return MemoryPressure(systemFlags: UInt(flags))
    }
}
