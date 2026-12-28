import SwiftUI

/// Shared with the session's drill-down pages. Keep native list navigation,
/// search, swipe actions, context menus and switches inside the rows.
extension View {
    func sessionMenuCanvas() -> some View {
        listStyle(.grouped)
            .scrollContentBackground(.hidden)
            .listSectionSeparator(.hidden)
            .background(PsycheSettingsCanvas())
    }

    func sessionMenuRow() -> some View {
        self
            .frame(minHeight: 38)
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
            .listRowSeparator(.visible, edges: .bottom)
            .listRowSeparatorTint(PsycheSettingsPalette.separator)
            .listSectionSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}
