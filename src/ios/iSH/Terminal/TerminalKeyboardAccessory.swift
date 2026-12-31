import SwiftUI

/// Quick command bar displayed above the keyboard
struct TerminalKeyboardAccessory: View {
    /// Send raw bytes to the terminal
    var onInput: (Data) -> Void

    /// Sticky Ctrl modifier
    @Binding var ctrlActive: Bool

    /// Show file browser
    var onShowFileBrowser: () -> Void

    /// Show rootfs management
    var onShowRootfsManagement: () -> Void

    /// Whether the input view is first responder (controls keyboard input)
    @Binding var keyboardActive: Bool

    /// Whether the software keyboard is currently visible
    var softwareKeyboardVisible: Bool = false

    /// Paste the system pasteboard contents into the terminal.
    /// Provided by the host so the same rendering-safe path is reused
    /// (clears selection before feeding bytes to the emulator).
    var onPaste: () -> Void = {}

    var body: some View {
        commandStrip
            .scrollContentBackground(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var commandStrip: some View {
        if #available(iOS 17.0, *) {
            ScrollView(.horizontal, showsIndicators: false) {
                quickCommandRow
                    .scrollTargetLayout()
                    .padding(.vertical, 5)
            }
            .contentMargins(.horizontal, 12, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned(limitBehavior: scrollLimit))
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                quickCommandRow
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
            }
        }
    }

    @available(iOS 17.0, *)
    private var scrollLimit: ViewAlignedScrollTargetBehavior.LimitBehavior {
        if #available(iOS 18.0, *) { return .alwaysByFew }
        return .always
    }

    private var quickCommandRow: some View {
        HStack(spacing: 8) {
            // Keyboard toggle — shows/hides the software keyboard.
            // The label reflects actual software keyboard visibility.
            // When keyboard is hidden but input view is first responder
            // (external keyboard scenario), tapping Show re-focuses to
            // bring up the software keyboard.
            QuickCommandButton(
                label: softwareKeyboardVisible ? AppLocalized("Hide") : AppLocalized("Show"),
                icon: softwareKeyboardVisible ? "keyboard.chevron.compact.down" : "keyboard"
            ) {
                if softwareKeyboardVisible {
                    // Hide: resign first responder to dismiss keyboard
                    keyboardActive = false
                } else if keyboardActive {
                    // Keyboard hidden but already first responder (e.g.
                    // external keyboard or user swiped keyboard away):
                    // toggle off then on to force re-becomeFirstResponder
                    keyboardActive = false
                    DispatchQueue.main.async { keyboardActive = true }
                } else {
                    // Not active: become first responder to show keyboard
                    keyboardActive = true
                }
            }

            // Paste — reuses the same path the long-press edit menu uses
            // (clears any lingering selection before feeding pasteboard
            // bytes into the emulator, so rendering is not gated).
            QuickCommandButton(label: AppLocalized("Paste"), icon: "doc.on.clipboard") {
                onPaste()
            }

            // Escape
            QuickCommandButton(label: "Esc", icon: "escape") {
                onInput(Data([0x1B]))
            }

            // Tab
            QuickCommandButton(label: "Tab", icon: "arrow.right.to.line") {
                onInput(Data([0x09]))
            }

            // Enter — the iPad software keyboard's Return inserts a newline
            // (multi-line input) inside the terminal, so it can't send a
            // real carriage return to run a command line / trigger an
            // in-CLI prompt. This writes CR (0x0D) on the same raw-input
            // path as the other keys. [T-ios-shell-toolbar-enter-key]
            QuickCommandButton(label: "\u{23CE}", icon: "return", iconOnly: true) {
                onInput(Data([0x0D]))
            }

            // Ctrl (sticky modifier)
            QuickCommandButton(label: "Ctrl", icon: "control", isActive: ctrlActive) {
                ctrlActive.toggle()
            }

            // Arrow keys
            QuickCommandButton(label: "\u{2191}", icon: "chevron.up", iconOnly: true) {
                sendArrow(.up)
            }
            QuickCommandButton(label: "\u{2193}", icon: "chevron.down", iconOnly: true) {
                sendArrow(.down)
            }
            QuickCommandButton(label: "\u{2190}", icon: "chevron.left", iconOnly: true) {
                sendArrow(.left)
            }
            QuickCommandButton(label: "\u{2192}", icon: "chevron.right", iconOnly: true) {
                sendArrow(.right)
            }

            // Common control keys
            QuickCommandButton(label: "C-c", icon: "xmark.circle") {
                onInput(Data([0x03])) // Ctrl+C
            }
            QuickCommandButton(label: "C-d", icon: "eject") {
                onInput(Data([0x04])) // Ctrl+D
            }
            QuickCommandButton(label: "C-z", icon: "pause.circle") {
                onInput(Data([0x1A])) // Ctrl+Z
            }

            // Files
            QuickCommandButton(label: AppLocalized("Files"), icon: "folder") {
                onShowFileBrowser()
            }

            // Rootfs
            QuickCommandButton(label: "Rootfs", icon: "gear") {
                onShowRootfsManagement()
            }
        }
    }

    private func sendArrow(_ direction: ArrowDirection) {
        // Always send normal mode sequences from the accessory bar
        let code: UInt8
        switch direction {
        case .up:    code = 0x41
        case .down:  code = 0x42
        case .right: code = 0x43
        case .left:  code = 0x44
        }
        onInput(Data([0x1B, 0x5B, code]))
    }
}

private struct QuickCommandButton: View {
    let label: String
    let icon: String
    var isActive = false
    var iconOnly = false
    let action: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                PsycheIconView(systemName: icon, size: iconOnly ? 18 : 14)
                    .opacity(iconOnly || isActive || contrast == .increased ? 1 : 0.78)
                if !iconOnly {
                    Text(verbatim: label)
                        .font(.system(.footnote, design: .monospaced, weight: .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(isActive || contrast == .increased ? Color.white : PsycheColors.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(minWidth: 46, minHeight: 34)
            .overlay(alignment: .bottom) {
                if isActive {
                    Capsule().fill(PsycheColors.glassButtonGold)
                        .frame(width: 10, height: 2)
                        .padding(.bottom, 3)
                }
            }
            // Keep the native material, but let the strip own all horizontal movement.
            .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: false))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(TerminalKeyPressStyle())
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private struct TerminalKeyPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let depressed = configuration.isPressed && !reduceMotion
        configuration.label
            .scaleEffect(depressed ? 0.98 : 1)
            .offset(y: depressed ? 1 : 0)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(PsycheMotion.resolved(.easeOut(duration: 0.12), reduceMotion: reduceMotion),
                       value: configuration.isPressed)
    }
}
