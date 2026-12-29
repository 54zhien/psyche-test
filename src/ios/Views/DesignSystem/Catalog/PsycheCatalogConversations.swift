#if DEBUG || PSYCHE_CATALOG
import SwiftUI

import UIKit

struct CatalogRoomPortrait: View {
    let room: CatalogRoom
    let profile: CatalogProfile
    let size: CGFloat
    var moving = false

    var body: some View {
        if room == .group {
            PsychePortraitGroup(faces: [.atlas, .iris, .nyx, .helios], size: size)
        } else {
            PsychePortrait(shape: room == .walk ? profile.shape : room.face, size: size,
                           activity: moving ? .thinking : .idle, animated: moving)
        }
    }
}

struct CatalogRows: View {
    @State private var room = CatalogRoom.walk
    @State private var read = false

    var body: some View {
        PsycheSection(title: Text("置顶会话")) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: HomeDockMetrics.starTileSpacing) {
                    ForEach(CatalogRoom.allCases.prefix(5)) { row in
                        Button { room = row } label: {
                            PsychePinnedConversation(name: Text(verbatim: row.rawValue), unread: row == .group && !read ? 3 : 0) {
                                CatalogRoomPortrait(room: row, profile: CatalogProfile(), size: HomeDockMetrics.starAvatarSize)
                            }
                        }
                        .buttonStyle(PsychePressableButtonStyle()).accessibilityAddTraits(room == row ? .isSelected : [])
                    }
                }.padding(.vertical, PsycheSpacing.sm)
            }
            CatalogFootnote("当前选择 · \(room.rawValue)")
        }
        PsycheSection(title: Text("会话列表"), spacing: PsycheSpacing.xs) {
            Toggle("将群聊标为已读", isOn: $read).tint(.green)
            ForEach([CatalogRoom.walk, .group, .meetup, .files]) { row in
                PsycheConversationRow(title: Text(verbatim: row.rawValue), summary: Text(verbatim: row.opening),
                                      date: .now, status: status(row), unread: row == .group && !read ? 3 : 0) {
                    CatalogRoomPortrait(room: row, profile: CatalogProfile(), size: HomeDockMetrics.rowAvatarSize)
                }
            }
        }
        CatalogLink(item: .home)
    }

    private func status(_ room: CatalogRoom) -> PsycheConversationStatus {
        switch room {
        case .walk: return .awaitingApproval
        case .meetup: return .awaitingReply
        case .files: return .failed
        default: return .idle
        }
    }
}

/// The same grouping calculation is used in the component demo and the scene.
/// A status or inserted card breaks the contiguous sender group.
struct CatalogTranscript: View {
    let messages: [CatalogMessage]
    let sender: String
    let face: BotAvatarShape

    private func grouping() -> BubbleGroups<CatalogMessage> {
        BubbleGroups(items: messages, time: { row in row.status ? nil : (row.date, !row.outgoing) },
                     sender: { row -> Bool? in row.status || row.attached ? nil : row.outgoing })
    }

    var body: some View {
        let groups = grouping()
        VStack(spacing: 0) {
            ForEach(messages) { message in
                let neighbors = groups.neighbors[message] ?? BubbleNeighbors()
                if message.status {
                    Text(verbatim: message.text).font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .padding(.vertical, PsycheSpacing.md).frame(maxWidth: .infinity)
                } else {
                    if message.attached {
                        PsycheCard(surface: .inset, padding: PsycheSpacing.md) {
                            PsycheFileRow(name: "湘江路线.txt", detail: Text("演示附件"))
                        }
                        .padding(.leading, UserMessageBubbleMetrics.leading).padding(.top, PsycheSpacing.md)
                    }
                    if !message.text.isEmpty {
                        PsycheMessageBubble(side: message.outgoing ? .outgoing : .incoming,
                                            message: Text(verbatim: message.text),
                                            sender: message.outgoing ? nil : sender, neighbors: neighbors) {
                            PsychePortrait(shape: face, size: BotBubbleMetrics.avatarSize)
                        }
                    }
                }
            }
        }
    }
}

