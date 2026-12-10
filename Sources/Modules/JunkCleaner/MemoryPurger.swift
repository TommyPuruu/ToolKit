import AppKit
import ApplicationServices
import Darwin
import Foundation

/// On-demand only: reads VM statistics and running apps when the user opens the panel or presses
/// Refresh. There is no timer and no monitoring in the background.
enum MemoryPurger {
    struct MemorySnapshot: Sendable {
        var total: UInt64 = ProcessInfo.processInfo.physicalMemory
        var free: UInt64 = 0
        var active: UInt64 = 0
        var inactive: UInt64 = 0
        var wired: UInt64 = 0
        var compressed: UInt64 = 0
        var purgeable: UInt64 = 0
        var fileBacked: UInt64 = 0

        var used: UInt64 { active + wired + compressed }
        var reclaimable: UInt64 { inactive + purgeable }
        var pressure: Double { total == 0 ? 0 : Double(used) / Double(total) }
    }

    struct AppProcess: Identifiable, Sendable, Hashable {
        var id: Int32 { pid }
        let pid: Int32
        let name: String
        let bundleIdentifier: String?
        let memoryFootprint: UInt64
        let isResponding: Bool?
    }

    static func snapshot() -> MemorySnapshot {
        var snapshot = MemorySnapshot()
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return snapshot }
        let page = UInt64(getpagesize())
        snapshot.free = UInt64(stats.free_count) * page
        snapshot.active = UInt64(stats.active_count) * page
        snapshot.inactive = UInt64(stats.inactive_count) * page
        snapshot.wired = UInt64(stats.wire_count) * page
        snapshot.compressed = UInt64(stats.compressor_page_count) * page
        snapshot.purgeable = UInt64(stats.purgeable_count) * page
        snapshot.fileBacked = UInt64(stats.external_page_count) * page
        return snapshot
    }

    /// Regular (Dock) apps with their physical footprint. Responsiveness is probed through the
    /// Accessibility API with a short timeout, only when the user granted Accessibility.
    @MainActor
    static func userApps() async -> [AppProcess] {
        let trusted = AXIsProcessTrusted()
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != getpid()
        }
        let entries: [(Int32, String, String?)] = apps.map { ($0.processIdentifier, $0.localizedName ?? "App", $0.bundleIdentifier) }
        return await ThermalAwareTaskScheduler.map(entries) { pid, name, bundle in
            AppProcess(pid: pid, name: name, bundleIdentifier: bundle,
                       memoryFootprint: footprint(pid),
                       isResponding: trusted ? probeResponsiveness(pid) : nil)
        }.sorted { lhs, rhs in
            if (lhs.isResponding == false) != (rhs.isResponding == false) { return lhs.isResponding == false }
            return lhs.memoryFootprint > rhs.memoryFootprint
        }
    }

    nonisolated static func footprint(_ pid: Int32) -> UInt64 {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? info.ri_phys_footprint : 0
    }

    /// A hung app does not answer AX requests: `kAXErrorCannotComplete` after the timeout.
    nonisolated static func probeResponsiveness(_ pid: Int32) -> Bool {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 1.5)
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
        return error != .cannotComplete
    }
}
