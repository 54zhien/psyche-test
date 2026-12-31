//  Renders pending drafts and the saved attachments on a `BotRoomMessage`:
//  image/video thumbnails (downsampled off the main actor, cached in
//  NativeMediaImageCache), a play/duration badge for videos, and file rows with
//  a type icon, truncated name and size. Tapping any tile opens the shared
//  `AttachmentPreviewSheet` (QuickLook) over the message's attachment files.

import SwiftUI
import UIKit

/// A pending tile reads the draft directly while its original is being copied.
/// Only saved paths go through the room store or into persistent messages.
struct RoomAttachmentItem: Equatable, Identifiable {
    private enum Source: Equatable {
        case draft(URL)
        case saved(String)
    }

    let id: String
    let kind: BotRoomAttachmentKind
    let fileName: String
    let fileSize: Int64
    let duration: Double?
    private let source: Source

    init(_ attachment: BotRoomAttachment) {
        id = attachment.id
        kind = attachment.kind
        fileName = attachment.fileName
        fileSize = attachment.fileSize
        duration = attachment.duration
        source = .saved(attachment.relativePath)
    }

    init(_ draft: InputAttachment) {
        id = draft.id.uuidString
        kind = RoomDraftAttachmentImporter.roomKind(for: draft.kind)
        fileName = draft.fileName
        fileSize = 0
        duration = nil
        source = .draft(draft.cacheURL)
    }

    var url: URL {
        switch source {
        case .draft(let url): url
        case .saved(let path): BotRoomAttachmentStorage.fileURL(relativePath: path)
        }
    }
}

struct RoomMessageAttachmentsView: View {
    let attachments: [RoomAttachmentItem]
    var alignment: HorizontalAlignment = .trailing
    var messageID: String?

    @State private var previewContext: RoomAttachmentPreviewContext?

    private static let maxVisibleMediaTiles = 4
    private static let singleTileSize: CGFloat = 196
    private static let gridTileSize: CGFloat = 108
    private static let gridSpacing: CGFloat = PsycheSpacing.xsPlus

    private var mediaItems: [RoomAttachmentItem] {
        attachments.filter { $0.kind == .image || $0.kind == .video }
    }

    private var fileItems: [RoomAttachmentItem] {
        attachments.filter { $0.kind == .file }
    }

    private var visibleMedia: [RoomAttachmentItem] {
        Array(mediaItems.prefix(Self.maxVisibleMediaTiles))
    }

    private var hiddenMediaCount: Int {
        max(0, mediaItems.count - Self.maxVisibleMediaTiles)
    }

    private var mediaRows: [[RoomAttachmentItem]] {
        stride(from: 0, to: visibleMedia.count, by: 2).map { start in
            Array(visibleMedia[start..<min(start + 2, visibleMedia.count)])
        }
    }

    var body: some View {
        VStack(alignment: alignment, spacing: Self.gridSpacing) {
            if !mediaItems.isEmpty {
                mediaGrid
            }
            if !fileItems.isEmpty {
                VStack(alignment: alignment, spacing: Self.gridSpacing) {
                    ForEach(fileItems) { attachment in
                        Button {
                            openPreview(attachment)
                        } label: {
                            RoomAttachmentFileRow(attachment: attachment)
                        }
                        .buttonStyle(PsychePressableButtonStyle())
                        .sendDestination(messageID, part: .file(index(of: attachment)))
                        .accessibilityLabel(Text("Preview attachment: \(displayName(for: attachment))"))
                    }
                }
            }
        }
        .sheet(item: $previewContext) { context in
            AttachmentPreviewSheet(
                attachments: context.attachments,
                initialID: context.initialID,
                onDone: { previewContext = nil }
            )
        }
    }

    private func index(of attachment: RoomAttachmentItem) -> Int {
        attachments.firstIndex { $0.id == attachment.id } ?? -1
    }

    // MARK: - Media Grid

    @ViewBuilder
    private var mediaGrid: some View {
        if visibleMedia.count == 1, let only = visibleMedia.first {
            mediaTile(only, size: Self.singleTileSize, hiddenCount: hiddenMediaCount)
        } else {
            VStack(alignment: alignment, spacing: Self.gridSpacing) {
                ForEach(Array(mediaRows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: Self.gridSpacing) {
                        ForEach(row) { attachment in
                            let isLastVisible = attachment.id == visibleMedia.last?.id
                            mediaTile(
                                attachment,
                                size: Self.gridTileSize,
                                hiddenCount: isLastVisible ? hiddenMediaCount : 0
                            )
                        }
                    }
                }
            }
        }
    }

