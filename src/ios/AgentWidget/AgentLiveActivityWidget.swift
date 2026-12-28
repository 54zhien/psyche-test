import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

@available(iOSApplicationExtension 16.2, *)
struct AgentLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            AgentLockScreenView(attributes: context.attributes, state: context.state, activityID: context.activityID)
                .widgetURL(activityURL(for: context.state))
                .activityBackgroundTint(Color(uiColor: .secondarySystemBackground).opacity(0.94))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ActivityIdentity(state: context.state, avatarSize: 26)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 8) {
                        ActivityCount(state: context.state)
                        if context.state.isAudioLoaded {
                            AudioTogglePill(isPlaying: context.state.isAudioPlaying)
                        }
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        if context.state.sessions.isEmpty {
                            ActivityAudioLine(state: context.state)
                        } else {
                            ForEach(Array(context.state.sessions.prefix(2)), id: \.sessionId) { session in
                                ActivityTaskRow(session: session, state: context.state,
                                                fallbackStart: context.attributes.startDate,
                                                detailLines: context.state.sessions.count == 1 ? 2 : 1)
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                }
            } compactLeading: {
                ActivityAvatar(state: context.state, size: 22)
            } compactTrailing: {
                ActivityCompactTrailing(state: context.state, fallbackStart: context.attributes.startDate)
            } minimal: {
                ActivityAvatar(state: context.state, size: 22)
            }
            .widgetURL(activityURL(for: context.state))
        }
    }
}

