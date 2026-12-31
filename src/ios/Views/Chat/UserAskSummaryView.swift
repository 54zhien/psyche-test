import SwiftUI
import UIKit

struct UserAskSummaryRow: Equatable {
    var topic: String
    var value: String
    /// Not the user's own choice (timed out, skipped, cancelled, …): drawn
    /// in a neutral colour instead of the accent.
    var muted: Bool
}

enum UserAskSummary {
    /// The tile is 100pt wide: a topic longer than a header chip (max 12)
    /// pushes the answer off the line. The sheet has room for more.
    static let tileTopicLimit = 14
    static let sheetTopicLimit = 80

    static func topic(_ q: UserAskQuestion, limit: Int = tileTopicLimit) -> String {
        if let h = q.header?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty { return h }
        let flat = q.question.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    static func value(_ status: UserAskResultStatus, answer: [String]) -> (text: String, muted: Bool) {
        let given = answer.filter { !$0.isEmpty }.joined(separator: ", ")
        switch status {
        case .answered, .other: return (given.isEmpty ? AppLocalized("Answered") : given, false)
        case .delegated: return (AppLocalized("Left to Psyche"), false)
        case .approved: return (AppLocalized("Allow"), false)
        case .denied: return (AppLocalized("Cancel"), true)
        case .timeout: return (AppLocalized("Timed out"), true)
        case .dismissed: return (AppLocalized("Skipped"), true)
        case .unavailable: return (AppLocalized("Could not ask"), true)
        }
    }

    /// Still waiting: the waiting line, then each question's topic.
    static func pendingRows(_ questions: [UserAskQuestion], topicLimit: Int = tileTopicLimit) -> [UserAskSummaryRow] {
        [UserAskSummaryRow(topic: AppLocalized("Waiting for your answer…"), value: "", muted: false)]
            + questions.map { UserAskSummaryRow(topic: topic($0, limit: topicLimit), value: "", muted: true) }
    }

    /// Resolved: one row per question, in order. A question with no result
    /// entry (a dismissal that recorded none) reads as skipped.
    static func resolvedRows(_ questions: [UserAskQuestion],
                             results: [(status: UserAskResultStatus, answer: [String])],
                             topicLimit: Int = tileTopicLimit) -> [UserAskSummaryRow] {
        questions.enumerated().map { i, q in
            let v = i < results.count ? value(results[i].status, answer: results[i].answer)
                                      : value(.dismissed, answer: [])
            return UserAskSummaryRow(topic: topic(q, limit: topicLimit), value: v.text, muted: v.muted)
        }
    }

    /// One muted row titled `title` (UserAskSummary.notSentTitle).
    static func notAskedRows(title: String) -> [UserAskSummaryRow] {
        [UserAskSummaryRow(topic: title, value: "", muted: true)]
    }

    /// How many rows fit under the title on the fixed tile, from the two
    /// derived sizes; line height ≈ 1.25 × size plus 1pt row spacing.
    static func capacity(tileHeight: Double, titleSize: Double, lineSize: Double) -> Int {
        let usable = tileHeight - 4 - 3 - (titleSize * 1.25 + 1)
        return max(1, Int(usable / (lineSize * 1.25 + 1)))
    }

    /// Rows that fit; when they do not all fit the last slot becomes "+N".
    static func fit(_ rows: [UserAskSummaryRow], capacity: Int) -> (rows: [UserAskSummaryRow], more: Int) {
        guard rows.count > capacity else { return (rows, 0) }
        let shown = max(0, capacity - 1)
        return (Array(rows.prefix(shown)), rows.count - shown)
    }
}

/// [T-user-ask-tile-rich] What the 100x65pt mini preview tile shows: a
/// miniature of the card, not just a list of header chips. Pending: the
/// question the user is on - card title with its header chip and progress,
/// the question (the command, for a confirm), the impact line or the
/// options with what is picked so far. Resolved: each question's text with
/// its answer under it.
struct UserAskTileLine: Equatable {
    enum Kind: Equatable {
        case question, command, impact, topic
        case option(marker: String, selected: Bool)
        case answer(muted: Bool)
    }
    var kind: Kind
    var text: String
    /// Lines this entry may wrap to (and what it costs in the line budget).
    var maxLines: Int
}

struct UserAskTileContent: Equatable {
    var title: String
    /// "1/3" on a multi-question ask, else empty.
    var trailing: String
    var lines: [UserAskTileLine]
}

extension UserAskSummary {
    /// The card's own title for question `q` ([T-user-ask-card] wording).
    static func cardTitle(_ q: UserAskQuestion) -> String {
        switch q.type {
        case .options: return AppLocalized("Needs your answer")
        case .confirm: return q.risk == .high ? AppLocalized("High-risk action") : AppLocalized("Needs your approval")
        }
    }

