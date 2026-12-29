import Foundation
import SwiftUI

// Only the fields read by the real HomeRoster are needed in this target.
// No stores, network capabilities, app defaults, or real conversations.
struct SampleConversation: Identifiable {
    static let defaultMainId = "psyche"

    let id: String
    let name: String
    let faces: [String]
    var preview: String
    var state: HomeFilterKind
    let time: String
    let updatedAt: Date
    var pinnedAt: Date?

    var roleSummary: String { preview }
    var topic: String { preview }
    var isMain: Bool { id == Self.defaultMainId }
    var isRoom: Bool { faces.count > 1 }
    var isPinned: Bool { isMain || pinnedAt != nil }

    init(_ id: String, _ name: String, _ time: String, _ preview: String,
         _ state: HomeFilterKind, _ order: Int, pin: Int = 0, members: [String] = []) {
        self.id = id
        self.name = name
        self.faces = members.isEmpty ? [id] : members
        self.preview = preview
        self.state = state
        self.time = time
        self.updatedAt = Date(timeIntervalSince1970: Double(order))
        self.pinnedAt = pin > 0 ? Date(timeIntervalSince1970: Double(pin)) : nil
    }

    static let initial: [SampleConversation] = [
        .init("psyche", "Psyche", "09:41", "早上好，今天想从哪件事开始？", .idle, 14),
        .init("atlas", "Atlas", "09:35", "周末的徒步路线整理好了。", .idle, 11, pin: 3),
        .init("gaia", "小芽", "昨天", "阳台的薄荷今天该浇水了。", .scheduled, 4, pin: 2),
        .init("callisto", "栗子", "昨天", "晚餐要不要试试南瓜浓汤？", .idle, 5, pin: 1),
        .init("asteria", "小满", "09:40", "等待授权 · 添加日历行程", .needsReply, 13),
        .init("studio", "灵感小组", "09:36", "阿澈正在整理分镜…", .working, 12,
              members: ["iris", "persephone", "nyx"]),
        .init("orpheus", "阿七", "09:21", "把喜欢的几首放在了歌单开头。", .idle, 10),
        .init("iris", "阿澈", "09:08", "正在分析图片…", .working, 9),
        .init("eros", "晚安电台", "昨天", "今晚想听个什么故事？", .idle, 8),
        .init("trip", "旅行搭子", "昨天", "小芽分享了周末的露营清单。", .idle, 7,
              members: ["gaia", "helios"]),
        .init("nephele", "云朵", "周二", "明早八点给你发一份简报。", .scheduled, 6),
        .init("hestia", "炉火", "周一", "文件导入中断，点开查看详情。", .failed, 3),
        .init("thetis", "小鱼", "周日", "周日拍照在哪儿集合？", .needsReply, 2)
    ]

    static let availableFaces = ["hermes", "zeus", "ariadne", "dionysus", "chronos", "poseidon"]
}

typealias BotProfile = SampleConversation
typealias BotRoom = SampleConversation

extension HomeChatItem {
    var sample: SampleConversation {
        switch self {
        case .bot(let value), .room(let value): return value
        }
    }
}

struct HomeStatusSnapshot {
    func matches(bot: BotProfile, filter: HomeFilterKind?) -> Bool {
        filter == nil || filter == bot.state
    }
    func matches(room: BotRoom, filter: HomeFilterKind?) -> Bool {
        filter == nil || filter == room.state
    }
}

struct HomeSampleFont {
    var large: Bool
    func scaledApp(_ size: CGFloat) -> CGFloat { size * (large ? 1.14 : 1) }
}

struct ConversationTimestamp: View {
    let date: String
    var body: some View { Text(verbatim: date) }
}

struct HomeHighlightedText: View {
    let text: String
    let query: String?
    let font: Font
    let highlight: Color
    let baseColor: Color

    // Keep the original ranges. Text concatenation also works without
    // UIKit text attributes and allows the entire line to truncate together.
    private var label: Text {
        guard let query, !query.isEmpty else { return Text(verbatim: text) }
        let hits = SearchKeywords.hitRanges(in: text, terms: SearchKeywords.terms(query))
        var result = Text("")
        var start = text.startIndex
        for hit in hits {
            result = result + Text(verbatim: String(text[start..<hit.lowerBound]))
            result = result + Text(verbatim: String(text[hit])).bold().foregroundColor(highlight)
            start = hit.upperBound
        }
        return result + Text(verbatim: String(text[start...]))
    }

    var body: some View {
        label.font(font).foregroundStyle(baseColor)
    }
}
