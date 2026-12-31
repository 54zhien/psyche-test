import SwiftUI

/// Short tasks keep their controls above the scroll viewport. Only the natural
/// content height drives the detent, never the keyboard-constrained viewport.
struct PsycheFittedSheet<Content: View>: View {
    var title: LocalizedStringKey? = nil
    var actionTitle: LocalizedStringKey = "Save"
    var isActionDisabled = false
    var cancel: (() -> Void)? = nil
    var confirm: (() -> Void)? = nil
    var spacing: CGFloat = 16
    @ViewBuilder let content: () -> Content

    @Environment(\.dismiss) private var dismiss
    @State private var headerHeight: CGFloat = 64
    @State private var bodyHeight: CGFloat = 260

    var body: some View {
        VStack(spacing: 0) {
            if let title {
                HStack(spacing: 8) {
                    if confirm != nil {
                        closeButton
                    } else {
                        Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
                    }
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity)
                        .accessibilityAddTraits(.isHeader)
                    if let confirm {
                        actionButton(.check, label: actionTitle, action: confirm)
                            .disabled(isActionDisabled)
                            .opacity(isActionDisabled ? 0.4 : 1)
                    } else {
                        closeButton
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 6)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { headerHeight = $0 }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: spacing) {
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, PsycheMetrics.Settings.pageInset)
                .padding(.top, title == nil ? 24 : 10)
                .padding(.bottom, 24)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                    if height > 0 { bodyHeight = height }
                }
            }
            .psychePanelScrollBehavior()
            .scrollDismissesKeyboard(.interactively)
        }
        .psychePanelPresentation([.height(bodyHeight + (title == nil ? 0 : headerHeight))])
    }

    private var closeButton: some View {
        actionButton(.close, label: confirm == nil ? "Close" : "Cancel") {
            if let cancel { cancel() } else { dismiss() }
        }
        .keyboardShortcut(.cancelAction)
    }

    private func actionButton(_ icon: PsycheIcon, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PsycheIconView(icon, size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(PsycheFloatingGlassSurface(shape: Circle()))
        .accessibilityLabel(Text(label))
    }
}

/// Floating Liquid Glass sheet surface used by transient panels layered above content:
/// model pickers beneath the composer and floating photo-library or camera sheets.
///
/// Shares the system glass surface and clips the content to the same shape.
private struct PsycheFloatingGlassSheetModifier<S: InsettableShape>: ViewModifier {
    /// Shape used for the glass surface, content clipping and hit testing. Pass a continuous
    /// `RoundedRectangle` for the standard sheet look.
    let shape: S
    /// Enables the native Liquid Glass interactive treatment. Ignored on fallback surfaces.
    var interactive: Bool = false

    func body(content: Content) -> some View {
        content
            .clipShape(shape)
            .modifier(PsycheFloatingGlassSurface(shape: shape, interactive: interactive))
    }
}

extension View {
    @ViewBuilder
    func psychePanelScrollBehavior() -> some View {
        if #available(iOS 16.4, *) {
            scrollBounceBehavior(.basedOnSize)
        } else {
            self
        }
    }

    /// Applies the floating Liquid Glass sheet surface in `shape` to this view.
    ///
    /// Keeps the caller's frame and animation while clipping the surface and hit shape.
    ///
    /// - Parameters:
    ///   - shape: Shape for the glass surface, content clipping and hit testing. Typically a
    ///     continuous `RoundedRectangle`.
    ///   - interactive: Enables the native Liquid Glass interactive treatment (iOS 26 only).
    func psycheFloatingGlassSheet<S: InsettableShape>(
        in shape: S,
        interactive: Bool = false
    ) -> some View {
        modifier(
            PsycheFloatingGlassSheetModifier(
                shape: shape,
                interactive: interactive
            )
        )
    }

    /// Continuous rounded-rectangle convenience for
    /// ``psycheFloatingGlassSheet(in:interactive:)``.
    func psycheFloatingGlassSheet(
        cornerRadius: CGFloat = PsycheRadius.card,
        interactive: Bool = false
    ) -> some View {
        psycheFloatingGlassSheet(
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            interactive: interactive
        )
    }
}