    private static func flat(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Waiting for an answer: question `current` as a miniature card.
    static func pendingTile(questions: [UserAskQuestion], current: Int,
                            answer: UserAskAnswer?) -> UserAskTileContent {
        guard questions.indices.contains(current) else {
            return UserAskTileContent(title: AppLocalized("Question for you"), trailing: "", lines: [])
        }
        let q = questions[current]
        var title = cardTitle(q)
        if let h = q.header?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty { title += " · " + h }
        let trailing = questions.count > 1 ? "\(current + 1)/\(questions.count)" : ""
        var lines: [UserAskTileLine] = []
        let text = flat(q.question)
        if !text.isEmpty {
            lines.append(UserAskTileLine(kind: q.type == .confirm ? .command : .question, text: text, maxLines: 2))
        }
        switch q.type {
        case .confirm:
            if let impact = q.impact.map(flat), !impact.isEmpty {
                lines.append(UserAskTileLine(kind: .impact, text: impact, maxLines: 2))
            }
        case .options:
            let picked = Set(answer?.selected ?? [])
            for (i, option) in (q.options ?? []).enumerated() {
                let on = picked.contains(i)
                let marker = q.multiSelect ? (on ? "☑" : "☐") : (on ? "●" : "○")
                lines.append(UserAskTileLine(kind: .option(marker: marker, selected: on), text: flat(option.label), maxLines: 1))
            }
            if let other = answer?.otherText.map(flat), !other.isEmpty {
                lines.append(UserAskTileLine(kind: .option(marker: q.multiSelect ? "☑" : "●", selected: true),
                                             text: other, maxLines: 1))
            }
        }
        return UserAskTileContent(title: title, trailing: trailing, lines: lines)
    }

    /// Answered (or otherwise settled): each question's text, then its answer.
    static func resolvedTile(_ questions: [UserAskQuestion],
                             results: [(status: UserAskResultStatus, answer: [String])]) -> UserAskTileContent {
        var lines: [UserAskTileLine] = []
        for (i, q) in questions.enumerated() {
            let text = flat(q.question)
            let header = q.header?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let topicText = text.isEmpty ? header : text
            if !topicText.isEmpty {
                lines.append(UserAskTileLine(kind: .topic, text: topicText, maxLines: questions.count == 1 ? 2 : 1))
            }
            let v = i < results.count ? value(results[i].status, answer: results[i].answer) : value(.dismissed, answer: [])
            lines.append(UserAskTileLine(kind: .answer(muted: v.muted), text: v.text, maxLines: 1))
        }
        return UserAskTileContent(title: AppLocalized("Question for you"), trailing: "", lines: lines)
    }

    /// Entries that fit `capacity` lines (each costs its maxLines; a
    /// two-line entry squeezed into the last free line keeps one). What
    /// does not fit becomes "+N", which needs a line of its own.
    static func fitTile(_ lines: [UserAskTileLine], capacity: Int) -> (lines: [UserAskTileLine], more: Int) {
        let total = lines.reduce(0) { $0 + $1.maxLines }
        guard total > capacity else { return (lines, 0) }
        var budget = max(0, capacity - 1)
        var shown: [UserAskTileLine] = []
        for line in lines {
            guard budget > 0 else { break }
            var l = line
            l.maxLines = min(l.maxLines, budget)
            budget -= l.maxLines
            shown.append(l)
        }
        return (shown, lines.count - shown.count)
    }
}
// END UserAskSummary

extension UserAskSummary {
    /// [T-user-ask-notsent-merge] "Question not sent", or "Question not sent
    /// (N times)" for a run of N > 1 rejected calls (UserAskNotSentGrouping).
    /// The count goes through the catalog's plural variants, never string
    /// concatenation, and the plural category follows the language the text
    /// is in: AppLocalized resolves it with Locale.current, which is the
    /// system's, so an in-app Russian on an English system would read
    /// "5 раза" instead of "5 раз".
    static func notSentTitle(count: Int) -> String {
        guard count > 1 else { return AppLocalized("Question not sent") }
        let bundle = AppBundle.current
        let locale = bundle.bundleURL.pathExtension == "lproj"
            ? Locale(identifier: bundle.bundleURL.deletingPathExtension().lastPathComponent)
            : Locale.current
        return String(localized: "Question not sent (\(count) times)", bundle: bundle, locale: locale)
    }
}

// Match the 100×65 tile's capacity calculation at each chat font setting.
private extension UserAskTypography {
    var tileHeading: Font { .system(size: thumbTitle, weight: .bold) }
    var tileBody: Font { .system(size: thumbLine) }
}

/// The digest of one user_ask block, in its two places: the mini preview
/// tile (`compact`) and the tool sheet's content area.
struct UserAskSummaryView: View {
    @ObservedObject var block: AssistantBlock
    var compact: Bool
    @ObservedObject private var center = UserAskCenter.shared
    @ObservedObject private var notSent = UserAskNotSentStore.shared
    @ObservedObject private var fonts = FontSettings.shared
    private var t: UserAskTypography { .current }

