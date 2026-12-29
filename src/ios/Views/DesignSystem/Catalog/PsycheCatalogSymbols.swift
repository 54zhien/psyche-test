#if DEBUG || PSYCHE_CATALOG
import SwiftUI

import UIKit

private struct CatalogGlyph: Identifiable {
    let id: String
    let aliases: [String]
    let color: Bool
    let keywords: String
    var shortName: String { String(id.dropFirst(PsycheGlyphCatalog.assetPrefix.count)) }
    var resource: String { color ? id + "_color" : id }

    func matches(_ query: String) -> Bool {
        let index = ([resource, keywords, shortName.replacingOccurrences(of: "_", with: "-")] + aliases).joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            index.localizedCaseInsensitiveContains(String($0))
        }
    }

    static let mono: [Self] = {
        var map: [String: [String]] = [:]
        for (symbol, slug) in PsycheGlyphCatalog.symbolToSlug {
            map[PsycheGlyphCatalog.assetName(forSlug: slug), default: []].append(symbol)
        }
        let keys = Set(map.keys).union(PsycheFileTypeIcon.allCases.map(\.rawValue))
        return keys.sorted().map { entry in
            let names = (map[entry] ?? []).sorted()
            let search = ([entry] + names).joined(separator: " ")
            let chinese = vocabulary.filter { search.contains($0.key) }.map(\.value)
            return Self(id: entry, aliases: names, color: false, keywords: chinese.joined(separator: " "))
        }
    }()

    static let files = PsycheFileTypeIcon.allCases.map { type in
        Self(id: type.rawValue, aliases: [String(describing: type)], color: true,
             keywords: "彩色 文件 " + (vocabulary.filter { type.rawValue.contains($0.key) }.map(\.value).joined(separator: " ")))
    }

    private static let vocabulary = [
        "file": "文件 附件", "doc": "文档 文件", "folder": "文件夹 目录", "trash": "回收站 删除",
        "chat": "聊天 对话 会话", "bubble": "对话 消息", "person": "人 用户 联系人", "bot": "机器人 角色",
        "shield": "许可 安全 授权", "lock": "安全 锁 密码", "key": "钥匙 密钥", "gear": "设置 偏好",
        "settings": "设置 偏好", "slider": "筛选 调节 设置", "photo": "照片 图片 相册", "image": "图片 图像",
        "camera": "相机 拍照", "map": "地图 路线", "pin": "置顶 固定", "star": "星标 收藏",
        "home": "首页 主页", "house": "首页", "magnifying": "搜索 查找", "search": "搜索 查找",
        "arrow": "箭头 方向", "chevron": "箭头 导航 返回", "send": "发送", "mic": "语音 录音 麦克风",
        "play": "播放", "audio": "音频", "video": "视频", "stop": "停止", "speaker": "声音 朗读",
        "eye": "显示 隐藏", "copy": "复制", "square": "方形", "circle": "圆形", "paperclip": "附件",
        "check": "完成 确认 选中", "warning": "警告", "exclamation": "注意 错误", "clock": "时间 计时",
        "calendar": "日历 日期", "pencil": "编辑 修改", "terminal": "终端", "code": "代码 开发",
        "cloud": "云 同步", "plus": "新建 添加", "xmark": "取消 关闭 清除", "close": "关闭 取消",
        "ellipsis": "更多 菜单", "nav": "导航 工具", "link": "链接", "group": "群聊", "zip": "压缩包"
    ]
}

struct CatalogSymbols: View {
    @State private var color = false
    @State private var query = ""
    @State private var chosen: CatalogGlyph?
    @State private var size: CGFloat = 22
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let entries = color ? CatalogGlyph.files : CatalogGlyph.mono
        let visible = entries.filter { $0.matches(query) }
        VStack(alignment: .leading, spacing: PsycheSpacing.md) {
            PsycheSegments(label: Text("图标类型"), options: [
                PsycheOption(id: false, title: Text("单色 \(CatalogGlyph.mono.count)")),
                PsycheOption(id: true, title: Text("文件 \(CatalogGlyph.files.count)"))
            ], selection: $color)
            PsycheSearchField(query: $query, prompt: Text("如“会话”、chat 或 bubble.left"))
            HStack(spacing: PsycheSpacing.md) {
                Text(verbatim: "\(Int(size)) pt").font(PsycheTypography.code)
                Slider(value: $size, in: 14...40, step: 2) { Text("图标尺寸") }
            }
            CatalogFootnote("共 \(visible.count) 枚 · 点图标查看资源名和系统别名。")
        }
        if visible.isEmpty {
            PsycheEmptyState(icon: .search, title: Text("没有匹配的图标"),
                             actionTitle: Text("清除搜索"), action: { query = "" })
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 118 : 74),
                                        spacing: PsycheSpacing.sm)], spacing: PsycheSpacing.lg) {
                ForEach(visible) { glyph in
                    Button { chosen = glyph } label: {
                        VStack(spacing: PsycheSpacing.xs) {
                            PsycheGlyphView(assetName: glyph.resource, size: size, renderingMode: color ? .original : .template)
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .background(PsycheSettingsPalette.recess, in: RoundedRectangle(cornerRadius: PsycheRadius.control))
                            Text(verbatim: glyph.shortName).font(PsycheTypography.bodySmall)
                                .lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(PsychePressableButtonStyle()).foregroundStyle(PsycheColors.iconPrimary)
                    .accessibilityLabel(Text(verbatim: glyph.shortName))
                }
            }
            .sheet(item: $chosen) { glyph in CatalogGlyphDetail(glyph: glyph) }
        }
    }
}

private struct CatalogGlyphDetail: View {
    let glyph: CatalogGlyph
    @State private var copied = false

    var body: some View {
        PsycheFittedSheet(title: "图标详情") {
            HStack(alignment: .bottom, spacing: PsycheSpacing.lg) {
                ForEach([16, 22, 32, 44], id: \.self) { size in
                    VStack(spacing: PsycheSpacing.sm) {
                        PsycheGlyphView(assetName: glyph.resource, size: CGFloat(size),
                                        renderingMode: glyph.color ? .original : .template)
                        Text(verbatim: "\(size)").font(PsycheTypography.bodySmall)
                    }
                }
            }.frame(maxWidth: .infinity)
            Text(verbatim: glyph.resource).font(PsycheTypography.code).textSelection(.enabled)
            if !glyph.color, !glyph.aliases.isEmpty {
                PsycheSection(title: Text("系统别名")) {
                    Text(verbatim: glyph.aliases.joined(separator: "\n")).font(PsycheTypography.code)
                        .textSelection(.enabled)
                }
            }
            PsycheActionButton(copied ? Text("已复制") : Text("复制资源名"), icon: copied ? .check : .copy, emphasis: .secondary) {
                UIPasteboard.general.string = glyph.resource
                copied = true
            }
        }
    }
}
#endif
