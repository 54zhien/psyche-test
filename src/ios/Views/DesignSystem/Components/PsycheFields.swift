import SwiftUI

struct PsycheSearchField: View {
    @Binding var query: String
    var prompt: Text = Text("Search")
    var floating = false
    var onCommit: (() -> Void)? = nil
    var onFocusChange: ((Bool) -> Void)? = nil
    @FocusState private var focused: Bool

    var body: some View {
        let showsClear = !query.isEmpty || (floating && focused)
        HStack(spacing: PsycheSpacing.sm) {
            PsycheIconView(.search, size: PsycheIconMetrics.menu)
                .foregroundStyle(PsycheColors.iconSecondary).accessibilityHidden(true)
            TextField(text: $query, prompt: prompt) { prompt }
                .font(PsycheTypography.bodyLarge)
                .foregroundStyle(PsycheColors.textPrimary)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($focused)
                .submitLabel(.search)
                .onSubmit { focused = false; onCommit?() }
                .padding(.vertical, PsycheSpacing.smPlus)
                .accessibilityLabel(prompt)
            if showsClear {
                PsycheIconButton(icon: .closeCircleFilled, label: Text("Clear search"),
                                 emphasis: .plain, iconSize: PsycheIconMetrics.menu) {
                    query = ""
                    if floating { focused = false }
                }
            }
        }
        .padding(.leading, PsycheSpacing.lg)
        .padding(.trailing, showsClear ? PsycheSpacing.xs : PsycheSpacing.lg)
        .frame(minHeight: floating ? PsycheControlHeight.floatingSearch : PsycheControlHeight.standard)
        .background {
            if !floating { Capsule().fill(PsycheColors.bgRecess) }
        }
        .modifier(PsycheActionSurface(shape: Capsule(), emphasis: floating ? .glass : .plain))
        .contentShape(Capsule())
        .onChange(of: focused) { onFocusChange?($0) }
    }
}
