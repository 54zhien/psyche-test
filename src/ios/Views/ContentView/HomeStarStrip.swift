import CoreText
import SwiftUI
import UIKit

struct HomeStarStrip: View {
    let items: [HomeChatItem]
    let motion: Namespace.ID
    let model: HomeRosterModel
    let onOpenBot: (BotProfile) -> Void
    let onEditBot: (BotProfile) -> Void
    let onToggleBotPin: (BotProfile) -> Void
    let onDeleteBot: (BotProfile) -> Void
    let onOpenRoom: (String) -> Void
    let onRoomSettings: (BotRoom) -> Void
    let onDeleteRoom: (BotRoom) -> Void
    let onToggleRoomPin: (BotRoom) -> Void
    @State private var page = 0
    @State private var previousIDs: Set<String> = []
    @State private var previousCapacity = 1
    @ScaledMetric(relativeTo: .subheadline) private var labelHeight = PsycheSpacing.xxl

    var body: some View {
        GeometryReader { proxy in
            let gap = HomeDockMetrics.starTileSpacing
            let tileWidth = min(HomeDockMetrics.starTileWidth, max(66, (proxy.size.width - 2 * PsycheSpacing.md - 3 * gap) / 4))
            let capacity = max(1, Int((proxy.size.width - 2 * PsycheSpacing.md + gap) / (tileWidth + gap)))
            let count = (items.count + capacity - 1) / capacity
            let ids = items.map(\.id)
            VStack(spacing: 0) {
                Color.clear
                    .frame(height: HomeTempleScene.headroom)
                    .accessibilityHidden(true)
                if count <= 1 {
                    tiles(items[...], width: tileWidth)
                } else {
                    VStack(spacing: PsycheSpacing.xs) {
                        TabView(selection: $page) {
                            ForEach(0..<count, id: \.self) { index in
                                tiles(items.dropFirst(index * capacity).prefix(capacity), width: tileWidth)
                                    .tag(index)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        HStack(spacing: PsycheSpacing.xsPlus) {
                            ForEach(0..<count, id: \.self) { index in
                                Circle()
                                    .fill(index == page ? PsycheColors.iconPrimary : HomeGold.rule)
                                    .frame(width: 5, height: 5)
                            }
                        }
                        .accessibilityHidden(true)
                    }
                }
            }
            .onAppear {
                previousIDs = Set(ids)
                previousCapacity = capacity
            }
            .onChange(of: capacity) { newCapacity in
                page = min(max(0, count - 1), page * previousCapacity / newCapacity)
                previousCapacity = newCapacity
            }
            .onChange(of: ids) { current in
                if let added = current.firstIndex(where: { !previousIDs.contains($0) }) {
                    page = added / capacity
                } else {
                    page = min(page, max(0, count - 1))
                }
                previousIDs = Set(current)
            }
        }
        .frame(height: HomeTempleScene.headroom + HomeDockMetrics.starAvatarSize + labelHeight + PsycheSpacing.xxl)
    }

    private func tiles(_ items: ArraySlice<HomeChatItem>, width: CGFloat) -> some View {
        HStack(alignment: .top, spacing: HomeDockMetrics.starTileSpacing) {
            ForEach(items) { item in
                switch item {
                case .bot(let bot): botTile(bot, width: width)
                case .room(let room): roomTile(room, width: width)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func botTile(_ bot: BotProfile, width: CGFloat) -> some View {
        let main = bot.isMain || bot.id == BotProfile.defaultMainId
        return HomeStarTile(title: bot.name, width: width, action: { onOpenBot(bot) }) {
            if let state = model.bots[bot.id] {
                HomeRowContent(state: state) { row in
                    HomeBotPortrait(bot: bot, row: row, size: HomeDockMetrics.starAvatarSize)
                        .matchedGeometryEffect(id: HomeChatItem.bot(bot).id, in: motion)
                }
            }
        }
        .accessibilityIdentifier("home.star." + bot.id)
        .contextMenu {
            HomeBotContextMenu(
                bot: bot,
                onEdit: { onEditBot(bot) },
                onTogglePin: main ? nil : { onToggleBotPin(bot) },
                onDelete: main ? nil : { onDeleteBot(bot) }
            )
        }
    }

    private func roomTile(_ room: BotRoom, width: CGFloat) -> some View {
        HomeStarTile(
            title: room.name,
            width: width,
            action: { onOpenRoom(room.id) }
        ) {
            if let state = model.rooms[room.id] {
                HomeRowContent(state: state) { row in
                    HomeRoomAvatarView(room: room, row: row, size: HomeDockMetrics.starAvatarSize, isStarred: true)
                        .matchedGeometryEffect(id: HomeChatItem.room(room).id, in: motion)
                }
            }
        }
        .contextMenu {
            HomeRoomContextMenu(
                room: room,
                onTogglePin: { onToggleRoomPin(room) },
                onSettings: { onRoomSettings(room) },
                onDelete: { onDeleteRoom(room) }
            )
        }
    }
}

// MARK: - Star Tile

private struct HomeStarTile<Avatar: View>: View {
    let title: String
    let width: CGFloat
    let action: () -> Void
    @ViewBuilder let avatar: () -> Avatar

    var body: some View {
        Button(action: action) {
            VStack(spacing: PsycheSpacing.sm) {
                avatar()
                Text(verbatim: title)
                    .font(PsycheTypography.bodyMedium.weight(.medium))
                    .foregroundStyle(HomeGold.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: width)
            }
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
    }
}

/// Include the editable appearance in SwiftUI's inputs so an unchanged ID
/// still invalidates both the cached still image and the live portrait.
private struct HomeMotionAvatar: View {
    let bot: BotProfile
    let status: HomeFilterKind
    let size: CGFloat
    let roomID: String?
    @ObservedObject var work: BotWorkMotion
    var cutoutWidth: CGFloat = 0
    let roomPhase: BloubActivity?

    private var activity: BloubActivity {
        if status == .needsReply { return .notify }
        if let roomPhase { return roomPhase }
        if work.phase != .idle && work.phase != .egg { return work.phase }
        return status.portraitActivity
    }

    var body: some View {
        let phase = activity
        BloubAvatar(name: bot.name, size: size, botID: bot.id,
                    ringColor: cutoutWidth > 0 ? PsycheColors.bgCanvas : nil, ringWidth: cutoutWidth,
                    activity: phase, live: roomID == nil || phase != .idle,
                    shape: bot.flatShape, expression: bot.flatExpression, hex: bot.flatColor,
                    keepsPlayerWhenStill: roomID != nil)
    }
}

struct HomeBotPortrait: View {
    let bot: BotProfile
    let row: HomeBotRowSnapshot
    let size: CGFloat

    var body: some View {
        let status = row.presence.status
        let unread = row.unread
        HomeMotionAvatar(bot: bot, status: status, size: size, roomID: nil, work: row.presence.work,
                         roomPhase: row.roomPhase)
            .overlay(alignment: .topLeading) {
                if unread {
                    Circle().fill(PsycheColors.bgCanvas)
                        .frame(width: size * 0.17 + 5, height: size * 0.17 + 5)
                        .offset(x: size * 0.04, y: size * 0.04)
                        .blendMode(.destinationOut)
                }
            }
            .overlay(alignment: .topTrailing) {
                if status == .scheduled {
                    Circle().fill(PsycheColors.bgCanvas)
                        .frame(width: 12, height: 12)
                        .blendMode(.destinationOut)
                }
            }
            .compositingGroup()
            .overlay(alignment: .topLeading) {
                if unread {
                    Circle().fill(PsycheColors.roomAccent)
                        .frame(width: size * 0.17, height: size * 0.17)
                        .padding(2.5)
                        .offset(x: size * 0.04, y: size * 0.04)
                        .accessibilityLabel(Text("Unread"))
                }
            }
            .overlay(alignment: .topTrailing) {
                if status == .scheduled { HomeBotRunningDot() }
            }
    }
}

struct HomeRoomAvatarView: View {
    let room: BotRoom
    let row: HomeRoomRowSnapshot
    let size: CGFloat
    var isStarred = false

    private var shown: [BotProfile] { Array(row.members.prefix(3)) }

    var body: some View {
        let count = row.members.count
        let side = size * (count == 1 ? 1 : count == 2 ? 0.66 : 0.55)
        ZStack {
            if count == 0 {
                if room.icon.isEmpty {
                    PsycheIconView(.group, size: size * 0.55)
                } else {
                    Text(verbatim: room.icon)
                        .font(isStarred ? PsycheTypography.display : PsycheTypography.headlineSmall)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(width: size, height: size)
                }
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, bot in
                let presence = row.portraits[bot.id]
                let status = presence?.status ?? .idle
                let work = presence?.work ?? .resting
                let phase = row.speakerID == bot.id ? row.speakerPhase ?? .thinking : nil
                let position = offset(i, count: count)
                // Stroke the same pose in points. Only its alpha cuts into the
                // preceding portraits, so the live backdrop shows through.
                if i > 0 {
                    HomeMotionAvatar(bot: bot, status: status, size: side, roomID: room.id, work: work,
                                     cutoutWidth: HomeDockMetrics.avatarRingWidth(for: side), roomPhase: phase)
                        .offset(position)
                        .blendMode(.destinationOut)
                }
                HomeMotionAvatar(bot: bot, status: status, size: side, roomID: room.id, work: work, roomPhase: phase)
                    .offset(position)
            }
            if count > 3 {
                overflow(count: count, side: side, knockout: true).blendMode(.destinationOut)
                overflow(count: count, side: side, knockout: false)
            }
        }
        .frame(width: size, height: size)
        .compositingGroup()
        .accessibilityHidden(true)
    }

    private func overflow(count: Int, side: CGFloat, knockout: Bool) -> some View {
        HomeRoomOverflowLabel(count: count - 3, fontSize: size * 0.27, knockout: knockout, isStarred: isStarred)
            .frame(width: side, height: side)
            .offset(offset(3, count: count))
    }

    private func offset(_ i: Int, count: Int) -> CGSize {
        let d = size * 0.20
        switch count {
        case 1: return .zero
        case 2: return CGSize(width: i == 0 ? -d : d, height: i == 0 ? -d : d)
        case 3 where i == 2: return CGSize(width: 0, height: d)
        default: return CGSize(width: i.isMultiple(of: 2) ? -d : d, height: i < 2 ? -d : d)
        }
    }
}

/// The knockout is wider than the glyphs, leaving a clear gap in the portraits.
private struct HomeRoomOverflowLabel: View {
    let count: Int
    let fontSize: CGFloat
    let knockout: Bool
    let isStarred: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let fill = PsycheUIColors.textSecondary.resolvedColor(with: traits)
        Canvas { context, bounds in
            let text = "+\(count)" as NSString
            if isStarred {
                // Keep the fourth cell centered. Fit the ink before stroking so
                // the knockout and foreground don't drift on multi-digit counts.
                let font = UIFont.systemFont(ofSize: bounds.height, weight: .bold, width: .condensed)
                func line(stroke: CGFloat) -> CTLine {
                    CTLineCreateWithAttributedString(NSAttributedString(
                        string: text as String,
                        attributes: [.font: font, .foregroundColor: knockout ? UIColor.white : fill,
                                     .strokeColor: UIColor.white, .strokeWidth: -stroke]
                    ))
                }
                let foreground = line(stroke: 0)
                let ink = CTLineGetBoundsWithOptions(foreground, .useGlyphPathBounds)
                guard ink.width > 0, ink.height > 0 else { return }
                let fit = min(0.66 * bounds.width / ink.width, 0.54 * bounds.height / ink.height)
                guard fit > 0 else { return }
                // Core Text centers the stroke and takes a percentage of the
                // font size. Match the portrait's outward gap in screen points.
                let gap = HomeDockMetrics.avatarRingWidth(for: bounds.height)
                let glyphs = knockout ? line(stroke: 200 * gap / (font.pointSize * fit)) : foreground
                context.withCGContext { cg in
                    cg.translateBy(x: bounds.width / 2, y: bounds.height / 2)
                    cg.scaleBy(x: fit, y: -fit)
                    cg.textMatrix = .identity
                    cg.textPosition = CGPoint(x: -ink.midX, y: -ink.midY)
                    cg.setLineJoin(.round)
                    CTLineDraw(glyphs, cg)
                }
                return
            }
            let font = UIFont.systemFont(ofSize: fontSize, weight: .bold)
            let size = text.size(withAttributes: [.font: font])
            // NSAttributedString expresses stroke width as a percentage of the font size.
            let stroke: CGFloat = 26
            let scale = min(1, bounds.width / (size.width + fontSize * stroke / 100))
            let origin = CGPoint(x: -size.width / 2, y: -size.height / 2)
            context.withCGContext { cg in
                cg.translateBy(x: bounds.width / 2, y: bounds.height / 2)
                cg.scaleBy(x: scale, y: scale)
                cg.setLineJoin(.round)
                UIGraphicsPushContext(cg)
                defer { UIGraphicsPopContext() }
                if knockout {
                    text.draw(at: origin, withAttributes: [.font: font, .strokeColor: UIColor.white,
                                                            .strokeWidth: -stroke, .foregroundColor: UIColor.white])
                } else {
                    text.draw(at: origin, withAttributes: [.font: font, .foregroundColor: fill])
                }
            }
        }
    }
}
