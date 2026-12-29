#if DEBUG || PSYCHE_CATALOG
import SwiftUI

struct CatalogBadges: View {
    @State private var count = 3
    private let examples = ["空闲 · 不展示额外标记", "正在整理路线", "需要一次性许可", "需要选择集合地点", "周一早上八点", "文件导入中断"]

    var body: some View {
        PsycheSection(title: Text("会话状态"), note: Text("用户有没有读过，与任务是否需要处理是两件事。空闲时不显示徽标。")) {
            ForEach(Array(PsycheConversationStatus.allCases.enumerated()), id: \.offset) { i, state in
                if state == .idle { CatalogFootnote(examples[i]) }
                else {
                    PsycheControlRow(title: Text(verbatim: examples[i])) { state.badge }
                }
            }
        }
        PsycheSection(title: Text("未读数"), note: Text("数量为零时隐藏，超过 99 时显示 99+，读屏保留完整数量。")) {
            HStack { Text("\(count) 条未读"); Spacer(); PsycheUnreadCount(count: count) }
            Stepper("调整数量", value: $count, in: 0...150)
            PsycheActionPair {
                PsycheActionButton("标为已读", emphasis: .secondary) { count = 0 }
            } trailing: {
                PsycheActionButton("查看 128 条", emphasis: .secondary) { count = 128 }
            }
        }
    }
}

struct CatalogLoading: View {
    enum Example: String, CaseIterable {
        case waiting = "加载", empty = "空白", error = "失败", done = "完成"
        var phase: PsycheLoadPhase {
            switch self {
            case .waiting: return .loading
            case .empty: return .empty
            case .error: return .failure(Text("文件导入中断。原文件还在，可以继续导入。"))
            case .done: return .ready
            }
        }
    }

    @State private var phase: Example = .error
    @State private var retryID: UUID?
    @State private var progress = 0.62

    var body: some View {
        PsycheSection(title: Text("首次读取")) {
            PsycheSegments(label: Text("读取状态"), options: Example.allCases.map {
                PsycheOption(id: $0, title: Text(verbatim: $0.rawValue))
            }, selection: Binding(get: { phase }, set: { retryID = nil; phase = $0 }))
            PsycheLoadable(phase: phase.phase, empty: PsycheEmptyState(
                icon: .folder, title: Text("还没有路线"), message: Text("导入一份路线文件，它会显示在这里。"),
                actionTitle: Text("导入示例"), action: retry), retry: retry) {
                PsycheFileRow(name: "湘江路线.txt", detail: Text("导入完成 · 3 个停留点"))
            }
            if retryID != nil {
                PsycheActionButton("停止导入", emphasis: .plain) { retryID = nil; phase = .error }
            }
        }
        .task(id: retryID) {
            guard retryID != nil else { return }
            do { try await Task.sleep(nanoseconds: 1_600_000_000) } catch { return }
            phase = .done
            retryID = nil
        }
        PsycheSection(title: Text("进度反馈"), note: Text("进度未知时陈述当前步骤，能够准确度量时再显示百分比。")) {
            PsycheShimmeringText("正在整理沿途照片…")
            PsycheProgressBar(progress: progress)
            Slider(value: $progress, in: 0...1, step: 0.01) { Text("进度") }
            Text(progress.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
        }
    }

    private func retry() { phase = .waiting; retryID = UUID() }
}

struct CatalogNotices: View {
    @State private var offline = true
    @State private var reminder = true
    @Binding var toast: PsycheTransientNotice?

    var body: some View {
        PsycheSection(title: Text("留在原处")) {
            if reminder {
                PsycheNotice(title: Text("这里使用示例数据"), tone: .info, dismiss: { reminder = false })
            }
            if offline {
                PsycheNotice(title: Text("草稿还没有同步"), message: Text("内容已保留在本机。恢复连接后可以继续。"),
                             tone: .warning, actionTitle: Text("重新同步"), action: { offline = false })
            } else {
                PsycheNotice(title: Text("示例草稿已同步"), tone: .success)
            }
            PsycheNotice(title: Text("这张图片打不开"), message: Text("请重新选择一张 JPEG 或 PNG 图片。"), tone: .error)
            if !reminder || !offline {
                PsycheActionButton("重置提示", emphasis: .plain) { offline = true; reminder = true }
            }
        }
        PsycheSection(title: Text("短暂出现"), note: Text("连续触发时只保留最新一条。短提示消失后，不应丢失重要信息。")) {
            PsycheActionButton("复制示例名称", icon: .copy, emphasis: .secondary) {
                UIPasteboard.general.string = "湘江落日漫步"
                toast = PsycheTransientNotice("名称已复制")
            }
        }
    }
}

struct CatalogConfirmation: View {
    @State private var available = true
    @State private var choosing = false
    @State private var permanent = false
    @State private var purged = false

    var body: some View {
        PsycheSection(title: Text("可以恢复"), note: Text("移入最近删除后仍能恢复，保留撤销入口。")) {
            if available {
                PsycheFileRow(name: "湘江散步草稿.txt", detail: Text("本地示例"), remove: { choosing = true })
                    .confirmationDialog("移到最近删除？", isPresented: $choosing, titleVisibility: .visible) {
                        Button("移到最近删除", role: .destructive) { available = false }
                        Button("取消", role: .cancel) {}
                    }
            } else if purged {
                PsycheEmptyState(icon: .trash, title: Text("最近删除已清空"),
                                 actionTitle: Text("重新生成示例"), action: { purged = false; available = true })
            } else {
                PsycheNotice(title: Text("草稿已移到最近删除"), actionTitle: Text("撤销"), action: { available = true })
            }
        }
        PsycheSection(title: Text("永久移除"), note: Text("先将上方草稿移入最近删除。此处的确认只改变演示数据。")) {
            PsycheActionButton("清空最近删除", icon: .trash, emphasis: .destructive) { permanent = true }
                .disabled(available || purged)
                .alert("永久删除这份草稿？", isPresented: $permanent) {
                    Button("永久删除", role: .destructive) { purged = true }
                    Button("取消", role: .cancel) {}
                } message: { Text("清空后无法撤销。") }
        }
    }
}
#endif
