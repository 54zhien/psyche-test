import Combine
import SwiftUI
import UIKit
import WebKit

extension ToolLiveSheet {
    // MARK: - Bottom bar: tool status + navigation

    var bottomBar: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
            HStack(spacing: PsycheSpacing.sm) {
                statusIcon
                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                    Text(toolTitle)
                        .font(PsycheTypography.captionBold)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                    Text(toolSubtitle)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: PsycheSpacing.sm)
                // [T-step-timestamp v3-fix aa8b1128] Keep the elapsed time
                // and start time together at the trailing edge.
                let dur = block.toolDuration ?? currentSnapshot?.snapshot.duration
                if dur != nil || block.toolStartTime != nil {
                    VStack(alignment: .trailing, spacing: PsycheSpacing.xxs) {
                        if let dur {
                            Text(Self.formatDuration(dur))
                                .font(PsycheTypography.monoMeta)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                        if let started = block.toolStartTime {
                            Text(PsycheStepTimestampFormatter.string(from: started))
                                .font(PsycheTypography.micro)
                                .foregroundStyle(PsycheColors.textTertiary)
                        }
                    }
                }
            }

            HStack(spacing: PsycheSpacing.sm) {
                PsycheIconButton(
                    icon: .chevronLeft,
                    label: Text(AppLocalized("Previous tool")),
                    emphasis: .glass,
                    side: PsycheControlHeight.compact
                ) {
                    if currentIdx > 0 { withAnimation { currentIdx -= 1 } }
                }
                .disabled(currentIdx <= 0)

                Spacer(minLength: PsycheSpacing.md)

                if isLive {
                    PsycheStatusBadge(title: Text("Live"), tone: .info, icon: .circle)
                } else {
                    Text("\(currentIdx + 1) / \(toolBlocks.count)")
                        .font(PsycheTypography.monoMeta)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .monospacedDigit()
                }

                Spacer(minLength: PsycheSpacing.md)

                PsycheIconButton(
                    icon: .chevronRight,
                    label: Text(AppLocalized("Next tool")),
                    emphasis: .glass,
                    side: PsycheControlHeight.compact
                ) {
                    if currentIdx < toolBlocks.count - 1 { withAnimation { currentIdx += 1 } }
                }
                .disabled(currentIdx >= toolBlocks.count - 1)
            }
        }
        .padding(.horizontal, PsycheSpacing.md)
        .padding(.vertical, PsycheSpacing.smPlus)
        .modifier(PsycheFloatingGlassSurface(
            shape: RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous),
            interactive: false,
            opaqueFallback: PsycheColors.bgCanvas
        ))
        .padding(.horizontal, PsycheSpacing.md)
        .padding(.top, PsycheSpacing.xs)
        .padding(.bottom, PsycheSpacing.sm)
    }

    // MARK: - Helpers

    @ViewBuilder
    var statusIcon: some View {
        switch block.toolStatus {
        case .streaming, .running:
            ProgressView()
                .scaleEffect(0.7)
                .frame(width: 20, height: 20)
        case .success:
            PsycheIconView(systemName: "checkmark.circle.fill", size: PsycheIconMetrics.inline)
                .foregroundStyle(PsycheColors.statusSuccessText)
        case .failed:
            PsycheIconView(.closeCircleFilled, size: PsycheIconMetrics.inline)
                .foregroundStyle(PsycheColors.statusErrorText)
        case .cancelled:
            PsycheIconView(.stopCircleFilled, size: PsycheIconMetrics.inline)
                .foregroundStyle(PsycheColors.statusWarningText)
        case nil:
            EmptyView()
        }
    }

    private var toolTitle: String {
        switch block.kind {
        case .shellTool: return "Psyche is using Shell"
        case .fileReadTool: return "Psyche is reading File"
        case .fileWriteTool: return "Psyche is using Editor"
        case .fileEditTool: return "Psyche is editing File"
        case .browserTool: return "Psyche is using Browser"
        case .readImageTool: return "Psyche is reading Image"
        case .memoryTool: return "Psyche is using Memory"
        case .delegateTool: return "Psyche is using an Agent"
        case .userAskTool: return "Psyche is asking you"
        case .info: return "Psyche"
        case .text: return "Psyche"
        case .thinking: return "Psyche"
        }
    }

    private var toolSubtitle: String {
        let raw = if let s = block.toolSummary, !s.isEmpty { s } else { block.toolDescription }
        return raw.replacingOccurrences(of: "\n", with: " ")
    }

    var contentHeader: String {
        switch block.kind {
        case .shellTool(let cmd): return cmd
        case .fileReadTool(let p): return (p as NSString).lastPathComponent
        case .fileWriteTool(let p): return (p as NSString).lastPathComponent
        case .fileEditTool(let p): return (p as NSString).lastPathComponent
        case .browserTool(let a): return a
        case .readImageTool(let p): return (p as NSString).lastPathComponent
        case .memoryTool(let a): return a
        default: return ""
        }
    }

    var accentColor: Color {
        switch block.kind {
        case .shellTool: return PsycheColors.syntaxDefault
        case .fileReadTool: return PsycheColors.textPrimary
        case .fileWriteTool: return PsycheColors.roomAccent
        case .fileEditTool: return PsycheColors.statusWarningText
        case .browserTool: return PsycheColors.roomAccent
        case .readImageTool: return PsycheColors.roomAccent
        case .memoryTool: return PsycheColors.roomAccent
        case .delegateTool: return HelperAccent.color
        case .userAskTool: return PsycheColors.roomAccent
        case .info: return PsycheColors.textSecondary
        case .text: return PsycheColors.textPrimary
        case .thinking: return PsycheColors.roomAccent
        }
    }

    private static func formatDuration(_ dur: TimeInterval) -> String {
        if dur < 1 { return String(format: "%.1fs", dur) }
        if dur < 60 { return String(format: "%.0fs", dur) }
        let mins = Int(dur) / 60
        let secs = Int(dur) % 60
        return "\(mins)m \(secs)s"
    }

    // A live browser view owns this task. Finishing the step, navigating,
    // covering the sheet or leaving the foreground cancels it.
    @MainActor
    func refreshBrowserSnapshots(for blockID: UUID) async {
        while !Task.isCancelled {
            if let manager = browserPool?.activeManager,
               let image = try? await manager.webView.takeSnapshot(configuration: WKSnapshotConfiguration()) {
                guard !Task.isCancelled else { return }
                browserSnapshot = (blockID, image)
            }
            do { try await Task.sleep(nanoseconds: 3_000_000_000) }
            catch { return }
        }
    }
}
