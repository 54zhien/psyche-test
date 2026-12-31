import Combine
import SwiftUI
import UIKit
import WebKit

extension ToolLiveSheet {
    // MARK: - File Edit Diff Helpers

    /// Extracts `old_string` and `new_string` from the tool input args JSON for file_edit.
    func extractEditStrings() -> (oldString: String, newString: String)? {
        guard let json = block.toolInputArgs,
              let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let old = dict["old_string"] as? String,
              let new = dict["new_string"] as? String else { return nil }
        return (old, new)
    }

    /// Extract the written file content from toolInputArgs for file_write blocks.
    func extractWriteContent() -> String? {
        guard let json = block.toolInputArgs,
              let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = dict["content"] as? String else { return nil }
        return content
    }

    /// Diff-style card for file_edit results showing removed lines (red) and added lines (green).
    func fileDiffContent(isStreaming: Bool = false) -> some View {
        let filePath: String = {
            if case .fileEditTool(let p) = block.kind { return p }
            return "file"
        }()
        let fileName = (filePath as NSString).lastPathComponent
        let editStrings = extractEditStrings()
        let oldText = editStrings?.oldString ?? block.streamingFileContent ?? ""
        let newText = editStrings?.newString ?? ""
        let hasEditData = editStrings != nil || (block.streamingFileContent != nil && !(block.streamingFileContent?.isEmpty ?? true))
        let toolResult = isStreaming ? nil : block.content

        // Compute size label for title bar (just byte size, not the result message)
        let sizeLabel: String = {
            if isStreaming { return "streaming…" }
            let totalBytes = oldText.utf8.count + newText.utf8.count
            return Self.formatBytes(totalBytes)
        }()

        // Parse replacement count from tool result (e.g. "Edited /root/test.txt (1 replacement, 234 bytes)")
        let resultDetail: String? = {
            guard let result = toolResult, !result.isEmpty else { return nil }
            // Extract parenthesized detail like "(1 replacement, 234 bytes)"
            if let range = result.range(of: #"\(([^)]+)\)"#, options: .regularExpression) {
                return String(result[range])
            }
            return nil
        }()

        return Group {
            if hasEditData {
                GeometryReader { geo in
                    let cardWidth = geo.size.width - 2 * PsycheSpacing.md
                    let cardMinHeight = cardWidth * 3.0 / 4.0
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            // Diff card
                            VStack(spacing: 0) {
                            // Title bar — filename + byte size only
                            HStack(spacing: PsycheSpacing.xsPlus) {
                                PsycheIconView(systemName: "square.and.pencil", size: PsycheIconMetrics.badge)
                                    .foregroundStyle(PsycheColors.statusWarningText)
                                Text(fileName)
                                    .font(PsycheTypography.bodySmall.weight(.medium))
                                    .foregroundStyle(PsycheColors.diffHunkText)
                                    .lineLimit(1)
                                Text("(\(sizeLabel))")
                                    .font(PsycheTypography.micro)
                                    .foregroundStyle(isStreaming ? PsycheColors.statusWarningText : PsycheColors.textTertiary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, PsycheSpacing.smPlus)
                            .background(PsycheColors.diffHunkBg)

                            Divider()

                            // Diff body — lines are flush against each other
                            // and against the title divider so the red/green
                            // bands read as a continuous ribbon. `spacing: 0`
                            // on the outer VStack drops the SwiftUI default
                            // line spacing; the per-line backgrounds own all
                            // the visible padding.
                            VStack(alignment: .leading, spacing: 0) {
                                // Removed lines (red)
                                if !oldText.isEmpty {
                                    let oldChunks = Self.chunkedDiffLines(oldText, prefix: "- ")
                                    LazyRevealChunks(chunks: oldChunks, resetKey: block.id) { text in
                                        Text(text)
                                            .font(PsycheTypography.monoCode)
                                            .foregroundStyle(PsycheColors.diffRemovedText)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, PsycheSpacing.mdPlus)
                                            .padding(.vertical, PsycheSpacing.xxs)
                                            .background(PsycheColors.diffRemovedBg)
                                    }
                                }
                                // Added lines (green)
                                if !newText.isEmpty {
                                    let newChunks = Self.chunkedDiffLines(newText, prefix: "+ ")
                                    LazyRevealChunks(chunks: newChunks, resetKey: block.id) { text in
                                        Text(text)
                                            .font(PsycheTypography.monoCode)
                                            .foregroundStyle(PsycheColors.diffAddedText)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, PsycheSpacing.mdPlus)
                                            .padding(.vertical, PsycheSpacing.xxs)
                                            .background(PsycheColors.diffAddedBg)
                                    }
                                }
                            }
                            .textSelection(.enabled)

                            // Result info section (inside the card, separated by divider).
                            // Spacer pushes the footer to the bottom of the card when
                            // the diff body is shorter than cardMinHeight. Keep both the
                            // Spacer and the Divider inside `if !isStreaming` so the
                            // streaming layout (no footer) is unchanged.
                            if !isStreaming {
                                Spacer(minLength: 0)
                                Divider()

                                // Status-aware footer: success → "Edited <path> (1 replacement, …)";
                                // failed → "Failed to edit <path>" + full error message from
                                // toolResult (e.g. "old_string not found … First 20 lines: …");
                                // cancelled → "Cancelled".
                                let (label, labelColor): (String, Color) = {
                                    switch block.toolStatus {
                                    case .failed:    return (AppLocalized("Failed to edit"), PsycheColors.destructiveLabel)
                                    case .cancelled: return (AppLocalized("Cancelled"),     PsycheColors.statusWarningText)
                                    default:         return (AppLocalized("Edited"),        PsycheColors.textPrimary)
                                    }
                                }()
                                let isFailure: Bool = {
                                    if case .failed = block.toolStatus { return true }
                                    if case .cancelled = block.toolStatus { return true }
                                    return false
                                }()
                                VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                                    HStack(spacing: PsycheSpacing.xs) {
                                        Text(label)
                                            .font(PsycheTypography.captionBold)
                                            .foregroundStyle(labelColor)
                                        Text(filePath)
                                            .font(PsycheTypography.monoMeta)
                                            .foregroundStyle(PsycheColors.textSecondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                    }
                                    if isFailure, let errText = toolResult, !errText.isEmpty {
                                        // Show the model-visible error text so the user
                                        // sees the same explanation the agent is acting on.
                                        // Trim leading "Error: " prefix to avoid the redundant
                                        // "Failed to edit … Error: …" stacking, and cap at 6
                                        // lines to keep the card height bounded.
                                        Text(Self.trimmedErrorMessage(errText))
                                            .font(PsycheTypography.monoMeta)
                                            .foregroundStyle(PsycheColors.textSecondary)
                                            .lineLimit(6)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .textSelection(.enabled)
                                    } else if let detail = resultDetail {
                                        Text(detail)
                                            .font(PsycheTypography.bodySmall)
                                            .foregroundStyle(PsycheColors.textTertiary)
                                    }
                                }
                                .padding(.horizontal, PsycheSpacing.mdPlus)
                                .padding(.vertical, PsycheSpacing.smPlus)
                            }
                        }
                            .frame(maxWidth: .infinity, minHeight: cardMinHeight, maxHeight: .infinity, alignment: .topLeading)
                            .modifier(InspectorSurface())
                            .padding(.horizontal, PsycheSpacing.md)
                            .padding(.top, PsycheSpacing.md)
                        }
                        .padding(.bottom, PsycheSpacing.lg)
                    }
                }
            } else {
                fileEditorContent(block.content)
            }
        }
    }

    // MARK: - Memory Tool Helpers

    /// Extracts the `content` field from the tool input args JSON for memory_write.
    func memoryWriteContentFromArgs() -> String? {
        guard let argsJson = block.toolInputArgs,
              let data = argsJson.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = obj["content"] as? String else { return nil }
        return content
    }

    /// Returns the action name from the memoryTool kind (e.g. "memory_write", "memory_get").
    func memoryActionName() -> String {
        if case .memoryTool(let action) = block.kind { return action }
        return "memory"
    }

    // MARK: - Browser Helper Methods

    /// Resolves the browser URL for the current block. Checks (in order):
    /// 1. `browserURL` on the block (set at runtime or restored from persisted `pageURL`)
    /// 2. `url` field in persisted `toolInputArgs` (for navigate/new_tab/fetch)
    /// 3. Inherited from the nearest preceding browser block that has a URL
    ///
    /// Returns an empty string for any block that is not a browser tool —
    /// otherwise other tool kinds (e.g. `readImageTool`) that reuse
    /// `browserResultContent` for their image+text rendering would pick up
    /// an unrelated URL from a previous browser step and display it above
    /// the read-image result.
    var resolvedBrowserURL: String {
        guard case .browserTool = block.kind else { return "" }
        if let url = block.browserURL, !url.isEmpty { return url }
        // Try extracting url from this block's args
        if let url = extractURLFromArgs(block) { return url }
        // Inherit from preceding browser block
        let idx = min(currentIdx, toolBlocks.count - 1)
        if idx > 0 {
            for i in stride(from: idx - 1, through: 0, by: -1) {
                let prev = toolBlocks[i]
                if let url = prev.browserURL, !url.isEmpty { return url }
                if let url = extractURLFromArgs(prev) { return url }
            }
        }
        return ""
    }

    private func extractURLFromArgs(_ blk: AssistantBlock) -> String? {
        guard let json = blk.toolInputArgs,
              let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let url = dict["url"] as? String,
              !url.isEmpty else { return nil }
        return url
    }

    /// Extracts the `script` field from the tool input args JSON for execute_js.
    func browserScriptFromArgs() -> String? {
        guard let json = block.toolInputArgs,
              let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let script = dict["script"] as? String,
              !script.isEmpty else { return nil }
        return script
    }

    /// Code card showing the JS script content for execute_js actions.
    func jsScriptCard(_ script: String) -> some View {
        VStack(spacing: 0) {
            // Title bar
            HStack(spacing: PsycheSpacing.xsPlus) {
                PsycheIconView(systemName: "chevron.left.forwardslash.chevron.right", size: PsycheIconMetrics.badge)
                    .foregroundStyle(PsycheColors.roomAccent.opacity(0.8))
                Text("JavaScript")
                    .font(PsycheTypography.bodySmall.weight(.medium))
                    .foregroundStyle(PsycheColors.statusWarningText)
                    .lineLimit(1)
                Spacer()
                Text(Self.formatBytes(script.utf8.count))
                    .font(PsycheTypography.micro)
                    .foregroundStyle(PsycheColors.textTertiary)
            }
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.smPlus)
            .background(PsycheColors.bgSecondary)

            Divider()

            // Script content — chunked + windowed; execute_js scripts are
            // usually small but nothing bounds them.
            VStack(alignment: .leading, spacing: 0) {
                LazyRevealChunks(chunks: Self.chunkedLines(script), resetKey: block.id) { t in
                    Text(t)
                        .font(PsycheTypography.monoMeta)
                        .foregroundStyle(PsycheColors.syntaxDefault)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, PsycheSpacing.md)
                }
            }
            .textSelection(.enabled)
            .padding(.vertical, PsycheSpacing.md)
        }
        .modifier(InspectorSurface())
        .padding(.horizontal, PsycheSpacing.md)
    }

    /// Editor-style card for memory tool content, matching `fileEditorContent` visual style.
    func memoryEditorContent(_ memoryContent: String, action: String, resultText: String? = nil, isStreaming: Bool = false) -> some View {
        let byteCount = memoryContent.utf8.count
        let sizeLabel = isStreaming
            ? "\(Self.formatBytes(byteCount)) received"
            : Self.formatBytes(byteCount)

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    // Title bar
                    HStack(spacing: PsycheSpacing.xsPlus) {
                        PsycheIconView(systemName: "brain.head.profile", size: PsycheIconMetrics.badge)
                            .foregroundStyle(PsycheColors.roomAccent.opacity(0.8))
                        Text(action)
                            .font(PsycheTypography.bodySmall.weight(.medium))
                            .foregroundStyle(PsycheColors.roomAccent)
                            .lineLimit(1)
                        Text("(\(sizeLabel))")
                            .font(PsycheTypography.micro)
                            .foregroundStyle(isStreaming ? PsycheColors.statusWarningText : PsycheColors.roomAccent.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, PsycheSpacing.smPlus)
                    .background(PsycheColors.bgSecondary)

                    Divider()

                    // Memory content body. Streaming keeps the full live tail
                    // (liveChunkedLines already caps at 500 lines); completed
                    // views get the reveal window.
                    VStack(alignment: .leading, spacing: 0) {
                        if isStreaming {
                            ForEach(Self.liveChunkedLines(memoryContent.isEmpty ? " " : memoryContent), id: \.id) { chunk in
                                Text(chunk.text)
                                    .font(PsycheTypography.monoCode)
                                    .foregroundStyle(PsycheColors.roomAccent)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, PsycheSpacing.mdPlus)
                            }
                        } else {
                            LazyRevealChunks(chunks: Self.chunkedLines(memoryContent.isEmpty ? " " : memoryContent), resetKey: block.id) { text in
                                Text(text)
                                    .font(PsycheTypography.monoCode)
                                    .foregroundStyle(PsycheColors.roomAccent)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, PsycheSpacing.mdPlus)
                            }
                        }
                    }
                    .textSelection(.enabled)
                    .padding(.vertical, PsycheSpacing.mdPlus)
                }
                .modifier(InspectorSurface())
                .padding(.horizontal, PsycheSpacing.md)
                .padding(.top, PsycheSpacing.md)
            }
            .padding(.bottom, PsycheSpacing.lg)
        }
    }

    /// [T-readimage-fail-visible] read_image without an image to show: still
    /// reading, or failed. Same framed card as `fileEditorContent` (title
    /// bar, divider, monospaced body, rounded 0.5pt border, path footer) - it
    /// used to fall through to the generic text view, a bare line of tinted
    /// text with no container, and on a failure that line was the stale
    /// "Reading image …" progress text rather than the reason.
    func readImageResultContent(_ text: String) -> some View {
        let path: String = {
            if case .readImageTool(let p) = block.kind { return p }
            return ""
        }()
        let fileName = path.isEmpty ? "image" : (path as NSString).lastPathComponent
        let failed: Bool = {
            if case .failed = block.toolStatus { return true }
            return false
        }()
        let body = text.isEmpty ? " " : text

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    // Title bar
                    HStack(spacing: PsycheSpacing.xsPlus) {
                        PsycheIconView(systemName: failed ? "exclamationmark.triangle.fill" : "photo", size: PsycheIconMetrics.badge)
                            .foregroundStyle(failed ? PsycheColors.destructiveLabel : PsycheColors.textSecondary)
                        Text(fileName)
                            .font(PsycheTypography.bodySmall.weight(.medium))
                            .foregroundStyle(PsycheColors.textPrimary)
                            .lineLimit(1)
                        if failed {
                            Text("Failed")
                                .font(PsycheTypography.micro)
                                .foregroundStyle(PsycheColors.destructiveLabel.opacity(0.9))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, PsycheSpacing.smPlus)
                    .background(PsycheColors.bgSecondary)

                    Divider()

                    Text(body)
                        .font(PsycheTypography.monoCode)
                        .foregroundStyle(failed ? PsycheColors.destructiveLabel : PsycheColors.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, PsycheSpacing.mdPlus)
                        .padding(.vertical, PsycheSpacing.mdPlus)
                        .textSelection(.enabled)
                }
                .modifier(InspectorSurface())
                .padding(.horizontal, PsycheSpacing.md)
                .padding(.top, PsycheSpacing.md)

                if !path.isEmpty {
                    HStack(spacing: PsycheSpacing.xsPlus) {
                        PsycheIconView(systemName: "info.circle", size: PsycheIconMetrics.badge)
                            .foregroundStyle(PsycheColors.textSecondary)
                        Text(path)
                            .font(PsycheTypography.monoMeta)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, PsycheSpacing.md)
                    .padding(.vertical, PsycheSpacing.smPlus)
                    .modifier(InspectorSurface(fill: PsycheColors.bgInlineCode, radius: PsycheRadius.md))
                    .padding(.horizontal, PsycheSpacing.md)
                    .padding(.top, PsycheSpacing.sm)
                }
            }
            .padding(.bottom, PsycheSpacing.lg)
        }
    }

    func fileEditorContent(_ fileContent: String, toolResult: String? = nil, isStreaming: Bool = false) -> some View {
        let fileName: String = {
            if case .fileWriteTool(let p) = block.kind { return (p as NSString).lastPathComponent }
            if case .fileEditTool(let p) = block.kind { return (p as NSString).lastPathComponent }
            if case .fileReadTool(let p) = block.kind { return (p as NSString).lastPathComponent }
            return "file"
        }()
        let isRead = { if case .fileReadTool = block.kind { return true }; return false }()
        let byteCount = fileContent.utf8.count
        let sizeLabel = isStreaming
            ? "\(Self.formatBytes(byteCount)) received"
            : Self.formatBytes(byteCount)

        let chunks = isStreaming
            ? Self.liveChunkedLines(fileContent.isEmpty ? " " : fileContent)
            : Self.chunkedLines(fileContent.isEmpty ? " " : fileContent)

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Editor card
                VStack(spacing: 0) {
                    // Title bar
                    HStack(spacing: PsycheSpacing.xsPlus) {
                        PsycheIconView(systemName: isRead ? "doc.text" : "doc.text.fill", size: PsycheIconMetrics.badge)
                            .foregroundStyle(PsycheColors.textSecondary)
                        Text(fileName)
                            .font(PsycheTypography.bodySmall.weight(.medium))
                            .foregroundStyle(PsycheColors.textPrimary)
                            .lineLimit(1)
                        Text("(\(sizeLabel))")
                            .font(PsycheTypography.micro)
                            .foregroundStyle(isStreaming ? PsycheColors.statusWarningText : PsycheColors.textTertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, PsycheSpacing.smPlus)
                    .background(PsycheColors.bgSecondary)

                    Divider()

                    // File content — chunked rendering. Streaming keeps the
                    // live tail (already capped at 500 lines); completed
                    // views get the reveal window.
                    VStack(alignment: .leading, spacing: 0) {
                        if isStreaming {
                            ForEach(chunks, id: \.id) { chunk in
                                Text(chunk.text)
                                    .font(PsycheTypography.monoCode)
                                    .foregroundStyle(PsycheColors.syntaxDefault)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, PsycheSpacing.mdPlus)
                            }
                        } else {
                            LazyRevealChunks(chunks: chunks, resetKey: block.id) { text in
                                Text(text)
                                    .font(PsycheTypography.monoCode)
                                    .foregroundStyle(PsycheColors.syntaxDefault)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, PsycheSpacing.mdPlus)
                            }
                        }
                    }
                    .textSelection(.enabled)
                    .padding(.vertical, PsycheSpacing.mdPlus)
                }
                .modifier(InspectorSurface())
                .padding(.horizontal, PsycheSpacing.md)
                .padding(.top, PsycheSpacing.md)

                // File info tips — shown for completed file_write / file_read
                let footerPath: String? = {
                    if isStreaming { return nil }
                    if case .fileWriteTool(let p) = block.kind { return p }
                    if case .fileReadTool(let p) = block.kind { return p }
                    return nil
                }()
                if let fullPath = footerPath {
                    HStack(spacing: PsycheSpacing.xsPlus) {
                        PsycheIconView(systemName: "info.circle", size: PsycheIconMetrics.badge)
                            .foregroundStyle(PsycheColors.textSecondary)
                        Text(fullPath)
                            .font(PsycheTypography.monoMeta)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(sizeLabel)
                            .font(PsycheTypography.monoMeta)
                            .foregroundStyle(PsycheColors.textTertiary)
                    }
                    .padding(.horizontal, PsycheSpacing.md)
                    .padding(.vertical, PsycheSpacing.smPlus)
                    .modifier(InspectorSurface(fill: PsycheColors.bgInlineCode, radius: PsycheRadius.md))
                    .padding(.horizontal, PsycheSpacing.md)
                    .padding(.top, PsycheSpacing.sm)
                }
            }
            .padding(.bottom, PsycheSpacing.lg)
        }
    }

    private static func formatBytes(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024.0) }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    /// Strip the `Error: ` prefix that the file_edit handler injects so the
    /// footer doesn't read "Failed to edit … Error: …". Trims trailing
    /// whitespace too. Preserves the trailing "First 20 lines:" body so the
    /// user has the same context the model sees.
    private static func trimmedErrorMessage(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("Error: ") { s.removeFirst("Error: ".count) }
        return s
    }

    /// Splits text into chunks of `chunkSize` lines for virtualized rendering.
    static func chunkedLines(_ text: String, chunkSize: Int = 40) -> [(id: Int, text: String)] {
        let sanitized = sanitizeForDisplay(text)
        let allLines = sanitized.split(separator: "\n", omittingEmptySubsequences: false)
        return stride(from: 0, to: max(allLines.count, 1), by: chunkSize).map { i in
            let end = min(i + chunkSize, allLines.count)
            return (i, allLines[i..<end].joined(separator: "\n"))
        }
    }

    /// Initial number of chunks to reveal for a
    /// given chunk list: min(lazyRenderInitialChunks, count), further clamped so
    /// the revealed text stays under `lazyRenderInitialByteCap` — covers the case
    /// of a few very long lines that fit in < 5 chunks but exceed 10KB.
    static func initialRevealCount(_ chunks: [(id: Int, text: String)]) -> Int {
        guard !chunks.isEmpty else { return 0 }
        var count = 0
        var bytes = 0
        for chunk in chunks.prefix(lazyRenderInitialChunks) {
            bytes += chunk.text.utf8.count
            count += 1
            if bytes >= lazyRenderInitialByteCap { break }
        }
        return max(1, count)
    }

    /// "Load more" / "Load all" footer shown under a partially-revealed result.
    /// Tapping bumps `revealedChunkCount`; the bottom sentinel also auto-bumps
    /// when it scrolls into view so reaching the end keeps loading without a tap.
    @ViewBuilder
    private func loadMoreFooter(totalChunks: Int) -> some View {
        if revealedChunkCount < totalChunks {
            let remaining = totalChunks - revealedChunkCount
            let nextBatch = min(Self.lazyRenderBatchChunks, remaining)
            HStack(spacing: PsycheSpacing.lg) {
                Button {
                    revealedChunkCount = min(revealedChunkCount + Self.lazyRenderBatchChunks, totalChunks)
                } label: {
                    PsycheLabel("Load more (\(nextBatch * Self.lazyRenderChunkLines) lines)", icon: .chevronDown, iconSize: PsycheIconMetrics.badge)
                        .font(PsycheTypography.bodySmall.weight(.medium))
                }
                Button {
                    revealedChunkCount = totalChunks
                } label: {
                    Text("Load all")
                        .font(PsycheTypography.bodySmall.weight(.medium))
                }
            }
            .padding(.vertical, PsycheSpacing.md)
            .frame(maxWidth: .infinity)
            // Auto-load when this footer scrolls into view so the user can just
            // keep scrolling to reveal more without tapping.
            .onAppear {
                revealedChunkCount = min(revealedChunkCount + Self.lazyRenderBatchChunks, totalChunks)
            }
        }
    }

    /// Reset / initialize the revealed window for the currently displayed block.
    private func resetRevealWindow(for chunks: [(id: Int, text: String)]) {
        guard revealedForBlockId != block.id else { return }
        revealedForBlockId = block.id
        revealedChunkCount = Self.initialRevealCount(chunks)
    }

    /// Like chunkedLines but caps visible output at ~500 lines during live streaming.
    static func liveChunkedLines(_ text: String, chunkSize: Int = 40, maxLines: Int = 500) -> [(id: Int, text: String)] {
        let sanitized = sanitizeForDisplay(text)
        let allLines = sanitized.split(separator: "\n", omittingEmptySubsequences: false)
        let start = allLines.count > maxLines ? allLines.count - maxLines : 0
        let visibleLines = allLines[start...]
        return stride(from: 0, to: max(visibleLines.count, 1), by: chunkSize).map { i in
            let sliceStart = visibleLines.startIndex + i
            let sliceEnd = min(sliceStart + chunkSize, visibleLines.endIndex)
            return (start + i, visibleLines[sliceStart..<sliceEnd].joined(separator: "\n"))
        }
    }

    /// Splits diff text into chunks with a per-line prefix (e.g. "- " or "+ ") for lazy rendering.
    private static func chunkedDiffLines(_ text: String, prefix: String, chunkSize: Int = 40) -> [(id: Int, text: String)] {
        let sanitized = sanitizeForDisplay(text)
        let allLines = sanitized.components(separatedBy: "\n")
        return stride(from: 0, to: max(allLines.count, 1), by: chunkSize).map { i in
            let end = min(i + chunkSize, allLines.count)
            let chunk = allLines[i..<end].map { prefix + $0 }.joined(separator: "\n")
            return (i, chunk)
        }
    }

    var textContent: some View {
        GeometryReader { geo in
            let cardWidth = geo.size.width - 2 * PsycheSpacing.md
            let cardMinHeight = cardWidth * 3.0 / 4.0
            ScrollViewReader { proxy in
            ScrollView {
                if case .shellTool(let cmd) = block.kind {
                    // Shell: command header + chunked output (cap at 500 lines while streaming)
                    // Strip the `$ cmd\n`
                    // prefix before chunking. `block.content` already opens with
                    // it, and the header below renders it again — so during
                    // streaming the command appeared twice, once as the header
                    // and once as the first output line. `snapshotTextContent`
                    // already stripped it; this path did not.
                    let cmdPrefix = "$ \(cmd)\n"
                    let displayContent = block.content.hasPrefix(cmdPrefix)
                        ? String(block.content.dropFirst(cmdPrefix.count))
                        : block.content
                    let allChunks = isLive
                        ? Self.liveChunkedLines(displayContent.isEmpty ? " " : displayContent)
                        : Self.chunkedLines(displayContent.isEmpty ? " " : displayContent)
                    // In the detail (non-live)
                    // view reveal only an initial window and grow on scroll.
                    let chunks = isLive ? allChunks : Array(allChunks.prefix(max(revealedChunkCount, 1)))
                    VStack(alignment: .leading, spacing: 0) {
                        Text("$ \(cmd)")
                            .font(PsycheTypography.monoCode.weight(.bold))
                            .foregroundColor(PsycheColors.glassButtonGold)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, PsycheSpacing.mdPlus)
                            .padding(.top, PsycheSpacing.mdPlus)

                        ForEach(chunks, id: \.id) { chunk in
                            Text(attributedShellLine(chunk.text))
                                .font(PsycheTypography.monoCode)
                                .foregroundColor(accentColor)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, PsycheSpacing.mdPlus)
                        }

                        if !isLive {
                            loadMoreFooter(totalChunks: allChunks.count)
                        }

                        Color.clear.frame(height: 1).id("end")
                    }
                    .onAppear { if !isLive { resetRevealWindow(for: allChunks) } }
                    .textSelection(.enabled)
                    .padding(.bottom, isLive ? PsycheSpacing.xxl : PsycheSpacing.mdPlus)
                    .frame(maxWidth: .infinity, minHeight: cardMinHeight, alignment: .topLeading)
                    .overlay(alignment: .bottom) {
                        if isLive {
                            HStack(spacing: PsycheSpacing.md) {
                                Text(resourceMonitor.formattedCPU)
                                    .foregroundStyle(PsycheColors.messageHighlight)
                                Text(resourceMonitor.formattedMem())
                                    .foregroundStyle(PsycheColors.messageHighlight)
                            }
                            .font(PsycheTypography.monoMeta.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, PsycheSpacing.xs)
                            .background(PsycheColors.bgSecondary)
                        }
                    }
                    .modifier(InspectorSurface(fill: PsycheColors.bgCanvas))
                    .environment(\.colorScheme, .dark)
                    .padding(.horizontal, PsycheSpacing.md)
                    .padding(.top, PsycheSpacing.md)
                    .padding(.bottom, PsycheSpacing.lg)
                } else {
                    // Non-shell: header + chunked content card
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

                        let allChunks = isLive
                            ? Self.liveChunkedLines(block.content.isEmpty ? " " : block.content)
                            : Self.chunkedLines(block.content.isEmpty ? " " : block.content)
                        // Reveal an initial
                        // window in the detail view; grow on scroll / tap.
                        let chunks = isLive ? allChunks : Array(allChunks.prefix(max(revealedChunkCount, 1)))
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(chunks, id: \.id) { chunk in
                                Text(chunk.text)
                                    .font(PsycheTypography.monoCode)
                                    .foregroundColor(accentColor)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, PsycheSpacing.mdPlus)
                            }
                            if !isLive {
                                loadMoreFooter(totalChunks: allChunks.count)
                            }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .onAppear { if !isLive { resetRevealWindow(for: allChunks) } }
                        .textSelection(.enabled)
                        .padding(.vertical, PsycheSpacing.mdPlus)
                        .frame(maxWidth: .infinity, minHeight: cardMinHeight, alignment: .topLeading)
                        .modifier(InspectorSurface())
                        .padding(.horizontal, PsycheSpacing.md)
                    }
                    .padding(.bottom, PsycheSpacing.lg)
                }
            }
            .onChange(of: block.content.count) { _ in
                if isLive {
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
            // Switching to another tool block
            // (next/prev) re-collapses the lazy window to its initial batch.
            .onChange(of: block.id) { _ in
                guard !isLive else { return }
                let chunks = Self.chunkedLines(block.content.isEmpty ? " " : block.content)
                revealedForBlockId = block.id
                revealedChunkCount = Self.initialRevealCount(chunks)
            }
            }
        }
    }

    var browserContent: some View {
        let blockID = block.id
        let snapshot = browserSnapshot.flatMap { $0.blockID == blockID ? $0.image : nil }
        let file = snapshot == nil ? block.imageFilePath.map { URL(fileURLWithPath: $0) } : nil
        let active = scenePhase == .active && activeSheet == nil
        return ToolFilePreview(url: file, read: ToolPreviewFile.image) { stored in
            browserContent(image: snapshot ?? stored, original: file)
        }
        .task(id: active ? blockID : nil) {
            guard active else { return }
            await refreshBrowserSnapshots(for: blockID)
        }
    }

    private func browserContent(image: UIImage?, original: URL?) -> some View {
        let action: String = {
            if case .browserTool(let a) = block.kind { return a }
            return ""
        }()
        let url: String = resolvedBrowserURL
        let script: String? = browserScriptFromArgs()

        return VStack(spacing: 0) {
            if let img = image {
                ScrollView {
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

                        // Live screenshot — shadowed card. Use scaledToFit +
                        // frame(maxWidth:.infinity) instead of a GeometryReader-
                        // computed explicit frame: the latter could over-propose
                        // the image size during sheet animation on Mac Catalyst /
                        // iPad and let the right edge clip outside the viewport.
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .modifier(InspectorSurface(fill: .clear))
                            .shadow(color: PsycheColors.textPrimary.opacity(0.12), radius: PsycheSpacing.sm, x: 0, y: PsycheSpacing.xxs)
                            .contextMenu {
                                Button {
                                    if let original {
                                        Task { @MainActor in
                                            UIPasteboard.general.image = await loadOriginalImageFile(original) ?? img
                                        }
                                    } else {
                                        UIPasteboard.general.image = img
                                    }
                                } label: {
                                    PsycheLabel("Copy Image", icon: .copy)
                                }
                            }
                            .padding(.horizontal, PsycheSpacing.md)
                    }
                    .padding(.bottom, PsycheSpacing.lg)
                }
            } else {
                VStack(spacing: 0) {
                    // Action + URL capsules pinned to top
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
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // JS script card for execute_js (no screenshot yet)
                    if let script {
                        jsScriptCard(script)
                            .padding(.top, PsycheSpacing.md)
                    }
                    Spacer()
                    VStack(spacing: PsycheSpacing.sm) {
                        PsycheIconView(systemName: "globe", size: PsycheIconMetrics.emptyState)
                            .foregroundStyle(PsycheColors.textTertiary)
                        Text("Loading...")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textTertiary)
                    }
                    Spacer()
                }
            }
        }
    }
}