    static let tileSize = CGSize(width: 100, height: 65)

    private var rows: [UserAskSummaryRow] {
        let live = center.ask(forToolUseId: block.toolUseId)
        let request = UserAskCardModel.request(block)
        let phase = UserAskCardPhase.resolve(
            livePending: live?.state == .pending,
            liveTerminal: live?.state.isTerminal == true,
            hasContent: !block.content.isEmpty,
            requestParses: request != nil,
            callEnded: UserAskCardPhase.callEnded(block.toolStatus)
        )
        let limit = compact ? UserAskSummary.tileTopicLimit : UserAskSummary.sheetTopicLimit
        switch phase {
        case .pending:
            return UserAskSummary.pendingRows(live?.questions ?? [], topicLimit: limit)
        case .resolvedLive:
            return UserAskSummary.resolvedRows(live?.questions ?? [], results: Self.entries(live?.resultJSON ?? ""),
                                               topicLimit: limit)
        case .resolvedStored:
            return UserAskSummary.resolvedRows(request?.questions ?? [], results: Self.entries(block.content),
                                               topicLimit: limit)
        case .notAsked:
            return UserAskSummary.notAskedRows(title: UserAskSummary.notSentTitle(count: notSent.role(block.id).count))
        case .waiting:
            return UserAskSummary.pendingRows(request?.questions ?? [], topicLimit: limit)
        }
    }

    private static func entries(_ json: String) -> [(status: UserAskResultStatus, answer: [String])] {
        UserAskCardModel.results(json).map { ($0.status, $0.answer) }
    }

    var body: some View {
        if compact {
            tile
                .dynamicTypeSize(.large)
                .clipShape(RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous))
        } else {
            sheet
        }
    }

    // MARK: Tile

