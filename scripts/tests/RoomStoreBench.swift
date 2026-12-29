// Built with the production room store and the in-memory test fixture.
import Foundation

@main
enum RoomStoreBench {
    @inline(never)
    static func measure<T>(_ name: String, rows: Int, _ work: () -> T, verify: (T) -> Bool) {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = work()
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        precondition(verify(value), "Incorrect result for \(name)")
        print(name, "\(rows)rows", "verified", elapsed)
    }

    static func main() throws {
        let schema = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        let store = ChatStore(schema: schema)
        let room = BotRoom(name: "Fixture", memberBotIds: ["a", "b"])
        let body = String(repeating: "ASSET 你好，线索和结果确认。OK + test 🐕。", count: 16)
        // Equal timestamps make a missing rowid tie breaker visible across pages.
        var lines: [BotRoomMessage] = []
        for i in 0..<6_000 {
            lines.append(BotRoomMessage(
                id: "r\(i)", roomId: room.id, senderKind: .person,
                senderId: "u", senderName: "User", text: "\(i) " + body,
                mentionedBotIds: i.isMultiple(of: 9) ? ["a", "b"] : [],
                createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(i / 14))
            ))
        }
        measure("room.restore", rows: lines.count) {
            store.restoreRoom(room, messages: lines)
        } verify: { $0 }
        let revision = store.roomSyncRevision(room.id)
        measure("room.repeat", rows: lines.count) {
            store.restoreRoom(room, messages: lines)
        } verify: { $0 && store.roomSyncRevision(room.id) == revision }
        measure("room.recent", rows: 8_000) {
            var count = 0
            for _ in 0..<40 {
                let page = store.listRoomMessages(roomId: room.id, limit: 200)
                precondition(page.first?.id == "r5800" && page.last?.id == "r5999")
                count += page.count
            }
            return count
        } verify: { $0 == 8_000 }
        measure("room.archive", rows: lines.count) {
            store.roomArchive(roomId: room.id)?.messages
        } verify: { messages in
            guard let messages, messages.count == lines.count else { return false }
            return zip(messages, lines).allSatisfy {
                $0.id == $1.id && $0.text == $1.text && $0.mentionedBotIds == $1.mentionedBotIds
            }
        }
        measure("room.page", rows: 5_800) {
            var count = 0
            for i in (1...29).reversed() {
                guard let page = store.roomHistoryPage(roomId: room.id, before: "r\(200 * i)", limit: 200),
                      page.first?.id == "r\(200 * (i - 1))", page.last?.id == "r\(200 * i - 1)" else {
                    preconditionFailure("Incorrect history page \(i)")
                }
                count += page.count
            }
            return count
        } verify: { $0 == 5_800 }

        store.exec("""
            WITH RECURSIVE ns(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM ns WHERE i<12000)
            INSERT INTO bot_room_deliveries (message_id, bot_id, room_id, state, created_at)
            SELECT 'older'||i, 'a', 'other'||(i%100), 'queued', 1 FROM ns
            """)
        measure("room.delivery", rows: 28_800) {
            var count = 0
            for i in 0..<240 {
                count += store.roomDeliveries(roomId: "other\(i % 100)").count
            }
            return count
        } verify: { $0 == 28_800 }
    }
}
