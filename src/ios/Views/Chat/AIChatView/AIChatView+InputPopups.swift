//  AIChatView, composer popups: the slash-command and @-mention popups (fixed
//  band above the input bar), their rows, highlight and chrome, and the
//  attachment grid.

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

extension AIChatView {
    fileprivate static let popupRowInset: CGFloat = 6
    fileprivate static let popupRadius: CGFloat = 26

    /// Keep the material and its rows in one transitioning view. Rendering the
    /// material into a compositing group would flatten the live backdrop.
    var inputPopupOverlay: some View {
        let commands = vm.showSlashMenu ? vm.filteredSlashCommands : []
        let showsCommands = !commands.isEmpty
        return ZStack(alignment: .bottom) {
            if showsCommands {
                slashCommandMenu(commands)
                    .transition(inputPopupTransition)
            } else if vm.showMentionMenu {
                mentionMenu
                    .transition(inputPopupTransition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 6)
        .allowsHitTesting(showsCommands || vm.showMentionMenu)
        .animation(inputPopupAnimation, value: showsCommands)
        .animation(inputPopupAnimation, value: vm.showMentionMenu)
    }

    private var inputPopupTransition: AnyTransition {
        guard !UIAccessibility.isReduceMotionEnabled else { return .opacity }
        return .asymmetric(
            insertion: .scale(scale: 0.955, anchor: .bottom).combined(with: .offset(y: 12)).combined(with: .opacity),
            removal: .offset(y: 7).combined(with: .opacity)
        )
    }

    private var inputPopupAnimation: Animation? {
        UIAccessibility.isReduceMotionEnabled ? .easeOut(duration: 0.14) : .spring(response: 0.31, dampingFraction: 0.88)
    }

    /// Bounds of the window hosting the chat, in
    /// the same GLOBAL space `onGeometryChange(.global)` reports.
    ///
    /// `UIScreen.main.bounds` is NOT a valid stand-in: under Mac Catalyst and in
    /// iPad multitasking the app's window is a sub-rect of the screen, and the
    /// chat pane is further inset by the sidebar — so screen-relative math
    /// misjudges a perfectly on-screen composer as offscreen. Falls back to the
    /// screen when no key window is available (early layout / previews).
    func inputBarWindowBounds() -> CGRect {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        guard let window else { return UIScreen.main.bounds }
        // SwiftUI's .global space is the window's own coordinate space, so the
        // window's bounds (origin .zero) — not its frame — is the right rect.
        return window.bounds
    }

    private func slashCommandMenu(_ commands: [AIChatViewModel.SlashCommand]) -> some View {
        InputBarPopupChrome(maxContentWidth: maxContentWidth, sideInset: composerSideInset, rowCount: commands.count) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(commands.enumerated()), id: \.element.id) { index, cmd in
                            let selected = index == vm.slashMenuSelectedIndex
                            let separatesGroup = index > 0 && (cmd.isSkill != commands[index - 1].isSkill ||
                                                               cmd.isMCP != commands[index - 1].isMCP)
                            slashRow(cmd, selected: selected)
                                .overlay(alignment: .top) {
                                    if separatesGroup && !selected {
                                        Divider().padding(.horizontal, 14).allowsHitTesting(false)
                                    }
                                }
                                .id(cmd.id)
                        }
                    }
                    .padding(Self.popupRowInset)
                }
                .scrollIndicators(.hidden)
                .psychePanelScrollBehavior()
                .onChange(of: vm.slashFilter) { _ in
                    if let first = commands.first { proxy.scrollTo(first.id, anchor: .top) }
                }
                .onChange(of: vm.slashMenuSelectedIndex) { index in
                    guard commands.indices.contains(index) else { return }
                    withAnimation(inputPopupAnimation) { proxy.scrollTo(commands[index].id, anchor: .center) }
                }
            }
        }
    }

    @ViewBuilder
    private func slashRow(_ cmd: AIChatViewModel.SlashCommand, selected: Bool) -> some View {
        if cmd.id == "thinking", !vm.isHelper, vm.activeBotId != nil || vm.activeBotProfile != nil {
            let supported = !vm.availableThinkingLevels.isEmpty
            Button {
                vm.executeSlashCommand(cmd)
                thinkingMode.open(vm)
            } label: {
                SlashCommandRow(cmd: cmd, memoryEnabled: vm.memoryEnabled,
                                thinkingSupported: supported, opensRail: true)
                    .contentShape(Rectangle())
            }
            .disabled(!supported)
            .buttonStyle(SlashMenuButtonStyle(isSelected: selected))
        } else if cmd.id == "thinking" {
            let supported = !vm.availableThinkingLevels.isEmpty
            SlashCommandRow(
                cmd: cmd, memoryEnabled: vm.memoryEnabled,
                thinkingLevel: vm.currentThinkingLevel, thinkingSupported: supported,
                availableLevels: vm.availableThinkingLevels,
                onSetThinkingLevel: { vm.setThinkingLevel($0) }
            )
            .background(SlashMenuRowHighlight(isSelected: selected))
        } else {
            Button {
                vm.executeSlashCommand(cmd)
            } label: {
                SlashCommandRow(cmd: cmd, memoryEnabled: vm.memoryEnabled)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SlashMenuButtonStyle(isSelected: selected))
        }
    }

    /// `@` file-mention popup — mirrors slashCommandMenu styling.
    private var mentionMenu: some View {
        let rows = vm.filteredMentionEntries
        #if DEBUG
        let preview = rows.prefix(6).map { $0.basename }.joined(separator: ",")
        print("[MentionRender] mentionMenu body filter=\"\(vm.mentionFilter)\" rows.count=\(rows.count) first6=[\(preview)]")
        #endif
        return InputBarPopupChrome(maxContentWidth: maxContentWidth, sideInset: composerSideInset,
                                   rowCount: max(1, rows.count)) {
            VStack(spacing: 0) {
                if rows.isEmpty {
                    VStack {
                        HStack(spacing: 8) {
                            if FileMentionIndex.shared.isScanning {
                                ProgressView().scaleEffect(0.7)
                            }
                            Text(FileMentionIndex.shared.isScanning
                                 ? AppLocalized("Scanning files…")
                                 : AppLocalized("No matching files"))
                                .font(PsycheTypography.bodyMedium)
                                .foregroundStyle(PsycheColors.textSecondary)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 52)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                // The LazyVStack outer `.id(vm.mentionFilter)`
                                // forces a full re-create on every query change,
                                // which dodges any stale-row reuse pathology;
                                // inside, the per-row id can stay simple
                                // (positional index).
                                ForEach(Array(rows.enumerated()), id: \.offset) { index, entry in
                                    let isSelected = index == vm.mentionSelectedIndex
                                    Button {
                                        vm.selectMention(entry)
                                    } label: {
                                        MentionRow(entry: entry)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(SlashMenuButtonStyle(isSelected: isSelected))
                                    .id(index)
                                }
                            }
                            // Tag the LazyVStack with the current filter so
                            // SwiftUI throws away its layout state when the
                            // search query changes. Without this, the lazy
                            // stack sometimes reused stale body content keyed
                            // off the previous query (the `@codex showing
                            // mteam-hub` symptom).
                            .id(vm.mentionFilter)
                            .padding(Self.popupRowInset)
                        }
                        .scrollIndicators(.hidden)
                        .psychePanelScrollBehavior()
                        .onChange(of: vm.mentionSelectedIndex) { newIndex in
                            guard newIndex >= 0, newIndex < rows.count else { return }
                            withAnimation(inputPopupAnimation) {
                                proxy.scrollTo(newIndex, anchor: .center)
                            }
                        }
                    }
                    if FileMentionIndex.shared.isScanning {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.6)
                            Text("Scanning more locations…")
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
                }
            }
        }
    }

    private struct InputBarPopupChrome<Content: View>: View {
        let maxContentWidth: CGFloat?
        let sideInset: CGFloat
        let rowCount: Int
        @ViewBuilder let content: () -> Content
        @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 60

        var body: some View {
            let visible = CGFloat(min(rowCount, 4))
            content()
                .frame(maxWidth: .infinity, maxHeight: max(60, rowHeight) * visible + AIChatView.popupRowInset * 2)
                .psycheFloatingGlassSheet(cornerRadius: AIChatView.popupRadius)
                .frame(maxWidth: maxContentWidth)
                .padding(.horizontal, sideInset)
                .animation(UIAccessibility.isReduceMotionEnabled ? nil : .easeInOut(duration: 0.18), value: visible)
        }
    }

    /// A single row in the file-mention menu.
    private struct MentionRow: View {
        let entry: FileMentionEntry

        var body: some View {
            HStack(spacing: 10) {
                PsycheIconView(systemName: iconName, size: 19)
                    .foregroundStyle(PsycheColors.iconSecondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.basename)
                        .font(PsycheTypography.labelLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                    Text(entry.displayPath)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Text(entry.mountName ?? entry.scope.displayLabel)
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, PsycheSpacing.xsPlus)
                    .padding(.vertical, PsycheSpacing.xxs)
                    .background(PsycheSettingsPalette.recess, in: Capsule())
            }
            .padding(.horizontal, PsycheSpacing.md)
            .frame(minHeight: 60)
        }

        private var iconName: String {
            if entry.isDirectory { return "folder" }
            switch entry.scope {
            case .workspace:   return "doc.text"
            case .attachments: return "paperclip"
            case .shared:      return "folder.badge.person.crop"
            case .skills:      return "sparkles"
            case .memory:      return "brain.head.profile"
            case .mount:       return "externaldrive"
            }
        }
    }

    /// Attachment grid extracted to help the Swift type-checker.
    @ViewBuilder
    var inputAttachmentGrid: some View {
        InputAttachmentGridView(
            attachments: vm.attachments,
            loadingVideoCount: vm.loadingVideoCount,
            sendSource: sendSource,
            onRemove: { attachment in vm.removeAttachment(attachment) },
            onMove: { fromID, toID in
                withAnimation(PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: UIAccessibility.isReduceMotionEnabled)) {
                    vm.moveAttachment(fromID: fromID, toID: toID)
                }
            }
        )
    }

    /// Shared focus and press feedback for autocomplete rows.
    private struct SlashMenuButtonStyle: ButtonStyle {
        let isSelected: Bool
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .background(SlashMenuRowHighlight(isSelected: isSelected, isPressed: configuration.isPressed))
        }
    }

    private struct SlashMenuRowHighlight: View {
        let isSelected: Bool
        var isPressed: Bool = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            RoundedRectangle(cornerRadius: AIChatView.popupRadius - AIChatView.popupRowInset, style: .continuous)
                .fill(PsycheColors.textPrimary.opacity(isPressed ? 0.14 : isSelected ? 0.09 : 0))
                .allowsHitTesting(false)
                .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: isSelected)
                .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: isPressed)
        }
    }

    private struct SlashCommandRow: View {
        let cmd: AIChatViewModel.SlashCommand
        let memoryEnabled: Bool
        var thinkingLevel: ThinkingLevel = .low
        var thinkingSupported = true
        var opensRail = false
        var availableLevels: [ThinkingLevel] = []
        var onSetThinkingLevel: ((ThinkingLevel) -> Void)?
        @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 60

        var body: some View {
            HStack(spacing: 10) {
                if cmd.id == "thinking" && thinkingSupported && !opensRail {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            commandLabel.fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 0)
                            levelStrip.fixedSize(horizontal: true, vertical: false)
                        }
                        HStack(spacing: 8) {
                            commandLabel
                            Spacer(minLength: 0)
                            levelMenu
                        }
                    }
                } else {
                    commandLabel
                    Spacer(minLength: 0)
                    if cmd.id == "memory" {
                        PsycheIconView(memoryEnabled ? .checkCircleFilled : .circle, size: 18)
                            .foregroundStyle(PsycheColors.iconSecondary)
                            .accessibilityLabel(Text(memoryEnabled ? AppLocalized("Memory on") : AppLocalized("Memory off")))
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: max(60, rowHeight), alignment: .leading)
        }

        private var commandLabel: some View {
            HStack(spacing: 12) {
                Group {
                    if cmd.id == "thinking" {
                        PsycheIconView(.thinking, size: 20)
                    } else {
                        PsycheIconView(systemName: cmd.icon, size: 20)
                    }
                }
                .foregroundStyle(PsycheColors.iconSecondary)
                .frame(width: 24)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "/" + cmd.title.lowercased())
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(PsycheColors.textPrimary)
                    Text(verbatim: cmd.id == "thinking" && !thinkingSupported
                         ? AppLocalized("Not supported by current model") : cmd.subtitle)
                        .font(.footnote)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
                .lineLimit(1)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }

        private var displayedLevel: ThinkingLevel {
            guard let highest = availableLevels.last, thinkingLevel > highest else { return thinkingLevel }
            return highest
        }

        private func choose(_ level: ThinkingLevel) {
            if level != displayedLevel { onSetThinkingLevel?(level) }
        }

        private var levelStrip: some View {
            HStack(spacing: 2) {
                ForEach(availableLevels, id: \.self) { level in
                    let selected = level == displayedLevel
                    Button { choose(level) } label: {
                        HStack(spacing: 2) {
                            Text(verbatim: level.displayName)
                                .font(.footnote.weight(selected ? .semibold : .regular))
                            if selected && level != thinkingLevel {
                                PsycheIconView(systemName: "arrow.up", size: PsycheIconMetrics.decoration)
                            }
                        }
                        .foregroundStyle(selected ? PsycheColors.interactivePrimaryLabel : PsycheColors.textSecondary)
                        .padding(.horizontal, 9)
                        .frame(minWidth: 44, minHeight: 32)
                        .background(selected ? PsycheColors.interactivePrimaryBg : .clear, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }

        /// A narrow screen, long translations or a model with many levels
        /// should never squeeze the command name down to a handful of letters.
        private var levelMenu: some View {
            Menu {
                ForEach(availableLevels, id: \.self) { level in
                    Button {
                        onSetThinkingLevel?(level)
                    } label: {
                        if level == displayedLevel {
                            Label(level.displayName, systemImage: "checkmark")
                        } else {
                            Text(verbatim: level.displayName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(verbatim: displayedLevel.displayName).font(.subheadline.weight(.medium))
                    PsycheIconView(systemName: displayedLevel == thinkingLevel ? "chevron.down" : "arrow.up", size: 12)
                }
                .foregroundStyle(PsycheColors.textPrimary)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Capsule())
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(Text("Thinking level"))
            .accessibilityValue(Text(verbatim: displayedLevel.displayName))
        }
    }
}