struct CatalogBubbles: View {
    @State private var interval = 2
    @State private var longText = false
    @State private var anchor = Date()
    private var messages: [CatalogMessage] {
        let first = anchor.addingTimeInterval(-Double(interval * 60) - 80)
        return [
            CatalogMessage(date: first, outgoing: false, text: "沿湘江往北走。"),
            CatalogMessage(date: anchor.addingTimeInterval(-80), outgoing: false,
                           text: longText ? "路过杜甫江阁时，可以沿着亲水步道走到桥下。江面反光比较亮，等太阳落到对岸楼顶附近，再顺着堤岸慢慢往前走。" : "到桥下停一会儿。"),
            CatalogMessage(date: anchor.addingTimeInterval(-12), outgoing: true, text: "好。"),
            CatalogMessage(date: anchor, outgoing: true, text: "那就六点出发。")
        ]
    }

    var body: some View {
        PsycheSection(title: Text("连续消息"), note: Text("同一发送者相隔超过五分钟，时间、圆角与头像同时重新分组。")) {
            Stepper("前两条间隔 \(interval) 分钟", value: $interval, in: 1...10)
            Toggle("较长的回复", isOn: $longText).tint(.green)
        }
        CatalogTranscript(messages: messages, sender: "小满", face: .psyche)
        CatalogLink(item: .thread)
    }
}

struct CatalogComposerDemo: View {
    @State private var draft = "想在长沙看一次落日"
    @State private var sent = ""
    @State private var attachment = false
    @State private var generating = false
    @State private var status = "输入一行文字，或添加示例附件。"

    var body: some View {
        PsycheSection(title: Text("试发一条消息")) {
            if !sent.isEmpty {
                PsycheMessageBubble(side: .outgoing, message: Text(verbatim: sent)) { EmptyView() }
            }
            if attachment { PsycheFileRow(name: "湘江路线.txt", detail: Text("待发送"), remove: { attachment = false }) }
            PsycheComposer(draft: $draft, prompt: Text("输入消息"), hasAttachment: attachment,
                           add: { attachment = true }, stop: generating ? stop : nil, send: send)
            CatalogFootnote(status)
        }
        .task(id: generating) {
            guard generating else { return }
            do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
            generating = false
            status = "示例回复完成，下一条草稿会保留。"
        }
        PsycheActionPair {
            PsycheActionButton("多行草稿", emphasis: .secondary) { draft = "傍晚去江边。\n帮我选三个停留点。\n最后一站想看夜景。" }
        } trailing: {
            PsycheActionButton("清空草稿", emphasis: .plain) { draft = ""; attachment = false }
        }
        CatalogLink(item: .thread)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !generating, attachment || !text.isEmpty else { return }
        sent = [text, attachment ? "［湘江路线.txt］" : ""].filter { !$0.isEmpty }.joined(separator: "\n")
        status = "本地演示回复中，可以点停止。"
        draft = ""; attachment = false; generating = true
        PsycheHaptics.play(.send)
    }

    private func stop() {
        generating = false
        status = "已停止回复，已发送的消息仍然保留。"
        PsycheHaptics.play(.stop)
    }
}

struct CatalogTools: View {
    @State private var expanded = true
    @State private var running = false
    @State private var copied = false
    @State private var wrap = true
    private let output = """
    {
      "title": "湘江落日漫步",
      "stops": ["杜甫江阁", "湘江步道", "橘子洲大桥"],
      "distanceKm": 3.0
    }
    """

    var body: some View {
        Toggle("按容器宽度换行", isOn: $wrap).tint(.green)
        PsycheToolCard(title: Text("整理路线"), summary: running ? Text("正在读取停留点…") : Text("已生成 3 个停留点"),
                       expanded: $expanded, icon: .map, tone: running ? .info : .success) {
            if running {
                PsycheSkeletonView()
                PsycheSkeletonView(height: 12)
            } else {
                PsycheCodeBlock(text: output, language: "JSON", copy: {
                    UIPasteboard.general.string = output
                    copied = true
                }, wraps: wrap)
                if copied { CatalogFootnote("已复制示例 JSON。") }
            }
        }
        PsycheActionButton("重新整理", icon: .refresh, emphasis: .secondary, busy: running) {
            expanded = true; running = true; copied = false
        }
        .task(id: running) {
            guard running else { return }
            do { try await Task.sleep(nanoseconds: 1_400_000_000) } catch { return }
            running = false
        }
    }
}
#endif