    /// [T-user-ask-tile-rich] The tile's content and the tint of the question
    /// it shows (the card's blue / orange / red); nil = the list rows.
    private var tileContent: (content: UserAskTileContent, tint: Color)? {
        let live = center.ask(forToolUseId: block.toolUseId)
        let request = UserAskCardModel.request(block)
        let phase = UserAskCardPhase.resolve(
            livePending: live?.state == .pending,
            liveTerminal: live?.state.isTerminal == true,
            hasContent: !block.content.isEmpty,
            requestParses: request != nil,
            callEnded: UserAskCardPhase.callEnded(block.toolStatus)
        )
        switch phase {
        case .pending:
            guard let live, live.questions.indices.contains(live.currentIndex) else { return nil }
            let i = live.currentIndex
            return (UserAskSummary.pendingTile(questions: live.questions, current: i, answer: live.answers[i]),
                    UserAskTint.thumbnailColor(for: live.questions[i]))
        case .waiting:
            guard let q = request?.questions, let first = q.first else { return nil }
            return (UserAskSummary.pendingTile(questions: q, current: 0, answer: nil), UserAskTint.thumbnailColor(for: first))
        case .resolvedLive:
            guard let live else { return nil }
            return (UserAskSummary.resolvedTile(live.questions, results: Self.entries(live.resultJSON ?? "")), PsycheColors.roomAccent)
        case .resolvedStored:
            return (UserAskSummary.resolvedTile(request?.questions ?? [], results: Self.entries(block.content)),
                    PsycheColors.roomAccent)
        case .notAsked:
            return nil
        }
    }

    @ViewBuilder
    private var tile: some View {
        if let rich = tileContent {
            richTile(rich.content, tint: rich.tint)
        } else {
            listTile
        }
    }

    private func richTile(_ content: UserAskTileContent, tint: Color) -> some View {
        let capacity = UserAskSummary.capacity(tileHeight: Self.tileSize.height,
                                               titleSize: t.thumbTitle, lineSize: t.thumbLine)
        let fitted = UserAskSummary.fitTile(content.lines, capacity: capacity)
        return VStack(alignment: .leading, spacing: PsycheSpacing.px) {
            HStack(spacing: PsycheSpacing.xxs) {
                Text(content.title)
                    .font(t.tileHeading)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !content.trailing.isEmpty {
                    Spacer(minLength: PsycheSpacing.xxs)
                    Text(verbatim: content.trailing)
                        .font(t.tileBody.weight(.semibold).monospacedDigit())
                        .foregroundStyle(tint)
                        .fixedSize()
                }
            }
            .padding(.bottom, PsycheSpacing.px)
            ForEach(Array(fitted.lines.enumerated()), id: \.offset) { _, line in
                tileLineText(line, tint: tint)
                    .lineLimit(line.maxLines)
                    .truncationMode(.tail)
            }
            if fitted.more > 0 {
                Text(verbatim: "+\(fitted.more)")
                    .font(t.tileBody.weight(.medium))
                    .foregroundStyle(PsycheColors.textSecondary)
            }
        }
        .padding(.horizontal, PsycheSpacing.xs)
        .padding(.top, PsycheSpacing.xs)
        .padding(.bottom, PsycheSpacing.xxs)
        .frame(width: Self.tileSize.width, height: Self.tileSize.height, alignment: .topLeading)
        .clipped()
        .background(PsycheColors.bgSecondary)
    }

    private func tileLineText(_ line: UserAskTileLine, tint: Color) -> Text {
        let font = t.tileBody
        switch line.kind {
        case .question:
            return Text(line.text).font(font.weight(.medium)).foregroundColor(PsycheColors.textPrimary.opacity(0.9))
        case .command:
            return Text(line.text).font(PsycheTypography.scaledMono(t.thumbLine)).foregroundColor(PsycheColors.textPrimary.opacity(0.9))
        case .impact:
            return Text(verbatim: "⚠ ").font(font).foregroundColor(tint)
                + Text(line.text).font(font).foregroundColor(PsycheColors.textSecondary)
        case .topic:
            return Text(line.text).font(font).foregroundColor(PsycheColors.textSecondary)
        case let .option(marker, selected):
            return Text(verbatim: marker + " ").font(font).foregroundColor(selected ? tint : PsycheColors.textTertiary)
                + Text(line.text).font(font.weight(selected ? .semibold : .regular))
                    .foregroundColor(selected ? tint : PsycheColors.textSecondary)
        case let .answer(muted):
            return Text(verbatim: "→ ").font(font).foregroundColor(PsycheColors.textTertiary)
                + Text(line.text).font(font.weight(.medium))
                    .foregroundColor(muted ? PsycheColors.textTertiary : tint)
        }
    }

