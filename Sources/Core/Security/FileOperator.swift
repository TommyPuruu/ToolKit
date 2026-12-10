import AppKit
import Foundation

struct OperationReport: Sendable {
    var completed = 0
    var freedBytes: Int64 = 0
    var failures: [String] = []

    var summary: String {
        var text = "\(completed) operazioni completate"
        if freedBytes > 0 { text += ", \(ByteFormatter.string(freedBytes)) liberati" }
        if !failures.isEmpty { text += ", \(failures.count) non riuscite" }
        return text
    }
}

/// The only component that changes the file system or system state. It accepts nothing but an
/// `ApprovedPlan` and re-validates every path with `FileSystemGuard` right before acting.
enum FileOperator {
    static func execute(_ approved: ApprovedPlan) async -> OperationReport {
        var report = OperationReport()
        var privilegedRemovals: [(URL, Int64)] = []

        for item in approved.plan.items {
            if Task.isCancelled { report.failures.append("Operazione annullata"); break }
            do {
                switch item.operation {
                case let .removeItem(url, context):
                    try ensure(url, context)
                    do {
                        try remove(url, mode: approved.deletionMode)
                        report.completed += 1
                        report.freedBytes += item.bytes
                    } catch let error as CocoaError where error.code == .fileWriteNoPermission && !url.canonicalPath.hasPrefix(NSHomeDirectory()) {
                        privilegedRemovals.append((url, item.bytes))
                    }

                case let .removeBundleResources(app, resources):
                    for resource in resources { try ensure(resource, .bundleMaintenance) }
                    for resource in resources { try remove(resource, mode: approved.deletionMode) }
                    try await CodeSignInspector.adHocResign(app)
                    report.completed += 1
                    report.freedBytes += item.bytes

                case let .thinBinaries(app, executables, keep):
                    for executable in executables {
                        try ensure(executable, .bundleMaintenance)
                        try await UniversalBinaryThinner.thin(executable, keeping: keep)
                    }
                    try await CodeSignInspector.adHocResign(app)
                    report.completed += 1
                    report.freedBytes += item.bytes

                case let .deleteSimulator(udid, url):
                    try ensure(url, .junkCleanup)
                    try await ProcessRunner.runChecked(URL(filePath: "/usr/bin/xcrun"), arguments: ["simctl", "delete", udid])
                    report.completed += 1
                    report.freedBytes += item.bytes

                case let .replaceFile(original, optimized):
                    try ensure(original, .userSelection)
                    try replace(original, with: optimized)
                    report.completed += 1
                    report.freedBytes += item.bytes

                case .purgeInactiveMemory:
                    try await PrivilegedExecutor.run("/usr/sbin/purge", arguments: [],
                                                     prompt: "ToolKit deve liberare la memoria inattiva (purge).")
                    report.completed += 1

                case let .terminateApp(pid, _, force):
                    guard let app = NSRunningApplication(processIdentifier: pid) else { report.completed += 1; continue }
                    let ok = await MainActor.run { force ? app.forceTerminate() : app.terminate() }
                    if ok { report.completed += 1 } else { report.failures.append("\(item.title): l'app ha rifiutato la chiusura") }
                }
            } catch {
                report.failures.append("\(item.title): \(error.localizedDescription)")
            }
        }

        if !privilegedRemovals.isEmpty {
            do {
                try await PrivilegedExecutor.remove(privilegedRemovals.map(\.0))
                report.completed += privilegedRemovals.count
                report.freedBytes += privilegedRemovals.reduce(0) { $0 + $1.1 }
            } catch {
                report.failures.append("Elementi di sistema: \(error.localizedDescription)")
            }
        }
        return report
    }

    // MARK: Primitives

    private static func ensure(_ url: URL, _ context: GuardContext) throws {
        if case .denied(let reason) = FileSystemGuard.shared.check(url, for: context) {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "Bloccato dalle regole di sicurezza: \(reason)"])
        }
    }

    private static func remove(_ url: URL, mode: DeletionMode) throws {
        let path = url.canonicalPath
        // Items that are already in a trash can only be removed permanently.
        let alreadyInTrash = path.hasPrefix(FileSystemPaths.inHome(".Trash").canonicalPath + "/") || path.contains("/.Trashes/")
        if mode == .moveToTrash && !alreadyInTrash {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } else {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Swaps in the optimized file, keeps the original in the Trash and restores dates, permissions and tags.
    private static func replace(_ original: URL, with optimized: URL) throws {
        let fm = FileManager.default
        let attributes = try fm.attributesOfItem(atPath: original.path(percentEncoded: false))
        let tags = try? original.resourceValues(forKeys: [.tagNamesKey]).tagNames
        let staging = original.deletingLastPathComponent().appending(path: ".\(original.lastPathComponent).toolkit-\(UUID().uuidString.prefix(6))")
        try fm.copyItem(at: optimized, to: staging)
        do {
            try fm.trashItem(at: original, resultingItemURL: nil)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        try fm.moveItem(at: staging, to: original)
        var keep: [FileAttributeKey: Any] = [:]
        for key in [FileAttributeKey.creationDate, .modificationDate, .posixPermissions] {
            if let value = attributes[key] { keep[key] = value }
        }
        try? fm.setAttributes(keep, ofItemAtPath: original.path(percentEncoded: false))
        if let tags, !tags.isEmpty {
            try? (original as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
        }
    }
}
