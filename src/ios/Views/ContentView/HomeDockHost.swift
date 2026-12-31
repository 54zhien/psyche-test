import SwiftUI
import Combine

/// Only the dock and roster observe text changes.
@MainActor
final class HomeListControls: ObservableObject {
    @Published var searchText = ""
    @Published var filter: HomeFilterKind?
    var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Neither fade depends on scroll velocity or a particular UIKit scroll view hierarchy.
struct HomeTopFade: View {
    let height: CGFloat
    var body: some View {
        ConversationEdgeFade(edge: .top, overlap: 0)
            // End the fade at the bar. At rest even the first avatar is clear.
            .frame(height: height)
    }
}

/// Shared by the settings page and the lightweight simulator host.
struct HomeSettingsChrome: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()
            // The custom back item suppresses UIKit's interactive pop. Use the
            // same scoped recognizer as chats, including cancellation and restore.
            .background(ViewWillDisappearHook(action: {}))
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        let icon = PsycheIconView(.chevronLeft, size: PsycheIconMetrics.action)
                            .flipsForRightToLeftLayoutDirection(true)
                            .foregroundStyle(PsycheColors.iconPrimary)
                        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
                            icon
                        } else {
                            icon.frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                                .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
                        }
                    }
                    .accessibilityLabel(Text("Back"))
                    .accessibilityIdentifier("settings.close")
                }
            }
    }
}
