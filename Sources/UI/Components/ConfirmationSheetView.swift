import SwiftUI

/// Window-attached sheet (not a separate window) that shows exactly what will change.
struct ConfirmationSheetView: View {
    let plan: ActionPlan
    let gatekeeper: ConfirmationGatekeeper

    @State private var mode: DeletionMode
    @State private var acknowledged = false

    init(plan: ActionPlan, gatekeeper: ConfirmationGatekeeper) {
        self.plan = plan
        self.gatekeeper = gatekeeper
        _mode = State(initialValue: plan.defaultDeletionMode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "checklist.checked")
                    .font(.system(size: 30))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.title).font(.title3.weight(.semibold))
                    Text(plan.summary).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            List(plan.items) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).lineLimit(1).truncationMode(.middle)
                        Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    if item.bytes > 0 {
                        Text(ByteFormatter.string(item.bytes)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 160, maxHeight: 320)

            HStack {
                Text("\(plan.items.count) elementi")
                Spacer()
                if plan.totalBytes > 0 {
                    Text("Totale: \(ByteFormatter.string(plan.totalBytes))").monospacedDigit().fontWeight(.medium)
                }
            }
            .font(.callout)

            ForEach(plan.warnings, id: \.self) { warning in
                InlineBanner(style: .warning, text: warning)
            }

            if plan.offersDeletionModes {
                Picker("Modalità", selection: $mode) {
                    ForEach(DeletionMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if mode == .deletePermanently {
                    Text("L'eliminazione definitiva non si può annullare.")
                        .font(.caption).foregroundStyle(.red)
                }
            }

            if plan.requiresAcknowledgement {
                Toggle("Ho letto gli avvisi e voglio procedere", isOn: $acknowledged)
            }

            HStack {
                Spacer()
                Button("Annulla", role: .cancel) { gatekeeper.cancel() }
                    .keyboardShortcut(.cancelAction)
                Button(plan.confirmTitle, role: mode == .deletePermanently ? .destructive : nil) {
                    gatekeeper.approve(mode: mode)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plan.requiresAcknowledgement && !acknowledged)
            }
        }
        .padding(20)
        .frame(width: 560)
        .animation(.snappy, value: mode)
    }
}
