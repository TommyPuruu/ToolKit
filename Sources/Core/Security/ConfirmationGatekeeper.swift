import Foundation
import Observation

/// A single change the app wants to make. Nothing here runs by itself: it is data that the
/// user reviews in `ConfirmationSheetView` and that only `FileOperator` can execute, and only
/// through an `ApprovedPlan`.
enum PlannedOperation: Sendable, Hashable {
    case removeItem(URL, context: GuardContext)
    case removeBundleResources(app: URL, resources: [URL])
    case thinBinaries(app: URL, executables: [URL], keepArchitecture: String)
    case deleteSimulator(udid: String, url: URL)
    case replaceFile(original: URL, optimized: URL)
    case purgeInactiveMemory
    case terminateApp(pid: Int32, name: String, force: Bool)
}


struct PlanItem: Identifiable, Sendable, Hashable {
    let id = UUID()
    let title: String
    let detail: String
    let bytes: Int64
    let operation: PlannedOperation
}

enum DeletionMode: String, Sendable, CaseIterable, Identifiable {
    case moveToTrash, deletePermanently
    var id: String { rawValue }
    var title: String { self == .moveToTrash ? "Sposta nel Cestino" : "Elimina definitivamente" }
}

struct ActionPlan: Identifiable, Sendable {
    let id = UUID()
    var title: String
    var summary: String
    var items: [PlanItem]
    var warnings: [String] = []
    var confirmTitle: String = "Conferma"
    /// When true the sheet lets the user choose Trash vs. permanent deletion (Trash is default).
    var offersDeletionModes = false
    var defaultDeletionMode: DeletionMode = .moveToTrash
    /// Requires ticking an "I understand" box before the confirm button is enabled.
    var requiresAcknowledgement = false

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
}

/// Proof that the user confirmed a plan. Its initializer is private to this file, so the only
/// way to obtain one is the confirmation sheet calling `ConfirmationGatekeeper.approve`.
struct ApprovedPlan: Sendable {
    let plan: ActionPlan
    let deletionMode: DeletionMode
    let approvedAt: Date

    fileprivate init(plan: ActionPlan, deletionMode: DeletionMode) {
        self.plan = plan
        self.deletionMode = deletionMode
        approvedAt = Date()
    }
}

@MainActor
@Observable
final class ConfirmationGatekeeper {
    private(set) var pending: ActionPlan?
    private var continuation: CheckedContinuation<ApprovedPlan?, Never>?

    /// Shows the plan inside the main window and suspends until the user answers.
    func request(_ plan: ActionPlan) async -> ApprovedPlan? {
        guard !plan.items.isEmpty else { return nil }
        // Only one confirmation at a time: a previous unanswered one is treated as cancelled.
        continuation?.resume(returning: nil)
        pending = plan
        return await withCheckedContinuation { continuation = $0 }
    }

    func approve(mode: DeletionMode) {
        guard let plan = pending else { return }
        finish(with: ApprovedPlan(plan: plan, deletionMode: mode))
    }

    func cancel() { finish(with: nil) }

    private func finish(with result: ApprovedPlan?) {
        let pendingContinuation = continuation
        continuation = nil
        pending = nil
        pendingContinuation?.resume(returning: result)
    }
}

#if DEBUG
extension ConfirmationGatekeeper {
    /// Debug self-test only: stands in for the user pressing "Conferma". Not compiled into Release.
    static func approveForSelfTest(_ plan: ActionPlan, mode: DeletionMode) -> ApprovedPlan {
        ApprovedPlan(plan: plan, deletionMode: mode)
    }
}
#endif
