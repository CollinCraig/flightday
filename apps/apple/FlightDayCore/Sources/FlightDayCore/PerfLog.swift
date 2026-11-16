import Foundation
import os

/// Measurement runs only: with `OW_PERF=<file>` in the launch environment the app appends one line every 15 s with its
/// memory footprint, and the globe adds its frames per second. Nothing is written, and nothing extra runs, without it.
public enum PerfLog {
    public static let path: String? = ProcessInfo.processInfo.environment["OW_PERF"]
    public static var enabled: Bool { path != nil }
    private static let lock = OSAllocatedUnfairLock()
    private static let started = Date()

    public static func write(_ line: String) {
        guard let path else { return }
        let text = String(format: "%6.0f s  %@\n", Date().timeIntervalSince(started), line)
        lock.withLock {
            if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
            else { try? Data(text.utf8).write(to: URL(fileURLWithPath: path)) }
        }
    }

    /// Physical memory footprint in MB — the number Xcode's memory gauge and jetsam use.
    public static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    public static func startMemoryLog(note: @escaping @Sendable () async -> String) {
        guard enabled else { return }
        Task.detached {
            while !Task.isCancelled {
                write(String(format: "mem %.1f MB  %@", footprintMB(), await note()))
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
}