/// The supplied PNG is already a small, transparent portrait. Keep its
/// silhouette against the system surface, including in the minimal island.
@available(iOSApplicationExtension 16.2, *)
private struct ActivityAvatar: View {
    let state: AgentActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        Group {
            if !state.privacyMode, let data = state.botAvatarPNG, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                WidgetPsycheIconView(systemName: "sparkles", size: size)
                    .foregroundStyle(.primary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

@available(iOSApplicationExtension 16.2, *)
private struct ActivityIdentity: View {
    let state: AgentActivityAttributes.ContentState
    let avatarSize: CGFloat

    var body: some View {
        HStack(spacing: 7) {
            ActivityAvatar(state: state, size: avatarSize)
            Text(verbatim: identityName(state))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
    }
}

@available(iOSApplicationExtension 16.2, *)
private func identityName(_ state: AgentActivityAttributes.ContentState) -> String {
    if !state.privacyMode, let name = state.botName, !name.isEmpty { return name }
    return state.soulName.isEmpty ? "Psyche" : state.soulName
}

@available(iOSApplicationExtension 16.2, *)
private func activityURL(for state: AgentActivityAttributes.ContentState) -> URL? {
    guard let session = state.sessions.first else { return nil }
    return sessionURL(session, privateMode: state.privacyMode || session.isRedacted == true)
}

@available(iOSApplicationExtension 16.2, *)
private struct ActivityCount: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        if state.allCompleted {
            let count = state.totalSessionCount ?? state.sessions.count
            if count > 1 {
                Text(doneSummary(count)).foregroundStyle(.secondary)
            } else {
                Text("Completed").foregroundStyle(.secondary)
            }
        } else if state.sessions.isEmpty, state.isAudioLoaded {
            Text("Audio").foregroundStyle(.secondary)
        } else {
            Text(taskCount(state.activeSessionCount))
                .foregroundStyle(.secondary)
        }
    }
}

@available(iOSApplicationExtension 16.2, *)
private func taskCount(_ count: Int) -> String {
    if count == 1 {
        return String(localized: "live_activity.tasks.one", defaultValue: "1 task",
                      comment: "One task in the Live Activity")
    }
    return String(localized: "live_activity.tasks.count", defaultValue: "\(count) tasks",
                  comment: "Number of tasks in the Live Activity")
}

@available(iOSApplicationExtension 16.2, *)
private struct ActivityCompactTrailing: View {
    let state: AgentActivityAttributes.ContentState
    let fallbackStart: Date

    var body: some View {
        Group {
            if state.allCompleted {
                Text("Completed")
                    .font(.caption.weight(.medium))
                    .minimumScaleFactor(0.68)
                    .frame(maxWidth: 58)
            } else if state.activeSessionCount > 1 {
                Text(verbatim: "\(state.activeSessionCount)")
                    .font(.callout.weight(.semibold).monospacedDigit())
            } else if let session = state.sessions.first(where: { !$0.isCompleted }) {
                ActivityTaskClock(session: session, fallbackStart: fallbackStart)
            } else if state.isAudioLoaded {
                Image(systemName: state.isAudioPlaying ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.caption)
            }
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

@available(iOSApplicationExtension 16.2, *)
private struct ActivityTaskRow: View {
    let session: LiveSessionSnapshot
    let state: AgentActivityAttributes.ContentState
    let fallbackStart: Date
    let detailLines: Int

    private var isPrivate: Bool { state.privacyMode || session.isRedacted == true }
    private var needsTitle: Bool {
        isPrivate || state.sessions.count > 1 || session.title != state.botName || session.isScheduledWait
    }

    private var row: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if needsTitle {
                    if isPrivate {
                        Text("Agent Task")
                    } else {
                        Text(verbatim: session.title)
                    }
                    if !isPrivate, let counter = session.runCounter, !counter.isEmpty {
                        Text(verbatim: counter)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                } else if !session.isCompleted {
                    status
                }
                if !isPrivate && !session.isCompleted {
                    Spacer(minLength: 2)
                    ActivityTaskClock(session: session, fallbackStart: fallbackStart)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)

            if detailLines > 0 {
                if session.isCompleted {
                    if !isPrivate, !session.lastMessage.isEmpty {
                        Text(verbatim: session.lastMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(detailLines)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .privacySensitive()
                    }
                } else {
                    if needsTitle {
                        HStack(spacing: 5) {
                            status
                            if !isPrivate, !session.isScheduledWait, session.loopIteration > 0 {
                                Text("Loop \(session.loopIteration)").monospacedDigit()
                            }
                            if !isPrivate, !session.lastMessage.isEmpty, detailLines == 1 {
                                Text(verbatim: session.lastMessage).privacySensitive()
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    if !isPrivate, !session.lastMessage.isEmpty, detailLines > 1 || !needsTitle {
                        Text(verbatim: session.lastMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(needsTitle ? detailLines - 1 : detailLines)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .privacySensitive()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var status: some View {
        if !isPrivate && session.isScheduledWait {
            Text("Waiting")
        } else if !isPrivate, !session.toolStatus.isEmpty {
            Text(verbatim: session.toolStatus)
        } else {
            Text("Working…")
        }
    }

    var body: some View {
        if let url = sessionURL(session, privateMode: isPrivate) {
            Link(destination: url) { row }.buttonStyle(.plain)
        } else {
            row
        }
    }
}

@available(iOSApplicationExtension 16.2, *)
private func sessionURL(_ session: LiveSessionSnapshot, privateMode: Bool) -> URL? {
    guard !privateMode, !session.sessionId.isEmpty else { return nil }
    var components = URLComponents()
    components.scheme = "psyche"
    components.host = "sessions"
    components.path = "/" + session.sessionId
    return components.url
}

/// System-rendered timers update without requiring per-second activity pushes.
@available(iOSApplicationExtension 16.2, *)
private struct ActivityTaskClock: View {
    let session: LiveSessionSnapshot
    let fallbackStart: Date

    var body: some View {
        if session.isScheduledWait {
            if let next = session.nextRunAt {
                Text(timerInterval: Date()...max(next, Date()), countsDown: true)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 58, alignment: .trailing)
                    .minimumScaleFactor(0.75)
            } else {
                Image(systemName: "clock")
            }
        } else {
            Text(session.startedAt ?? fallbackStart, style: .timer)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(width: 58, alignment: .trailing)
                .minimumScaleFactor(0.75)
        }
    }
}

@available(iOSApplicationExtension 16.2, *)
private struct ActivityAudioLine: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        if state.isAudioLoaded {
            HStack(spacing: 6) {
                Image(systemName: "speaker.wave.2")
                    .foregroundStyle(.secondary)
                if !state.privacyMode, !state.audioTitle.isEmpty {
                    Text(verbatim: state.audioTitle).lineLimit(1)
                } else {
                    Text("Audio").lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

/// Lock Screen activities have their own full-width layout. The system owns
/// the outer surface and clips it to the appropriate corner radius.
@available(iOSApplicationExtension 16.2, *)
struct AgentLockScreenView: View {
    let attributes: AgentActivityAttributes
    let state: AgentActivityAttributes.ContentState
    let activityID: String

    private var canExpand: Bool {
        guard !state.privacyMode, let first = state.sessions.first,
              first.isRedacted != true, !first.lastMessage.isEmpty else { return false }
        return first.lastMessage.count > 20 || state.sessions.count > 1
    }

    private var expanded: Bool { canExpand && state.replyExpanded == true }
    private var detailLines: Int {
        if #available(iOSApplicationExtension 17.0, *) {
            return expanded ? 5 : (state.sessions.count > 1 ? 1 : 2)
        }
        return state.sessions.count > 1 ? 1 : 4
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            lockContent(limit: expanded ? 1 : 3, detailLines: detailLines)
            lockContent(limit: 1, detailLines: min(detailLines, 4))
            lockContent(limit: 1, detailLines: min(detailLines, 3))
            lockContent(limit: 1, detailLines: 1)
                .dynamicTypeSize(...DynamicTypeSize.large)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxHeight: 160)
    }

    private func lockContent(limit: Int, detailLines: Int) -> some View {
        let shown = min(limit, state.sessions.count)
        let remaining = max(0, (state.totalSessionCount ?? state.sessions.count) - shown)
        return HStack(alignment: .top, spacing: 8) {
            let hasBot = !state.privacyMode && state.botAvatarPNG != nil
            ActivityAvatar(state: state, size: hasBot ? 29 : 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: identityName(state))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if state.isAudioLoaded {
                        AudioTogglePill(isPlaying: state.isAudioPlaying)
                    }
                    if remaining > 0 && !state.allCompleted {
                        Text(verbatim: "+\(remaining)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ActivityCount(state: state)
                        .font(.caption.weight(.medium))
                        .fixedSize(horizontal: true, vertical: false)
                    if #available(iOSApplicationExtension 17.0, *), canExpand {
                        Button(intent: ToggleReplyPreviewIntent(activityID: activityID)) {
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                                .frame(width: 28, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(expanded ? Text("Collapse") : Text("Expand"))
                    }
                }
                .frame(minHeight: 24)
                if state.sessions.isEmpty {
                    ActivityAudioLine(state: state)
                } else {
                    ForEach(Array(state.sessions.prefix(limit)), id: \.sessionId) { session in
                        ActivityTaskRow(session: session, state: state,
                                        fallbackStart: attributes.startDate, detailLines: detailLines)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

@available(iOSApplicationExtension 16.2, *)
struct AudioTogglePill: View {
    let isPlaying: Bool

    private var glyph: some View {
        WidgetPsycheIconView(systemName: isPlaying ? "speaker.wave.2.fill" : "speaker.slash.fill")
            .foregroundStyle(.primary)
            .frame(width: 24, height: 24)
            .padding(3)
            .background(.primary.opacity(0.10), in: Capsule())
    }

    var body: some View {
        if #available(iOSApplicationExtension 17.0, *) {
            Button(intent: AudioTogglePlaybackIntent()) { glyph }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? Text("Pause") : Text("Play"))
        } else {
            glyph
        }
    }
}

@available(iOSApplicationExtension 16.2, *)
private struct WidgetPsycheIconView: View {
    let systemName: String
    let size: CGFloat

    init(systemName: String, size: CGFloat = 14) {
        self.systemName = systemName
        self.size = size
    }

    var body: some View {
        PsycheGlyphView(assetName: PsycheGlyphCatalog.assetName(forSystemName: systemName), size: size)
    }
}

@available(iOS 16.2, *)
private func doneSummary(_ count: Int) -> String {
    String(localized: "live_activity.status.done",
           defaultValue: "\(count) done",
           comment: "Lock Screen Live Activity badge: how many agent tasks finished.")
}
