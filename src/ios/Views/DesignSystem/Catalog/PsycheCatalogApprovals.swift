#if DEBUG || PSYCHE_CATALOG
import SwiftUI

enum CatalogApprovalEntry: String, CaseIterable {
    case inbox = "收件箱", settings = "Bot 设置", thread = "对话"
}

struct CatalogApprovalContent: View {
    let id: UUID
    let entry: CatalogApprovalEntry
    let state: PsycheApprovalState
    var flat = false
    let decide: (UUID, PsycheApprovalAction) -> Void

    var body: some View {
        PsycheApprovalCard(requestID: id, title: Text("将散步行程加入日历？"),
                           summary: Text("湘江落日漫步 · 明天 18:00–19:00 · 仅创建 1 个日程"),
                           state: state, flat: flat, decide: decide) {
            if entry == .thread {
                PsycheCodeBlock(text: "calendar.create\n  title = 湘江落日漫步\n  start = 明天 18:00\n  duration = 60 min",
                                language: "本地请求示例", wraps: true)
            }
        }
    }
}

struct CatalogSharedApproval: View {
    let entry: CatalogApprovalEntry
    var flat = false
    @EnvironmentObject private var session: CatalogSession

    var body: some View {
        CatalogApprovalContent(id: session.data.requestID, entry: entry, state: session.data.receipt,
                               flat: flat, decide: session.decide)
    }
}

/// Independent state matrix. It cannot resolve the shared scenario's request.
struct CatalogApprovals: View {
    @State private var state = PsycheApprovalState.pending
    @State private var entry = CatalogApprovalEntry.inbox
    @State private var id = UUID()

    var body: some View {
        PsycheSection(title: Text("独立样例"), note: Text("切换入口会保留本页决定。只有活跃对话展示完整示例参数，其他入口只接收摘要。")) {
            PsycheSegments(label: Text("请求入口"), options: CatalogApprovalEntry.allCases.map {
                PsycheOption(id: $0, title: Text(verbatim: $0.rawValue))
            }, selection: $entry)
            PsycheControlRow(title: Text("请求状态")) {
                PsycheChoiceMenu(label: Text("请求状态"), options: PsycheApprovalState.allCases.map {
                    PsycheOption(id: $0, title: $0.title)
                }, selection: $state)
            }
        }
        CatalogApprovalContent(id: id, entry: entry, state: state) { request, action in
            guard request == id, state == .pending else { return }
            state = action == .allowOnce ? .approved : .denied
        }
        PsycheActionButton("重新发起示例请求", icon: .restore, emphasis: .secondary) {
            id = UUID()
            state = .pending
        }
        PsycheSection(title: Text("查看联动场景"), note: Text("下面的场景共用另一条请求，决定不会写入系统日历。")) {
            CatalogLink(item: .inbox)
            CatalogLink(item: .preferences)
            CatalogLink(item: .thread)
        }
    }
}

struct CatalogMeeting: View {
    @EnvironmentObject private var session: CatalogSession

    var body: some View {
        if let place = session.data.meeting {
            PsycheNotice(title: Text("已回复小鱼"), message: Text(verbatim: "集合地点 · " + place), tone: .success)
        } else {
            PsycheCard {
                PsycheStatusBadge(title: Text("等你回复"), tone: .info, icon: .chatQuestion)
                Text("明天在哪儿集合？").font(PsycheTypography.titleMedium)
                PsycheActionPair {
                    PsycheActionButton("杜甫江阁", emphasis: .secondary) { session.meet(at: "杜甫江阁") }
                } trailing: {
                    PsycheActionButton("地铁站", emphasis: .secondary) { session.meet(at: "地铁站") }
                }
            }
        }
    }
}

struct CatalogImport: View {
    @EnvironmentObject private var session: CatalogSession
    var body: some View {
        switch session.data.file {
        case .interrupted:
            PsycheNotice(title: Text("导入中断"), message: Text("《长沙散步手记》未导入。可以从上次的位置继续。"),
                         tone: .error, actionTitle: Text("重试导入"), action: session.retryImport)
        case .loading:
            HStack(spacing: PsycheSpacing.md) {
                ProgressView()
                PsycheShimmeringText("正在导入散步手记…")
            }
        case .complete:
            PsycheNotice(title: Text("已导入演示会话"), message: Text("长沙散步手记 · 1 份"), tone: .success)
        }
    }
}

struct CatalogInbox: View {
    @EnvironmentObject private var session: CatalogSession
    @State private var pendingOnly = false

    var body: some View {
        CatalogPage {
            PsycheSegments(label: Text("收件箱范围"), options: [
                PsycheOption(id: false, title: Text("全部")),
                PsycheOption(id: true, title: Text("待处理 \(session.pendingCount)"))
            ], selection: $pendingOnly)
            if pendingOnly && session.pendingCount == 0 {
                PsycheEmptyState(icon: .checkCircle, title: Text("待处理事项已清空"),
                                 message: Text("切回全部，可以查看刚才的决定和其他任务。"),
                                 actionTitle: Text("查看全部"), action: { pendingOnly = false })
            }
            if !pendingOnly || session.data.receipt == .pending {
                PsycheSection(title: Text(verbatim: session.data.profile.name)) {
                    CatalogSharedApproval(entry: .inbox)
                }
            }
            if !pendingOnly || session.data.meeting == nil {
                PsycheSection(title: Text("小鱼")) { CatalogMeeting() }
            }
            if !pendingOnly {
                PsycheSection(title: Text("拾页")) { CatalogImport() }
            }
        }
        .navigationTitle("收件箱").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { CatalogOptionsButton() } }
    }
}
#endif
