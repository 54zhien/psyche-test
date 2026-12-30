import Foundation

enum HomeChatItem: Identifiable, Equatable {
    case bot(BotProfile)
    case room(BotRoom)

    var id: String {
        switch self {
        case .bot(let bot): "bot:" + bot.id
        case .room(let room): "room:" + room.id
        }
    }
}

/// Only keep what is safe to show. The preview can come from a segment other
/// than the active one, and either segment can hide the text.
struct HomeDirectMessage: Equatable {
    let timestamp: Date
    let text: String?
    let hidden: Bool

    init(bot: BotProfile, activeDate: Date?, preview: HomeSessionIndex.DirectPreview?, protected: Set<String>) {
        timestamp = preview?.updatedAt ?? activeDate ?? bot.updatedAt
        hidden = bot.activeSessionId.map(protected.contains) == true
            || preview.map { protected.contains($0.sessionID) } == true
        text = hidden ? nil : preview?.text
    }
}

/// Build both sections in one pass. A search deliberately includes pinned
/// conversations in its ordinary results, with no duplicate star strip.
struct HomeRoster: Equatable {
    private typealias DatedItem = (item: HomeChatItem, date: Date)

    private static func precedes(_ a: DatedItem, _ b: DatedItem, searching: Bool) -> Bool {
        if searching {
            switch (a.item, b.item) {
            case (.bot, .room): return true
            case (.room, .bot): return false
            default: break
            }
        }
        return a.date == b.date ? a.item.id < b.item.id : a.date > b.date
    }

    // A new timestamp can change the label without moving the conversation.
    // Check the existing order before paying for another search and sort.
    func isOrdered(searching: Bool, timestamp: (BotProfile) -> Date) -> Bool {
        var previous: DatedItem?
        for item in rows {
            let date: Date
            switch item {
            case .bot(let bot): date = timestamp(bot)
            case .room(let room): date = room.updatedAt
            }
            if let previous, Self.precedes((item, date), previous, searching: searching) { return false }
            previous = (item, date)
        }
        return true
    }

    static func isStarred(_ bot: BotProfile) -> Bool {
        bot.isMain || bot.id == BotProfile.defaultMainId || bot.isPinned
    }

    static func membershipChanged(from old: HomeFilterKind, to new: HomeFilterKind,
                                  filter: HomeFilterKind?, searching: Bool, starred: Bool) -> Bool {
        guard !searching, !starred, let filter else { return false }
        return (old == filter) != (new == filter)
    }

    let stars: [HomeChatItem]
    let rows: [HomeChatItem]
    var isEmpty: Bool { stars.isEmpty && rows.isEmpty }

    init(bots: [BotProfile], rooms: [BotRoom], snapshot: HomeStatusSnapshot,
         filter: HomeFilterKind?, search: String?, timestamp: (BotProfile) -> Date) {
        let terms = SearchKeywords.terms(search ?? "")
        func matches(_ title: String, _ subtitle: String) -> Bool {
            search == nil || (!terms.isEmpty && (
                SearchKeywords.firstHit(in: title, terms: terms) != nil ||
                SearchKeywords.firstHit(in: subtitle, terms: terms) != nil
            ))
        }

        var pinned: [DatedItem] = []
        var regular: [DatedItem] = []
        for bot in bots where matches(bot.name, bot.roleSummary) {
            if search == nil, Self.isStarred(bot) {
                let main = bot.isMain || bot.id == BotProfile.defaultMainId
                pinned.append((.bot(bot), main ? .distantFuture : bot.pinnedAt ?? .distantPast))
            } else if search != nil || snapshot.matches(bot: bot, filter: filter) {
                regular.append((.bot(bot), timestamp(bot)))
            }
        }
        for room in rooms where matches(room.name, room.topic) {
            if search == nil, let pin = room.pinnedAt {
                pinned.append((.room(room), pin))
            } else if search != nil || snapshot.matches(room: room, filter: filter) {
                regular.append((.room(room), room.updatedAt))
            }
        }
        stars = pinned.sorted { Self.precedes($0, $1, searching: false) }.map { $0.item }
        rows = regular.sorted { Self.precedes($0, $1, searching: search != nil) }.map { $0.item }
    }
}
