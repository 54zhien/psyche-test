import SwiftUI

@available(iOS 17.0, *)
struct SyncLogView: View {
    @ObservedObject private var store = SyncLogStore.shared
    @State private var shareItem: ShareFileItem?

    var body: some View {
        List {
            Section {
                Text("Sync events are recorded as iCloud sync sends and receives data. Up to 1,000 entries are kept.")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
            if store.entries.isEmpty {
                PsycheEmptyState(icon: .sync, title: Text("No sync events yet."))
                    .listRowBackground(Color.clear)
            } else {
                ForEach(store.entries) { entry in
                    PsycheCard(padding: PsycheSpacing.md, spacing: PsycheSpacing.xs) {
                        HStack(spacing: PsycheSpacing.sm) {
                            directionBadge(entry.direction)
                            Text(entry.recordType)
                                .font(PsycheTypography.labelLarge)
                                .foregroundStyle(PsycheColors.textPrimary)
                            Spacer()
                            Text(entry.timestamp, format: .dateTime.hour().minute().second())
                                .font(PsycheTypography.micro)
                                .foregroundStyle(PsycheColors.textTertiary)
                        }
                        if !entry.summary.isEmpty {
                            Text(entry.summary)
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textPrimary)
                                .lineLimit(1)
                        }
                        Text(formatRecordName(entry.recordName))
                            .font(PsycheTypography.micro)
                            .foregroundStyle(PsycheColors.textTertiary)
                            .lineLimit(1)
                        if let deviceName = entry.deviceName {
                            HStack(spacing: PsycheSpacing.xs) {
                                PsycheIconView(systemName: "iphone", size: PsycheIconMetrics.badge)
                                Text(deviceName)
                            }
                            .font(PsycheTypography.micro)
                            .foregroundStyle(PsycheColors.textTertiary)
                        }
                        if entry.direction == .error {
                            Text(entry.detail)
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.statusErrorText)
                                .lineLimit(2)
                        } else if entry.direction == .conflict {
                            Text(entry.detail)
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.statusWarningText)
                                .lineLimit(2)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: PsycheSpacing.lg, bottom: PsycheSpacing.sm, trailing: PsycheSpacing.lg))
                }
            }
        }
        .navigationTitle("iCloud Sync Logs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    let report = store.exportSanitizedReport()
                    let tempURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent("psyche-sync-diagnostic.txt")
                    try? report.write(to: tempURL, atomically: true, encoding: .utf8)
                    shareItem = ShareFileItem(url: tempURL)
                } label: {
                    PsycheIconView(systemName: "square.and.arrow.up")
                }
                .disabled(store.entries.isEmpty)

                Button("Clear") {
                    store.clear()
                }
                .disabled(store.entries.isEmpty)
            }
        }
        .sheet(item: $shareItem) { item in
            SyncLogShareSheet(url: item.url)
        }
    }

    private func directionBadge(_ direction: SyncLogEntry.Direction) -> some View {
        switch direction {
        case .sent:
            PsycheStatusBadge(title: Text(AppLocalized("Upload")), tone: .success, icon: .arrowUp)
        case .received:
            PsycheStatusBadge(title: Text(AppLocalized("Download")), tone: .success, icon: .arrowDown)
        case .conflict:
            PsycheStatusBadge(title: Text(AppLocalized("Sync needs attention")), tone: .warning, icon: .sync)
        case .error:
            PsycheStatusBadge(title: Text(AppLocalized("Error")), tone: .error)
        }
    }

    private func formatRecordName(_ name: String) -> String {
        // "Session:ABC-DEF-123" → "ABC-DEF-123"
        if let idx = name.firstIndex(of: ":") {
            return String(name[name.index(after: idx)...])
        }
        return name
    }
}

// MARK: - Sync Log Share Sheet

private struct ShareFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

@available(iOS 17.0, *)
private struct SyncLogShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        // See PsycheShareSheet.sanitizedShareURL.
        let safeURL = PsycheShareSheet.sanitizedShareURL(url) ?? url
        return UIActivityViewController(activityItems: [safeURL], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