    private func mediaTile(
        _ attachment: RoomAttachmentItem,
        size: CGFloat,
        hiddenCount: Int
    ) -> some View {
        let corner = RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
        return Button {
            openPreview(attachment)
        } label: {
            ZStack {
                // Persistence preserves attachment order and the message ID. Keep
                // the pixels warm when the temporary URL hands off to the saved file.
                let key = messageID.map { "\($0):\(index(of: attachment))" } ?? attachment.id
                AttachmentMediaTile(fingerprint: "room:\(key)", side: size,
                                    video: attachment.kind == .video, radius: PsycheRadius.control,
                                    showsPlay: false) {
                    attachment.url
                }
                .id(attachment.id)
                if attachment.kind == .video {
                    videoBadge(for: attachment)
                }
                if hiddenCount > 0 {
                    ZStack {
                        PsycheColors.bgScrim
                        Text(verbatim: "+\(hiddenCount)")
                            .font(PsycheTypography.titleMedium)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .padding(.horizontal, PsycheSpacing.smPlus)
                            .padding(.vertical, PsycheSpacing.xs)
                            .background(PsycheColors.bgElevatedPrimary, in: Capsule())
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(corner)
            .contentShape(corner)
            .overlay {
                corner
                    .strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(PsychePressableButtonStyle())
        .sendDestination(messageID, part: .file(index(of: attachment)), cornerRadius: PsycheRadius.control)
        .accessibilityLabel(Text("Preview attachment: \(displayName(for: attachment))"))
    }

    private func videoBadge(for attachment: RoomAttachmentItem) -> some View {
        VStack {
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: PsycheSpacing.xs) {
                PsycheIconView(.play, size: PsycheIconMetrics.badge)
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color(uiColor: PsycheUIColors.mediaBadgeScrim)))
                Spacer(minLength: 0)
                if let duration = attachment.duration, duration > 0, duration.isFinite {
                    Text(verbatim: MediaDurationFormatter.string(from: duration))
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(.white)
                        .padding(.horizontal, PsycheSpacing.xsPlus)
                        .padding(.vertical, PsycheSpacing.xxs)
                        .background(Capsule().fill(Color(uiColor: PsycheUIColors.mediaBadgeScrim)))
                }
            }
            .padding(PsycheSpacing.xsPlus)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Preview

    private func displayName(for attachment: RoomAttachmentItem) -> String {
        let trimmed = attachment.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? AppLocalized("File") : trimmed
    }

    private func inputKind(for kind: BotRoomAttachmentKind) -> InputAttachment.Kind {
        switch kind {
        case .image: return .image
        case .video: return .video
        case .file: return .document
        }
    }

    private func openPreview(_ attachment: RoomAttachmentItem) {
        var inputs: [InputAttachment] = []
        var tappedID: UUID?
        for item in attachments {
            let url = item.url
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let previewID = UUID(uuidString: item.id) ?? UUID()
            inputs.append(InputAttachment(
                id: previewID,
                fileName: displayName(for: item),
                cacheURL: url,
                kind: inputKind(for: item.kind),
                loadState: .ready
            ))
            if item.id == attachment.id {
                tappedID = previewID
            }
        }
        guard let tappedID, !inputs.isEmpty else { return }
        previewContext = RoomAttachmentPreviewContext(attachments: inputs, initialID: tappedID)
    }
}

private struct RoomAttachmentPreviewContext: Identifiable {
    let id = UUID()
    let attachments: [InputAttachment]
    let initialID: UUID
}

// MARK: - File Row

private struct RoomAttachmentFileRow: View {
    let attachment: RoomAttachmentItem

    private var displayName: String {
        let trimmed = attachment.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? AppLocalized("File") : trimmed
    }

    private var byteCountText: String? {
        guard attachment.fileSize > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: attachment.fileSize, countStyle: .file)
    }

    var body: some View {
        HStack(alignment: .center, spacing: PsycheSpacing.sm) {
            PsycheFileTypeIconView(fileName: attachment.fileName)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(verbatim: displayName)
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                if let byteCountText {
                    Text(verbatim: byteCountText)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, PsycheSpacing.smPlus)
        .padding(.vertical, PsycheSpacing.sm)
        .frame(maxWidth: 232, alignment: .leading)
        .background(
            PsycheColors.bgRecess,
            in: RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
                .strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
        }
    }
}
