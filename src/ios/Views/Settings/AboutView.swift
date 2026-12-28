import SwiftUI
import UIKit

struct AboutView: View {
    @AppStorage(TerminalEntry.unlockedKey) private var terminalUnlocked = false

    private let appVersion: String = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version)(\(build))"
    }()

    var body: some View {
        PsycheSettingsScrollPage {
            brandingHeader
            PsycheSettingsSection("Links") {
                externalLink("GitHub Repository", url: "https://github.com/imnotzhien/Psyche")
                PsycheSettingsDivider()
                externalLink("Report an Issue", url: "https://github.com/imnotzhien/Psyche/issues")
                PsycheSettingsDivider()
                PsycheSettingsNavRow("Privacy Policy", systemImage: nil) {
                    PsychePrivacyPolicyView()
                }
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var brandingHeader: some View {
        VStack(spacing: PsycheSpacing.sm) {
            PsycheImageResources.artwork("PsycheButterfly")
                .resizable()
                .scaledToFit()
                .frame(width: 124, height: 124)
                .frame(height: 84)
                .accessibilityHidden(true)
            Text("Psyche")
                .font(PsycheTypography.headlineSmall)
                .foregroundStyle(PsycheColors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: appVersion)
                .font(PsycheTypography.bodySmall.monospacedDigit())
                .foregroundStyle(PsycheColors.textSecondary)
                .accessibilityLabel(Text("Version"))
                .accessibilityValue(Text(verbatim: appVersion))
                .padding(.horizontal, PsycheSpacing.md)
                .padding(.vertical, PsycheSpacing.xs)
                .contentShape(Rectangle())
                .onTapGesture(count: 7) {
                    guard !terminalUnlocked else { return }
                    terminalUnlocked = true
                    PsycheHaptics.play(.success)
                }
                .contextMenu {
                    Button("Copy") {
                        UIPasteboard.general.string = appVersion
                        PsycheToast.showCopied(in: nil)
                    }
                }
            if terminalUnlocked {
                PsycheLabel("Linux Terminal", icon: .checkCircleFilled, iconSize: PsycheIconMetrics.compact)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, PsycheSpacing.lg)
        .multilineTextAlignment(.center)
    }

    private func externalLink(_ title: LocalizedStringKey, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            PsycheSettingsRowContent(title: title, subtitle: nil, systemImage: nil, tint: nil, showsDisclosure: false) {
                PsycheIconView(.arrowUpRight, size: 17)
                    .foregroundStyle(PsycheColors.iconDisclosure)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(PsychePressableButtonStyle())
    }
}

/// Both screens use the notice shipped with this build, even when offline.
struct PsychePrivacyPolicyView: View {
    @Environment(\.locale) private var locale

    private var paragraphs: [String] {
        let name = locale.language.languageCode?.identifier == "zh" ? "PRIVACY.zh-Hans" : "PRIVACY"
        guard let url = Bundle.main.url(forResource: name, withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.components(separatedBy: .newlines).filter { !$0.isEmpty && !$0.hasPrefix("# ") }
    }

    var body: some View {
        let sections = paragraphs
        ScrollView {
            VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                if sections.isEmpty {
                    Link("Privacy Policy", destination: URL(string: "https://github.com/imnotzhien/Psyche/blob/main/PRIVACY.md")!)
                }
                ForEach(sections, id: \.self) { line in
                    if line.hasPrefix("## ") {
                        Text(verbatim: String(line.dropFirst(3)))
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Text(verbatim: line)
                    }
                }
            }
            .textSelection(.enabled)
            .padding(PsycheSpacing.lg)
        }
        .navigationTitle("Privacy Policy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
