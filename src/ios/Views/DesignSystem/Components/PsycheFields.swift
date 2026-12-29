import SwiftUI

enum PsycheFieldFeedback {
    case neutral, valid(Text), invalid(Text)

    var failed: Bool { if case .invalid = self { return true }; return false }
}

private struct PsycheInputSurface: ViewModifier {
    let focused: Bool
    let invalid: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
        let stroke = invalid ? PsycheColors.statusErrorText :
            (focused || contrast == .increased ? PsycheColors.textPrimary : PsycheColors.borderInput)
        content
            .padding(.horizontal, PsycheSpacing.md)
            .frame(minHeight: PsycheComponentMetrics.fieldHeight)
            .background(shape.fill(PsycheColors.bgCanvasSubtle))
            .overlay(shape.strokeBorder(stroke, lineWidth: focused || invalid ? 1.5 : 1).allowsHitTesting(false))
            .opacity(enabled ? 1 : PsycheMotion.disabledOpacity)
    }
}

/// Validation is provided by the host. The field never submits on a focus change.
struct PsycheField: View {
    let label: Text
    @Binding var text: String
    var placeholder = Text(verbatim: "")
    var hint: Text? = nil
    var feedback: PsycheFieldFeedback = .neutral
    var kind: Kind = .plain
    var onSubmit: (() -> Void)? = nil
    @FocusState private var focused: Bool
    @State private var revealed = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var enabled

    enum Kind: Equatable { case plain, secret, url, multiline }

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xsPlus) {
            label.font(PsycheTypography.labelLarge).foregroundStyle(PsycheColors.textPrimary)
                .accessibilityHidden(true)
            HStack(spacing: PsycheSpacing.xs) {
                editor
                    .focused($focused)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .tint(PsycheColors.messageHighlight)
                    .padding(.vertical, PsycheSpacing.smPlus)
                    .accessibilityLabel(label)
                    .onSubmit { onSubmit?() }
                if kind == .secret {
                    PsycheIconButton(icon: revealed ? .eyeSlash : .eye,
                                     label: revealed ? Text("Hide") : Text("Show"),
                                     emphasis: .plain, iconSize: PsycheIconMetrics.menu) {
                        let keepFocus = focused
                        revealed.toggle()
                        if keepFocus { DispatchQueue.main.async { focused = true } }
                    }
                    .padding(.trailing, -PsycheSpacing.sm)
                }
            }
            .modifier(PsycheInputSurface(focused: focused, invalid: feedback.failed))
            .privacySensitive(kind == .secret)
            switch feedback {
            case .neutral:
                if let hint {
                    hint.font(PsycheTypography.bodySmall).foregroundStyle(PsycheColors.textSecondary)
                }
            case .invalid(let problem):
                note(problem, icon: .warningCircle, color: PsycheColors.statusErrorText)
            case .valid(let confirmation):
                note(confirmation, icon: .checkCircle, color: PsycheCategoryTint.green.color)
            }
        }
        .onChange(of: phase) { if $0 != .active { revealed = false } }
        .onChange(of: enabled) { if !$0 { revealed = false } }
        .onDisappear { revealed = false }
    }

    @ViewBuilder private var editor: some View {
        switch kind {
        case .secret where !revealed:
            SecureField(text: $text, prompt: placeholder) { label }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        case .secret, .url:
            TextField(text: $text, prompt: placeholder) { label }
                .keyboardType(kind == .url ? .URL : .default)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        case .multiline:
            TextField(text: $text, prompt: placeholder, axis: .vertical) { label }
                .lineLimit(3...7)
        case .plain:
            TextField(text: $text, prompt: placeholder) { label }
        }
    }

    private func note(_ text: Text, icon: PsycheIcon, color: Color) -> some View {
        HStack(alignment: .top, spacing: PsycheSpacing.xs) {
            PsycheIconView(icon, size: PsycheIconMetrics.compact).foregroundStyle(color).accessibilityHidden(true)
            text.font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

struct PsycheSearchField: View {
    @Binding var query: String
    var prompt: Text = Text("Search")
    var floating = false
    var onCommit: (() -> Void)? = nil
    var onFocusChange: ((Bool) -> Void)? = nil
    @FocusState private var focused: Bool

    var body: some View {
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
            if !query.isEmpty || (floating && focused) {
                PsycheIconButton(icon: .closeCircleFilled, label: Text("Clear search"),
                                 emphasis: .plain, iconSize: PsycheIconMetrics.menu) {
                    query = ""
                    if floating { focused = false }
                }
            }
        }
        .padding(.leading, PsycheSpacing.lg)
        .padding(.trailing, query.isEmpty ? PsycheSpacing.lg : PsycheSpacing.xs)
        .frame(minHeight: floating ? HomeDockMetrics.pillHeight : PsycheComponentMetrics.hit)
        .modifier(PsycheActionSurface(shape: Capsule(), emphasis: floating ? .glass : .secondary))
        .contentShape(Capsule())
        .onChange(of: focused) { onFocusChange?($0) }
    }
}

/// Labels for toggles, sliders, picker menus and other embedded system controls.
struct PsycheControlRow<Control: View>: View {
    let title: Text
    var note: Text? = nil
    var icon: PsycheIcon? = nil
    @ViewBuilder var control: () -> Control
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let row = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PsycheSpacing.sm))
            : AnyLayout(HStackLayout(spacing: PsycheSpacing.md))
        row {
            HStack(alignment: .top, spacing: PsycheSpacing.smPlus) {
                if let icon {
                    PsycheIconView(icon, size: PsycheIconMetrics.action)
                        .frame(width: PsycheComponentMetrics.iconColumn)
                        .foregroundStyle(PsycheColors.iconPrimary)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                    title.font(PsycheTypography.bodyLarge).foregroundStyle(PsycheColors.textPrimary)
                    if let note {
                        note.font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(enabled ? 1 : PsycheMotion.disabledOpacity)
            control().accessibilityLabel(title).layoutPriority(1)
        }
        .padding(.vertical, PsycheSpacing.xsPlus)
        .frame(minHeight: PsycheControlHeight.settingsRow)
    }
}
