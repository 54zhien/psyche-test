// Adds the ⌘F search shortcut to the home roster.

import SwiftUI

extension ContentView {
    // MARK: - Home List Host

    @ViewBuilder
    var homeListHost: some View {
        // The Cmd-F button is always present so
        // popping a chat back to home never inserts a subtree mid-transition
        // (which made the home Liquid Glass controls flicker). focusSearch()
        // itself ignores the shortcut while a chat is pushed or the field is
        // already focused.
        homeBotListRoot
            .background {
                Button(action: focusSearch) { EmptyView() }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
    }
}
