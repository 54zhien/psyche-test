//  "Move to Session": picks the session that receives this chat's composer
//  content (text and attachments).

import SwiftUI

// MARK: - Move To Session Sheet

/// A result belongs to one query and one protection snapshot. Nil rows
/// mean the current search is still pending, including its debounce.
struct MoveSessionQuery: Equatable {
    let text: String
    let excluded: Set<String>

    init(text: String, current: String?, protected: Set<String>) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var ids = protected
        if let current { ids.insert(current) }
        excluded = ids
    }

    func rows(recent: [ChatSession], results: (query: Self, sessions: [ChatSession])?) -> [ChatSession]? {
        let source: [ChatSession]
        if text.isEmpty {
            source = recent
        } else {
            guard let results, results.query == self else { return nil }
            source = results.sessions
        }
        return source.filter { !excluded.contains($0.id) && !$0.isChild && !$0.isRoomWorker }
    }
}

struct MoveToSessionSheet: View {
    let currentSessionId: String?
    let onSelect: (String) -> Void
    @ObservedObject private var locks = SessionLockStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var sessions: [ChatSession]
    @State private var searchText = ""
    // Full rows keep a match outside the bounded Recent list reachable.
    @State private var searchResults: (query: MoveSessionQuery, sessions: [ChatSession])?

    init(currentSessionId: String?,
         initialSessions: [ChatSession] = [],
         onSelect: @escaping (String) -> Void) {
        self.currentSessionId = currentSessionId
        self.onSelect = onSelect
        _sessions = State(initialValue: initialSessions)
    }

    /// Prefix used by ContentView for draft session IDs.
    private static let newSessionPrefix = "__new__"

    var body: some View {
        let query = MoveSessionQuery(text: searchText, current: currentSessionId,
                                     protected: locks.protectedSessionIds)
        let isSearching = !query.text.isEmpty
        let displayed = query.rows(recent: sessions, results: searchResults)
        let terms = SearchKeywords.terms(query.text)
        return NavigationStack {
            List {
                if !isSearching {
                    Section {
                        Button {
                            let newId = "\(Self.newSessionPrefix)\(UUID().uuidString)"
                            dismiss()
                            onSelect(newId)
                        } label: {
                            HStack(spacing: PsycheSpacing.smPlus) {
                                PsycheListIconBadge(systemImage: "plus.bubble", tint: .neutral)
                                Text(AppLocalized("New Chat"))
                                    .font(PsycheTypography.titleSmall)
                                    .foregroundStyle(PsycheColors.textPrimary)
                                Spacer()
                            }
                            .frame(minHeight: PsycheControlHeight.standard)
                            .contentShape(Rectangle())
                        }
                        .sessionMenuRow()
                    }
                }

                Section {
                    if displayed == nil {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if isSearching, displayed?.isEmpty == true {
                        Text(AppLocalized("No matches"))
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    ForEach(displayed ?? []) { session in
                        let icon = sessionCategoryIcon(for: session.category)
                        Button {
                            guard !locks.protectedSessionIds.contains(session.id) else { return }
                            dismiss()
                            onSelect(session.id)
                        } label: {
                            HStack(spacing: PsycheSpacing.smPlus) {
                                categoryBadge(systemName: icon.systemName, color: icon.color)
                                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                                    highlightedText(
                                        session.title ?? AppLocalized("New Chat"),
                                        terms: terms, font: PsycheTypography.titleSmall,
                                        color: PsycheColors.textPrimary
                                    )
                                    .lineLimit(1)
                                    highlightedText(
                                        session.lastMessage ?? AppLocalized("No messages yet"),
                                        terms: terms, font: PsycheTypography.bodyMedium,
                                        color: PsycheColors.textSecondary
                                    )
                                    .lineLimit(1)
                                }
                                Spacer(minLength: PsycheSpacing.xs)
                                ConversationTimestamp(date: session.updatedAt)
                                    .font(PsycheTypography.bodySmall.monospacedDigit())
                                    .foregroundStyle(PsycheColors.textTertiary)
                            }
                            .frame(minHeight: PsycheControlHeight.standard)
                            .contentShape(Rectangle())
                        }
                        .sessionMenuRow()
                    }
                } header: {
                    Text(isSearching ? AppLocalized("Results") : AppLocalized("Recent"))
                        .font(PsycheTypography.sectionHeader)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            .sessionMenuCanvas()
            .psychePanelPresentation([.fraction(0.68), .large])
            .searchable(text: $searchText, prompt: AppLocalized("Search chats..."))
            .navigationTitle(AppLocalized("Move to…"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalized("Cancel")) { dismiss() }
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
        }
        .task(id: query.excluded) {
            // The seed draws immediately. Refresh only the bounded Recent
            // list and let search cover the full database independently.
            let rows = await ChatStore.shared.recentMoveSessions(
                limit: ViewModelCache.MoveToSeedLimit, excluding: query.excluded
            )
            guard !Task.isCancelled else { return }
            sessions = rows
        }
        .task(id: query) {
            guard isSearching else {
                searchResults = nil
                return
            }
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            let hits = await ChatStore.shared.searchSessions(query: query.text, excluding: query.excluded)
            guard !Task.isCancelled else { return }
            searchResults = (query, hits.map(\.session))
        }
    }

    // MARK: - Highlight

    private func highlightedText(_ text: String, terms: [String], font: Font, color: Color) -> Text {
        let ranges = SearchKeywords.hitRanges(in: text, terms: terms)
        guard !ranges.isEmpty else { return Text(text).font(font).foregroundColor(color) }
        var result = Text("")
        var current = text.startIndex

        for range in ranges {
            if current < range.lowerBound {
                result = result + Text(text[current..<range.lowerBound])
                    .font(font).foregroundColor(color)
            }
            result = result + Text(text[range])
                .font(font).foregroundColor(PsycheColors.textAccent).bold()
            current = range.upperBound
        }
        if current < text.endIndex {
            result = result + Text(text[current..<text.endIndex])
                .font(font).foregroundColor(color)
        }
        return result
    }

    private func categoryBadge(systemName: String, color: Color) -> some View {
        PsycheIconView(systemName: systemName, size: PsycheIconMetrics.action)
            .foregroundStyle(color)
            .frame(width: 26, height: 26)
            .accessibilityHidden(true)
    }
}
