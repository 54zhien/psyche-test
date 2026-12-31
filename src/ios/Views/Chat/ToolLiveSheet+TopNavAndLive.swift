import Combine
import SwiftUI
import UIKit
import WebKit

extension ToolLiveSheet {
    var toolSheetContent: some View {
        NavigationStack {
            VStack(spacing: 0) {
                liveContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                bottomBar
            }
            .background(PsycheColors.bgCanvas)
            .navigationTitle("Psyche Computer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PsycheIconButton(icon: .close, label: Text("Close"), action: { dismiss() })
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    toolSheetActions
                }
            }
        }
        .fullScreenCover(isPresented: $showTerminal) {
            NavigationStack {
                // Pre-fill the shell command the tool is currently running,
                // WITHOUT a trailing newline — the user can review/edit and
                // press Enter themselves (intentional, not auto-run).
                ISHTerminalView(
                    sessionId: sessionId,
                    showCloseButton: true,
                    initCommand: terminalPrefillCommand
                )
            }
            .preferredColorScheme(.dark)
        }
        // [T-applock-cover-bypass] A tool sheet is a child presentation of the
        // chat page, so the app lock's dismiss-all must reach this cover too;
        // otherwise the terminal stays live above the lock screen.
        .modifier(DismissImmersiveCoversListener {
            if showTerminal { showTerminal = false }
        })
    }

    /// Command to pre-fill in the terminal when the top-right terminal button
    /// is tapped. Only shell_execute tools carry a runnable command; all other
    /// tool kinds fall through to no pre-fill so the terminal just opens on a
    /// fresh prompt.
    @ViewBuilder
    private var toolSheetActions: some View {
        if isLive, onBrowserTakeover != nil, case .browserTool = block.kind {
            Button {
                onBrowserTakeover?()
                activeSheet = .takeoverBrowser
            } label: {
                ZStack {
                    PsycheIconView(systemName: "hand.point.up.left", size: PsycheIconMetrics.badge)
                        .offset(x: -2, y: -1)
                    PsycheIconView(systemName: "globe", size: PsycheIconMetrics.decoration)
                        .offset(x: 5, y: 5)
                }
                .foregroundStyle(PsycheColors.textPrimary)
            }
            .accessibilityLabel(Text("Open Browser"))
            .floatingGlassControl(in: Circle())
        } else if case .browserTool = block.kind, browserPool != nil {
            Button { activeSheet = .takeoverBrowser } label: {
                toolIcon
                    .font(PsycheTypography.titleSmall)
                    .foregroundStyle(PsycheColors.textPrimary)
            }
            .accessibilityLabel(Text("Open Browser"))
            .floatingGlassControl(in: Circle())
        } else if case .fileWriteTool = block.kind {
            PsycheIconButton(icon: .copy, label: Text("Copy")) {
                let text = block.streamingFileContent
                    ?? extractWriteContent()
                    ?? block.content
                UIPasteboard.general.string = text
                PsycheToast.showCopied(in: nil)
            }
        } else if case .fileReadTool = block.kind {
            PsycheIconButton(icon: .copy, label: Text("Copy")) {
                UIPasteboard.general.string = block.content
                PsycheToast.showCopied(in: nil)
            }
        } else if case .fileEditTool = block.kind {
            PsycheIconButton(icon: .copy, label: Text("Copy")) {
                let editStrings = extractEditStrings()
                let text = editStrings.map { "OLD:\n\($0.oldString)\n\nNEW:\n\($0.newString)" } ?? block.content
                UIPasteboard.general.string = text
                PsycheToast.showCopied(in: nil)
            }
        } else if case .readImageTool = block.kind {
            PsycheIconButton(icon: .copy, label: Text("Copy")) {
                guard let path = block.imageFilePath else { return }
                Task { @MainActor in
                    guard let image = await loadOriginalImageFile(URL(fileURLWithPath: path)) else { return }
                    UIPasteboard.general.image = image
                    PsycheToast.showCopied(in: nil)
                }
            }
        } else if case .memoryTool = block.kind {
            PsycheIconButton(icon: .copy, label: Text("Copy")) {
                let text = memoryWriteContentFromArgs() ?? block.content
                UIPasteboard.general.string = text
                PsycheToast.showCopied(in: nil)
            }
        } else if case .delegateTool = block.kind {
            // [T-sub-agents-resume] Only for a run the app lost when it
            // was killed. A finished / cancelled / timed-out agent is
            // not offered this: those ended by decision, and a button
            // inviting the user around that decision would be wrong.
            if isInterruptedAgent(block) {
                PsycheIconButton(icon: .refresh, label: Text("Resume sub agent", comment: "VoiceOver label for the button that restarts an interrupted sub agent")) {
                    let childId = block.helperChildSessionId
                        ?? (AIChatViewModel.parseDelegateResult(block.content)?["child_session_id"] as? String)
                    guard let childId, let sid = sessionId,
                          let parent = ViewModelCache.shared.get(for: sid) else { return }
                    AppLogger(category: "ToolLiveSheet").info("[agent] resume tapped child=\(childId.prefix(8))")
                    dismiss()
                    Task { @MainActor in
                        if let why = await parent.resumeInterruptedHelper(childSessionId: childId) {
                            AppLogger(category: "ToolLiveSheet").warning("[agent] resume refused — \(why)")
                        }
                    }
                }
            }
            // An agent block has no shell
            // command to prefill; its top-right action is the child's
            // live conversation, behind a chat-bubble glyph.
            PsycheIconButton(icon: .chatBubbles, label: Text(AppLocalized("Open live agent conversation"))) {
                // [T-subagent-link-survives-reload] Last resort: the live
                // job that this block started, by tool_use id.
                let childId = block.helperChildSessionId
                    ?? (AIChatViewModel.parseDelegateResult(block.content)?["child_session_id"] as? String)
                    ?? block.toolUseId.flatMap { AgentJobRegistry.shared.childSessionId(forToolUseId: $0) }
                AppLogger(category: "ToolLiveSheet").info("[agent] transcript button tapped child=\(childId?.prefix(8) ?? "nil") linked=\(block.helperChildSessionId != nil) tool=\(block.toolUseId?.prefix(12) ?? "nil")")
                guard let childId else {
                    AppLogger(category: "ToolLiveSheet").warning("[agent] transcript button: no child session for tool=\(block.toolUseId?.prefix(12) ?? "nil") — nothing to open")
                    return
                }
                // [T-agent-transcript-halfsheet] Stack the transcript ON
                // TOP of this tool sheet, so closing it returns here.
                //
                // This used to dismiss this sheet and have the chat page
                // present a full-screen cover, which is exactly what
                // users hit: going "back" landed on the chat, not on the
                // tool sheet they had opened it from.
                //
                // The earlier nested attempt failed because the cover was
                // attached to a view inside the per-block content, which
                // is torn down whenever a running agent's block
                // re-renders. `activeSheet` is ToolLiveSheet's own
                // root-level @State and its `.sheet(item:)` sits on the
                // root of the body, so a block re-render cannot reach it.
                let title = block.toolSummary ?? block.toolDescription
                activeSheet = .agentTranscript(HelperSheetTarget(id: childId, title: title))
            }
            .accessibilityIdentifier("agentTranscriptButton")
        } else if terminalUnlocked {
            Button { showTerminal = true } label: {
                toolIcon
                    .foregroundStyle(PsycheColors.textPrimary)
            }
            .accessibilityLabel(Text("Open Terminal"))
            .floatingGlassControl(in: Circle())
        }
    }

    private var terminalPrefillCommand: String? {
        if case .shellTool(let cmd) = block.kind, !cmd.isEmpty {
            return cmd
        }
        return nil
    }

    @ViewBuilder
    private var toolIcon: some View {
        switch block.kind {
        case .shellTool: PsycheIconView(systemName: "terminal")
        case .fileReadTool: PsycheIconView(systemName: "doc.text")
        case .fileWriteTool: PsycheIconView(systemName: "doc.text.fill")
        case .fileEditTool: PsycheIconView(systemName: "square.and.pencil")
        case .browserTool: PsycheIconView(systemName: "globe")
        case .readImageTool: PsycheIconView(systemName: "photo")
        case .memoryTool: PsycheIconView(systemName: "brain.head.profile")
        case .delegateTool: PsycheIconView(systemName: HelperAccent.icon)
        case .userAskTool: PsycheIconView(systemName: "questionmark.bubble")
        case .info: PsycheIconView(systemName: "arrow.triangle.2.circlepath")
        case .text: PsycheIconView(systemName: "text.alignleft")
        case .thinking: PsycheIconView(.thinking)
        }
    }

    // MARK: - Live content area

    @ViewBuilder
    var liveContent: some View {
        if case .userAskTool = block.kind {
            // [T-user-ask-thumbnail] The same digest as the tile, never the
            // raw stream placeholder or the result JSON.
            UserAskSummaryView(block: block, compact: false)
        } else if isLive {
            // Currently executing — show live content
            switch block.kind {
            case .browserTool: browserContent
            case .fileWriteTool:
                let liveText = block.streamingFileContent.flatMap { $0.isEmpty ? nil : $0 } ?? block.content
                fileEditorContent(liveText, isStreaming: true)
            case .fileEditTool:
                fileDiffContent(isStreaming: true)
            case .fileReadTool: fileEditorContent(block.content)
            case .readImageTool:
                // [T-readimage-fail-visible] Same card as the completed view,
                // so "reading…" and a failure reason sit in a framed card.
                toolResultImage(block.imageFilePath.map { URL(fileURLWithPath: $0) }) {
                    readImageResultContent(block.content)
                }
            case .memoryTool:
                let content = memoryWriteContentFromArgs() ?? block.content
                memoryEditorContent(content, action: memoryActionName(), isStreaming: true)
            case .delegateTool:
                HelperDetailCard(block: block)
            default: textContent
            }
        } else if case .delegateTool = block.kind {
            // A helper's persisted snapshot is the result JSON — never show it raw.
            HelperDetailCard(block: block)
        } else if let snap = currentSnapshot {
            // Completed with a persisted snapshot — render it
            snapshotContent(snap)
        } else {
            // Fallback to block content
            switch block.kind {
            case .browserTool:
                toolResultImage(block.imageFilePath.map { URL(fileURLWithPath: $0) }) {
                    browserTextResultContent(block.content)
                }
            case .readImageTool:
                toolResultImage(block.imageFilePath.map { URL(fileURLWithPath: $0) }) {
                    readImageResultContent(block.content)
                }
            case .fileEditTool:
                fileDiffContent()
            case .fileWriteTool(let path), .fileReadTool(let path):
                let hostURL = RootfsManager.shared.dataPath.appendingPathComponent(String(path.dropFirst()))
                ToolFilePreview(url: hostURL, read: ToolPreviewFile.text) { diskContent in
                    if let diskContent, !diskContent.isEmpty {
                        fileEditorContent(diskContent, toolResult: block.content)
                    } else {
                        fileEditorContent(block.content)
                    }
                }
                .id(block.id)
            case .memoryTool:
                let content = memoryWriteContentFromArgs() ?? block.content
                memoryEditorContent(content, action: memoryActionName(), resultText: block.content)
            case .delegateTool:
                HelperDetailCard(block: block)
            default:
                textContent
            }
        }
    }

    /// Render a persisted snapshot (image or text).
    @ViewBuilder
    private func snapshotContent(_ item: ToolSnapshotItem) -> some View {
        switch item.snapshot.type {
        case .image:
            if let ref = item.snapshot.mediaRef {
                toolResultImage(item.mediaResolver(ref)) { textContent }
            } else {
                textContent
            }
        case .text:
            if case .fileWriteTool = block.kind, let text = item.snapshot.text, !text.isEmpty {
                fileEditorContent(text, toolResult: block.content)
            } else if case .fileEditTool = block.kind {
                fileDiffContent()
            } else if case .fileReadTool = block.kind, let text = item.snapshot.text, !text.isEmpty {
                fileEditorContent(text)
            } else if case .memoryTool = block.kind {
                let content = memoryWriteContentFromArgs() ?? item.snapshot.text ?? block.content
                memoryEditorContent(content, action: memoryActionName(), resultText: block.content)
            } else if case .browserTool = block.kind, let text = item.snapshot.text, !text.isEmpty {
                browserTextResultContent(text)
            } else if case .readImageTool = block.kind {
                readImageResultContent(item.snapshot.text.flatMap { $0.isEmpty ? nil : $0 } ?? block.content)
            } else if let text = item.snapshot.text, !text.isEmpty {
                snapshotTextContent(text)
            } else {
                textContent
            }
        }
    }

    /// Combined browser result: action capsules + screenshot image + result text card.
    private func toolResultImage<Fallback: View>(_ url: URL?, @ViewBuilder fallback: @escaping () -> Fallback) -> some View {
        ToolFilePreview(url: url, read: ToolPreviewFile.image) { image in
            if let image, let url {
                browserResultContent(image: image, original: url, text: block.content)
            } else {
                fallback()
            }
        }
        .id(block.id)
    }

    func browserResultContent(image: UIImage, original: URL, text: String) -> some View {
        let action: String = {
            if case .browserTool(let a) = block.kind { return a }
            return ""
        }()
        let url: String = resolvedBrowserURL
        let script: String? = browserScriptFromArgs()

        return ScrollView {
            VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                // Action + URL capsules
                if !action.isEmpty || !url.isEmpty {
                    HStack(spacing: PsycheSpacing.sm) {
                        if !action.isEmpty {
                            Text(action)
                                .font(PsycheTypography.captionBold)
                                .foregroundStyle(PsycheColors.roomAccent)
                                .padding(.horizontal, PsycheSpacing.smPlus)
                                .padding(.vertical, PsycheSpacing.xs)
                                .background(PsycheColors.bgRecess)
                                .overlay(Capsule().stroke(PsycheColors.borderLight, lineWidth: PsycheSpacing.px))
                                .clipShape(Capsule())
                        }
                        if !url.isEmpty {
                            CopyableURLCapsule(url: url)
                        }
                    }
                    .padding(.horizontal, PsycheSpacing.md)
                    .padding(.top, PsycheSpacing.md)
                }

                // JS script card for execute_js
                if let script {
                    jsScriptCard(script)
                }

                // Screenshot — shadowed card matching read_image style.
                // Use .scaledToFit + frame(maxWidth:.infinity) so the image
                // shrinks to the container width regardless of its intrinsic
                // pixel size; previously a GeometryReader-based explicit
                // .frame(width:height:) sometimes ended up applying a
                // proposed-size that was larger than the visible viewport,
                // leaving the right edge clipped.
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .modifier(InspectorSurface(fill: .clear))
                    .shadow(color: PsycheColors.textPrimary.opacity(0.12), radius: PsycheSpacing.sm, x: 0, y: PsycheSpacing.xxs)
                    .contextMenu {
                        Button {
                            Task { @MainActor in
                                UIPasteboard.general.image = await loadOriginalImageFile(original) ?? image
                            }
                        } label: {
                            PsycheLabel("Copy Image", icon: .copy)
                        }
                    }
                    .padding(.horizontal, PsycheSpacing.md)
                    .padding(.top, action.isEmpty && url.isEmpty ? PsycheSpacing.md : 0)

                    // Result text — file editor style card
                    if !text.isEmpty {
                        VStack(spacing: 0) {
                            // Title bar
                            HStack(spacing: PsycheSpacing.xsPlus) {
                                PsycheIconView(systemName: "globe", size: PsycheIconMetrics.badge)
                                    .foregroundStyle(PsycheColors.textSecondary)
                                Text("Result")
                                    .font(PsycheTypography.bodySmall.weight(.medium))
                                    .foregroundStyle(PsycheColors.textPrimary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, PsycheSpacing.smPlus)
                            .background(PsycheColors.bgSecondary)

                            Divider()

                            // Result content — chunked + windowed, and now
                            // sanitized: this path used to feed raw text
                            // (ANSI codes, unbounded line length) straight
                            // into CoreText.
                            VStack(alignment: .leading, spacing: 0) {
                                LazyRevealChunks(chunks: Self.chunkedLines(text), resetKey: block.id) { t in
                                    Text(t)
                                        .font(PsycheTypography.monoCode)
                                        .foregroundStyle(PsycheColors.textPrimary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, PsycheSpacing.mdPlus)
                                }
                            }
                            .textSelection(.enabled)
                            .padding(.vertical, PsycheSpacing.mdPlus)
                        }
                        .modifier(InspectorSurface())
                        .padding(.horizontal, PsycheSpacing.md)
                    }
            }
            .padding(.bottom, PsycheSpacing.lg)
        }
    }

    /// Browser text-only result: action + URL capsules + file-editor-style result card.
    private func browserTextResultContent(_ text: String) -> some View {
        let action: String = {
            if case .browserTool(let a) = block.kind { return a }
            return ""
        }()
        let url: String = resolvedBrowserURL
        let script: String? = browserScriptFromArgs()

        return ScrollView {
            VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                // Action + URL capsules
                if !action.isEmpty || !url.isEmpty {
                    HStack(spacing: PsycheSpacing.sm) {
                        if !action.isEmpty {
                            Text(action)
                                .font(PsycheTypography.captionBold)
                                .foregroundStyle(PsycheColors.roomAccent)
                                .padding(.horizontal, PsycheSpacing.smPlus)
                                .padding(.vertical, PsycheSpacing.xs)
                                .background(PsycheColors.bgRecess)
                                .overlay(Capsule().stroke(PsycheColors.borderLight, lineWidth: PsycheSpacing.px))
                                .clipShape(Capsule())
                        }
                        if !url.isEmpty {
                            CopyableURLCapsule(url: url)
                        }
                    }
                    .padding(.horizontal, PsycheSpacing.md)
                    .padding(.top, PsycheSpacing.md)
                }

                // JS script card for execute_js
                if let script {
                    jsScriptCard(script)
                }

                // Result text — file editor style card
                if !text.isEmpty {
                    VStack(spacing: 0) {
                        // Title bar
                        HStack(spacing: PsycheSpacing.xsPlus) {
                            PsycheIconView(systemName: "globe", size: PsycheIconMetrics.badge)
                                .foregroundStyle(PsycheColors.textSecondary)
                            Text("Result")
                                .font(PsycheTypography.bodySmall.weight(.medium))
                                .foregroundStyle(PsycheColors.textPrimary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, PsycheSpacing.smPlus)
                        .background(PsycheColors.bgSecondary)

                        Divider()

                        // Result content — chunked + windowed (was one Text
                        // holding the whole result).
                        VStack(alignment: .leading, spacing: 0) {
                            LazyRevealChunks(chunks: Self.chunkedLines(text), resetKey: block.id) { t in
                                Text(t)
                                    .font(PsycheTypography.monoCode)
                                    .foregroundStyle(PsycheColors.textPrimary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, PsycheSpacing.mdPlus)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(.vertical, PsycheSpacing.mdPlus)
                    }
                    .modifier(InspectorSurface())
                    .padding(.horizontal, PsycheSpacing.md)
                }
            }
            .padding(.bottom, PsycheSpacing.lg)
        }
    }

    /// Rendered snapshot text (last N lines of tool output).
    func snapshotTextContent(_ text: String) -> some View {
        GeometryReader { geo in
            let cardWidth = geo.size.width - 2 * PsycheSpacing.md
            let cardMinHeight = cardWidth * 3.0 / 4.0
            Group {
                if case .shellTool(let cmd) = block.kind {
                    // Shell: command header + chunked output. Chunking avoids the
                    // SwiftUI `Text` soft-truncation ceiling on long output.
                    let cmdPrefix = "$ \(cmd)\n"
                    let output = text.hasPrefix(cmdPrefix) ? String(text.dropFirst(cmdPrefix.count)) : text
                    let chunks = Self.chunkedLines(output.isEmpty ? " " : output)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("$ \(cmd)")
                                .font(PsycheTypography.monoCode.weight(.bold))
                                .foregroundColor(PsycheColors.glassButtonGold)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, PsycheSpacing.mdPlus)
                                .padding(.top, PsycheSpacing.mdPlus)

                            LazyRevealChunks(chunks: chunks, resetKey: block.id) { text in
                                Text(attributedShellLine(text))
                                    .font(PsycheTypography.monoCode)
                                    .foregroundColor(accentColor)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, PsycheSpacing.mdPlus)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(.bottom, PsycheSpacing.mdPlus)
                        .frame(maxWidth: .infinity, minHeight: cardMinHeight, alignment: .topLeading)
                        .modifier(InspectorSurface(fill: PsycheColors.bgCanvas))
                        .environment(\.colorScheme, .dark)
                        .padding(.horizontal, PsycheSpacing.md)
                        .padding(.top, PsycheSpacing.md)
                        .padding(.bottom, PsycheSpacing.lg)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if !contentHeader.isEmpty {
                                Text(contentHeader)
                                    .font(PsycheTypography.bodySmall.weight(.medium))
                                    .foregroundStyle(PsycheColors.textSecondary)
                                    .padding(.horizontal, PsycheSpacing.lg)
                                    .padding(.top, PsycheSpacing.lg)
                                    .padding(.bottom, PsycheSpacing.sm)
                                    .frame(maxWidth: .infinity, alignment: .center)
                            }

                            // Chunked + windowed:
                            // this generic snapshot path is where any tool
                            // without a dedicated renderer lands, so a 50KB
                            // subagent result used to be one giant Text.
                            VStack(alignment: .leading, spacing: 0) {
                                LazyRevealChunks(chunks: Self.chunkedLines(text.isEmpty ? " " : text), resetKey: block.id) { t in
                                    Text(t)
                                        .font(PsycheTypography.monoCode)
                                        .foregroundStyle(accentColor)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, PsycheSpacing.mdPlus)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: cardMinHeight, alignment: .topLeading)
                            .textSelection(.enabled)
                            .padding(.vertical, PsycheSpacing.mdPlus)
                            .modifier(InspectorSurface())
                            .padding(.horizontal, PsycheSpacing.md)
                        }
                        .padding(.bottom, PsycheSpacing.lg)
                    }
                }
            }
        }
    }
}