    /// The plain list: "Question not sent" and anything without a parsed request.
    private var listTile: some View {
        let capacity = UserAskSummary.capacity(tileHeight: Self.tileSize.height,
                                               titleSize: t.thumbTitle, lineSize: t.thumbLine)
        let fitted = UserAskSummary.fit(rows, capacity: capacity)
        return VStack(alignment: .leading, spacing: PsycheSpacing.px) {
            Text(AppLocalized("Question for you"))
                .font(t.tileHeading)
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(1)
                .padding(.bottom, PsycheSpacing.px)
            ForEach(Array(fitted.rows.enumerated()), id: \.offset) { _, row in
                rowText(row)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if fitted.more > 0 {
                Text(verbatim: "+\(fitted.more)")
                    .font(t.tileBody.weight(.medium))
                    .foregroundStyle(PsycheColors.textSecondary)
            }
        }
        .padding(.horizontal, PsycheSpacing.xs)
        .padding(.top, PsycheSpacing.xs)
        .padding(.bottom, PsycheSpacing.xxs)
        .frame(width: Self.tileSize.width, height: Self.tileSize.height, alignment: .topLeading)
        .clipped()
        .background(PsycheColors.bgSecondary)
    }

    private func rowText(_ row: UserAskSummaryRow) -> Text {
        let font = t.tileBody
        let topic = Text(row.topic)
            .font(font.weight(row.value.isEmpty && !row.muted ? .semibold : .regular))
            .foregroundColor(row.value.isEmpty && !row.muted ? PsycheColors.roomAccent : PsycheColors.textSecondary)
        guard !row.value.isEmpty else { return topic }
        return topic
            + Text(verbatim: " → ").font(font).foregroundColor(PsycheColors.textTertiary)
            + Text(row.value).font(font.weight(.medium))
                .foregroundColor(row.muted ? PsycheColors.textTertiary : PsycheColors.roomAccent)
    }

    // MARK: Sheet

    private var sheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PsycheSpacing.smPlus) {
                PsycheLabel(AppLocalized("Question for you"), icon: .chatQuestion, iconSize: PsycheIconMetrics.compact)
                    .font(.system(size: t.title, weight: .semibold))
                    .foregroundStyle(PsycheColors.textPrimary)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                        Text(row.topic)
                            .font(.system(size: t.secondary, weight: row.value.isEmpty && !row.muted ? .semibold : .regular))
                            .foregroundStyle(row.value.isEmpty && !row.muted ? PsycheColors.roomAccent : PsycheColors.textSecondary)
                        if !row.value.isEmpty {
                            Text(row.value)
                                .font(.system(size: t.question, weight: .medium))
                                .foregroundStyle(row.muted ? PsycheColors.textSecondary : PsycheColors.textPrimary)
                        }
                    }
                    .padding(PsycheSpacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PsycheColors.bgRecess, in: RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous))
                }
                if case .failed? = block.toolStatus, center.ask(forToolUseId: block.toolUseId) == nil,
                   UserAskCardModel.request(block) == nil {
                    Text(AppLocalized("Details missing; the assistant will retry or ask in text"))
                        .font(.system(size: t.meta))
                        .foregroundStyle(PsycheColors.textTertiary)
                }
            }
            .padding(PsycheSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(PsycheColors.bgCanvas)
    }
}

