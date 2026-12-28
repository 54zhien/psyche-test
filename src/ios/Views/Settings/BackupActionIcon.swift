import SwiftUI

/// Shared by backup and restore, cloud sync, and provider quota rows.
struct BackupActionIcon: View {
    let systemName: String
    let tint: Color

    var body: some View {
        PsycheIconView(systemName: systemName, size: PsycheIconMetrics.action)
            .foregroundStyle(tint)
            .frame(width: 26, height: 26)
            .accessibilityHidden(true)
    }
}
