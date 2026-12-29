#if DEBUG || PSYCHE_CATALOG
import SwiftUI

/// Demo-only data. Nothing below reads application preferences, a bot store,
/// device permissions, an actual provider, or a filesystem URL.
enum CatalogModel: String, CaseIterable, Identifiable {
    case standard = "Psyche Pro"
    case swift = "Psyche Air"
    case compact = "Psyche Mini"
    case reasoning = "Psyche Reason"

    var id: Self { self }
    var levels: [ThinkingLevel] {
        switch self {
        case .standard: return [.low, .medium, .high, .xhigh, .max]
        case .reasoning: return [.low, .medium, .high]
        case .swift, .compact: return []
        }
    }
    var description: String {
        switch self {
        case .standard: return "日常规划和长文 · 五档思考"
        case .swift: return "轻量对话 · 可开关思考"
        case .compact: return "简短问答 · 无独立思考选项"
        case .reasoning: return "复杂推理 · 三档思考"
        }
    }
}

struct CatalogModelChoice: Equatable {
    var model: CatalogModel = .standard
    private var choices: [CatalogModel: ThinkingLevel] = [:]
    var airEnabled = false

    var level: ThinkingLevel? {
        get {
            if let saved = choices[model], model.levels.contains(saved) { return saved }
            return model.levels.contains(.medium) ? .medium : model.levels.first
        }
        set {
            guard let newValue, model.levels.contains(newValue) else { return }
            choices[model] = newValue
        }
    }

    var current: String {
        if model == .swift { return airEnabled ? "开启" : "关闭" }
        return level?.displayName ?? ""
    }
}

struct CatalogProfile: Equatable {
    var name = "小满"
    var note = "陪我规划城市散步，记下沿途有意思的地方。"
    var shape = BotAvatarShape.psyche
    var valid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 20 }
}

enum CatalogRoom: String, CaseIterable, Identifiable {
    case walk = "小满", meetup = "小鱼", group = "周末放映室", files = "拾页"
    case digest = "晨间简报", studio = "灵感收集", music = "晚风电台", code = "工坊"

    var id: Self { self }
    var face: BotAvatarShape {
        switch self {
        case .walk: return .psyche
        case .meetup: return .iris
        case .group: return .atlas
        case .files: return .hermes
        case .digest: return .helios
        case .studio: return .ariadne
        case .music: return .orpheus
        case .code: return .poseidon
        }
    }

    var opening: String {
        switch self {
        case .walk: return "傍晚沿湘江走走吧。我把三个停留点串成了一条路线。"
        case .meetup: return "明天在哪儿集合？我在两个地方之间拿不定主意。"
        case .group: return "阿黎：胶片冲好了，周六带过来一起看。"
        case .files: return "《长沙散步手记》导入时中断了。"
        case .digest: return "工作日早上八点，整理当天要看的内容。"
        case .studio: return "刚才记下的那个灵感，我放在了「路上」里。"
        case .music: return "今晚适合听一点慢节奏的器乐。"
        case .code: return "项目清单已整理好，三个小任务等你挑。"
        }
    }
}

struct CatalogMessage: Identifiable, Hashable {
    let id = UUID()
    let date: Date
    let outgoing: Bool
    let text: String
    var attached = false
    var status = false
}

struct CatalogExamples {
    let requestID = UUID()
    var profile = CatalogProfile()
    var model = CatalogModelChoice()
    var pinOrder: [CatalogRoom] = [.group, .studio, .music, .code]
    var unread: [CatalogRoom: Int] = [.group: 3, .studio: 1, .music: 2]
    var previewText = true
    var notifications = true
    var compactList = false
    var receipt = PsycheApprovalState.pending
    var meeting: String?
    enum ImportState { case interrupted, loading, complete }
    var file = ImportState.interrupted
    var drafts: [CatalogRoom: String] = [:]
    var attachments: Set<CatalogRoom> = []
    var responding: Set<CatalogRoom> = []
    var history: [CatalogRoom: [CatalogMessage]] = [:]

    init() {
        let now = Date()
        for (i, room) in CatalogRoom.allCases.enumerated() {
            let date = now.addingTimeInterval(-Double(130 + i * 1120))
            if room == .walk {
                history[room] = [
                    CatalogMessage(date: date.addingTimeInterval(-70), outgoing: true, text: "想在长沙看一次落日，有没有轻松一点的路线？"),
                    CatalogMessage(date: date.addingTimeInterval(-15), outgoing: false, text: room.opening),
                    CatalogMessage(date: date, outgoing: false, text: "全程约 3 公里。想把这次散步加进日历吗？")
                ]
            } else {
                history[room] = [CatalogMessage(date: date, outgoing: false, text: room.opening)]
            }
        }
    }

