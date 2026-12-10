import Foundation
import IOKit.ps

/// Chooses how much parallel work to run from core topology, power source, Low Power Mode and
/// thermal state. It is evaluated at the start of every batch, so plugging in or heating up
/// changes the next batch immediately. Nothing runs when no job is active.
enum ThermalAwareTaskScheduler {
    struct Budget: Sendable, CustomStringConvertible {
        let concurrency: Int
        let priority: TaskPriority
        let reason: String
        var description: String { "\(concurrency) in parallelo · \(reason)" }
    }

    static var performanceCores: Int { sysctlInt("hw.perflevel0.logicalcpu") ?? ProcessInfo.processInfo.activeProcessorCount }
    static var efficiencyCores: Int { sysctlInt("hw.perflevel1.logicalcpu") ?? 0 }

    static var isOnBattery: Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPMBatteryPowerKey
    }

    static func currentBudget(ioBound: Bool = false) -> Budget {
        let info = ProcessInfo.processInfo
        let active = max(1, info.activeProcessorCount)
        let pCores = max(1, min(performanceCores, active))

        switch info.thermalState {
        case .critical:
            return Budget(concurrency: 1, priority: .background, reason: "temperatura critica")
        case .serious:
            return Budget(concurrency: max(1, efficiencyCores / 2), priority: .background, reason: "temperatura elevata")
        default:
            break
        }
        if info.isLowPowerModeEnabled {
            return Budget(concurrency: max(1, min(2, efficiencyCores)), priority: .background, reason: "Risparmio energia attivo")
        }
        if isOnBattery {
            // Efficiency cores first: half the P-cores at most.
            let limit = max(2, min(active / 2, max(efficiencyCores, pCores / 2)))
            return Budget(concurrency: ioBound ? limit + 2 : limit, priority: .utility, reason: "a batteria")
        }
        let base = info.thermalState == .fair ? max(2, pCores - 2) : pCores
        return Budget(concurrency: ioBound ? min(active, base + 4) : base, priority: .userInitiated, reason: "alimentato")
    }

    /// Bounded parallel map that keeps the result order and stops early on cancellation.
    static func map<Input: Sendable, Output: Sendable>(_ inputs: [Input],
                                                        ioBound: Bool = false,
                                                        _ transform: @escaping @Sendable (Input) async -> Output) async -> [Output] {
        guard !inputs.isEmpty else { return [] }
        let budget = currentBudget(ioBound: ioBound)
        // Keeps a user-started job from being throttled by App Nap while it runs, but still lets
        // the Mac sleep when idle. The assertion ends with the job.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                             reason: "ToolKit: elaborazione richiesta dall'utente")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        return await withTaskGroup(of: (Int, Output).self) { group in
            var results = [Output?](repeating: nil, count: inputs.count)
            var next = 0
            let initial = min(budget.concurrency, inputs.count)
            for _ in 0..<initial {
                let index = next, input = inputs[index]
                group.addTask(priority: budget.priority) { (index, await transform(input)) }
                next += 1
            }
            while let (index, output) = await group.next() {
                results[index] = output
                if Task.isCancelled { group.cancelAll(); continue }
                if next < inputs.count {
                    let i = next, input = inputs[i]
                    group.addTask(priority: budget.priority) { (i, await transform(input)) }
                    next += 1
                }
            }
            return results.compactMap { $0 }
        }
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }
}
