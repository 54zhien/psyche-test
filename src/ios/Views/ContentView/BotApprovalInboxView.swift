// pending Bot tool approvals inbox (per Bot or all Bots)

import SwiftUI

struct BotApprovalInboxView: View {
    let botId: String
    let botName: String

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var center = BotApprovalCenter.shared
    @State private var showAllBots = false

    private var requests: [BotApprovalRequest] {
        let all = center.pending
        if showAllBots { return all }
        return all.filter { $0.botId == botId }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Show approvals for all Bots", isOn: $showAllBots)
                        .font(PsycheTypography.bodySmall)
                } footer: {
                    Text("Pending approvals wait only while the app is running. If the app restarts, the waiting tool call is gone.").settingsSectionFooter()
                }
                .settingsOutlinedListRows()

                if requests.isEmpty {
                    Section {
                        PsycheEmptyState(
                            icon: .shieldCheck,
                            title: showAllBots ? Text("No pending approvals") : Text("No pending approvals for this Bot"),
                            message: Text("When a Bot needs your permission to run a tool, the request waits here until you allow or deny it.")
                        )
                    }
                    .settingsOutlinedListRows()
                } else {
                    Section {
                        ForEach(requests) { request in
                            requestRow(request)
                        }
                    } header: {
                        Text("Pending approvals").settingsSectionHeading()
                    } footer: {
                        Text("Allow runs the tool call once for this request. Deny refuses it and tells the Bot.").settingsSectionFooter()
                    }
                    .settingsOutlinedListRows()
                }
            }
            .psycheSettingsFlatListCanvas()
            .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
            .navigationTitle(Text("Approvals"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func requestRow(_ request: BotApprovalRequest) -> some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xsPlus) {
            HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.xs) {
                PsycheIconView(systemName: "hand.raised.fill", size: PsycheIconMetrics.badge)
                    .foregroundStyle(PsycheColors.statusWarningText)
                Text(verbatim: request.toolName)
                    .font(PsycheTypography.code)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Text(verbatim: request.createdAt.formatted(date: .omitted, time: .shortened))
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textTertiary)
            }

            if showAllBots {
                Text(verbatim: request.botName.isEmpty ? request.botId : request.botName)
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textSecondary)
            }

            if !request.argumentSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: request.argumentSummary)
                    .font(PsycheTypography.code)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(3)
            }

            if !request.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: request.detail)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: PsycheSpacing.sm) {
                PsycheActionButton("Deny", emphasis: .destructive, fillsWidth: false, feedback: .tap) {
                    center.deny(id: request.id)
                }
                PsycheActionButton("Allow", emphasis: .accent, fillsWidth: false, feedback: .snap) {
                    center.approve(id: request.id)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, PsycheSpacing.xxs)
        }
        .padding(.vertical, PsycheSpacing.xxs)
    }
}