    func name(_ room: CatalogRoom) -> String { room == .walk ? profile.name : room.rawValue }
    func face(_ room: CatalogRoom) -> BotAvatarShape { room == .walk ? profile.shape : room.face }

    func status(_ room: CatalogRoom) -> PsycheConversationStatus {
        switch room {
        case .walk where receipt == .pending: return .awaitingApproval
        case .meetup where meeting == nil: return .awaitingReply
        case .files where file == .interrupted: return .failed
        case _ where responding.contains(room): return .working
        case .walk where receipt == .resolving: return .working
        case .files where file == .loading: return .working
        case .digest: return .scheduled
        default: return .idle
        }
    }

    func summary(_ room: CatalogRoom) -> String {
        if !previewText { return "消息预览已隐藏" }
        if let draft = drafts[room], !draft.isEmpty { return "草稿 · " + draft }
        guard let last = history[room]?.last else { return room.opening }
        if last.text.isEmpty && last.attached { return "附件 · 湘江路线.txt" }
        return last.text
    }
}

@MainActor final class CatalogSession: ObservableObject {
    @Published var data = CatalogExamples()
    private var responses: [CatalogRoom: Task<Void, Never>] = [:]
    private var receiptTask: Task<Void, Never>?
    private var importTask: Task<Void, Never>?

    var pendingCount: Int {
        (data.receipt == .pending ? 1 : 0) + (data.meeting == nil ? 1 : 0)
    }

    func reset() {
        responses.values.forEach { $0.cancel() }
        responses = [:]
        receiptTask?.cancel()
        importTask?.cancel()
        data = CatalogExamples()
    }

    func pin(_ room: CatalogRoom) {
        if data.pinOrder.contains(room) { data.pinOrder.removeAll { $0 == room } }
        else { data.pinOrder.insert(room, at: 0) }
        PsycheHaptics.play(.selection)
    }

    func decide(_ id: UUID, _ decision: PsycheApprovalAction) {
        guard id == data.requestID, data.receipt == .pending else { return }
        data.receipt = .resolving
        receiptTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 450_000_000) } catch { return }
            guard let self, self.data.requestID == id, self.data.receipt == .resolving else { return }
            self.data.receipt = decision == .allowOnce ? .approved : .denied
            PsycheHaptics.play(.snap)
        }
    }

    func meet(at place: String) {
        guard data.meeting == nil else { return }
        data.meeting = place
        data.history[.meetup, default: []].append(CatalogMessage(date: Date(), outgoing: true, text: "在\(place)集合吧。"))
        PsycheHaptics.play(.send)
    }

    func retryImport() {
        guard data.file == .interrupted else { return }
        data.file = .loading
        importTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 1_300_000_000) } catch { return }
            guard let self, self.data.file == .loading else { return }
            self.data.file = .complete
            self.data.history[.files, default: []].append(CatalogMessage(date: Date(), outgoing: false, text: "散步手记已导入演示会话。"))
            PsycheHaptics.play(.success)
        }
    }

    func send(in room: CatalogRoom) {
        let draft = data.drafts[room, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        let attached = data.attachments.contains(room)
        guard !data.responding.contains(room), attached || !draft.isEmpty else { return }
        data.history[room, default: []].append(CatalogMessage(date: Date(), outgoing: true, text: draft, attached: attached))
        data.drafts[room] = ""
        data.attachments.remove(room)
        data.responding.insert(room)
        PsycheHaptics.play(.send)
        responses[room] = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 1_900_000_000) } catch { return }
            guard let self, self.data.responding.contains(room) else { return }
            let reply = attached ? "演示附件已收到。这份路线只保留在当前示例里。" :
                "收到，这是一条本地演示回复。你可以继续输入，也可以回到首页看会话摘要。"
            self.data.history[room, default: []].append(CatalogMessage(date: Date(), outgoing: false, text: reply))
            self.data.responding.remove(room)
            self.responses[room] = nil
            PsycheHaptics.play(.reply)
        }
    }

    func stop(in room: CatalogRoom) {
        guard data.responding.contains(room) else { return }
        responses.removeValue(forKey: room)?.cancel()
        data.responding.remove(room)
        data.history[room, default: []].append(CatalogMessage(date: Date(), outgoing: false, text: "已停止回复", status: true))
        PsycheHaptics.play(.stop)
    }
}
#endif
