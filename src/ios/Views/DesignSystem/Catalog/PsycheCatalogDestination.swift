#if DEBUG || PSYCHE_CATALOG
import SwiftUI

import UIKit

struct CatalogDestination: View {
    let item: CatalogItem
    @EnvironmentObject private var display: CatalogDisplay
    @State private var copied: PsycheTransientNotice?
    @State private var sourceOpen = false

    private var component: Bool { item.info.group != .rules && item.info.group != .scene }

    var body: some View {
        Group {
            switch item {
            case .home: CatalogHome()
            case .thread: CatalogThread(room: .walk)
            case .models: CatalogModels()
            case .preferences: CatalogPreferences()
            case .inbox: CatalogInbox()
            default:
                CatalogPage {
                    CatalogFootnote(item.info.summary)
                    example
                    if component { developerSection }
                }
                .navigationTitle(item.info.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        if component { favoriteButton }
                        CatalogOptionsButton()
                    }
                }
                .psycheTransientNotice($copied)
            }
        }
    }

    private var favoriteButton: some View {
        let active = display.favorites.contains(item)
        return Button { display.toggleFavorite(item) } label: {
            PsycheIconView(active ? .starFilled : .star, size: PsycheIconMetrics.action)
                .foregroundStyle(active ? PsycheColors.messageHighlight : PsycheColors.iconPrimary)
                .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard)
        }
        .accessibilityLabel(active ? Text("取消收藏") : Text("收藏此组件"))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var developerSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheRule()
            DisclosureGroup(isExpanded: $sourceOpen) {
                VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                    Text(verbatim: item.info.symbols.replacingOccurrences(of: " ", with: "\n"))
                        .font(PsycheTypography.code).textSelection(.enabled)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let snippet = item.snippet {
                        PsycheCodeBlock(text: snippet, language: "SwiftUI", copy: {
                            UIPasteboard.general.string = snippet
                            copied = PsycheTransientNotice("已复制用法")
                        })
                        CatalogFootnote("片段中的绑定、业务数据和操作由调用页面提供。")
                    }
                }.padding(.top, PsycheSpacing.sm)
            } label: {
                HStack {
                    PsycheIconView(.code, size: PsycheIconMetrics.menu).accessibilityHidden(true)
                    Text("SwiftUI 用法").font(PsycheTypography.titleMedium)
                }.frame(minHeight: PsycheControlHeight.standard)
            }
            .tint(PsycheColors.textPrimary)
        }
    }

    @ViewBuilder private var example: some View {
        switch item {
        case .actions: CatalogButtons()
        case .menu: CatalogMenus()
        case .filters: CatalogFilters()
        case .selection: CatalogChoices()
        case .segments: CatalogSegments()
        case .fields: CatalogInputs()
        case .search: CatalogSearch()
        case .effort: CatalogEffort()
        case .settings: CatalogSettingsRows()
        case .layout: CatalogSurfaces()
        case .navigation: CatalogBars()
        case .files: CatalogFiles()
        case .artwork: CatalogMedia()
        case .status: CatalogBadges()
        case .loading: CatalogLoading()
        case .notices: CatalogNotices(toast: $copied)
        case .sheets: CatalogSheets()
        case .floating: CatalogFloating()
        case .confirmations: CatalogConfirmation()
        case .conversations: CatalogRows()
        case .bubbles: CatalogBubbles()
        case .composer: CatalogComposerDemo()
        case .tools: CatalogTools()
        case .approvals: CatalogApprovals()
        case .symbols: CatalogSymbols()
        case .portraits: CatalogPortraits()
        case .foundations: CatalogColors()
        case .typography: CatalogTypography()
        case .dimensions: CatalogDimensions()
        case .material: CatalogMaterial()
        case .motion: CatalogMotion()
        case .language: CatalogLanguage()
        case .inclusive: CatalogAccessibility()
        case .flows: CatalogFlowRules()
        case .maintenance: CatalogMaintenance()
        case .home, .thread, .models, .preferences, .inbox: EmptyView()
        }
    }
}

extension CatalogItem {
    var snippet: String? {
        switch self {
        case .actions:
            return """
            PsycheActionPair {
                PsycheActionButton("Cancel", emphasis: .secondary, action: cancel)
            } trailing: {
                PsycheActionButton("Save", busy: isSaving, action: save)
                    .disabled(!isValid)
            }
            """
        case .menu:
            return """
            PsycheToolMenu(label: Text("More")) {
                Button("Rename", action: rename)
                Button("Delete", role: .destructive, action: askToDelete)
            }
            """
        case .filters:
            return """
            PsycheFilterChip(title: Text("Pinned"), count: pinCount,
                             selected: pinned) { pinned.toggle() }
            """
        case .selection:
            return """
            PsycheChoiceList(options: options, selection: $selection) { id in
                didChoose(id)
            }
            """
        case .segments:
            return #"PsycheSegments(label: Text("View"), options: options, selection: $selection)"#
        case .fields:
            return """
            PsycheField(label: Text("Name"), text: $name,
                        placeholder: Text("Display name"), feedback: feedback)
            """
        case .search:
            return #"PsycheSearchField(query: $query, prompt: Text("Search"), floating: true)"#
        case .effort:
            return """
            @State private var effort: ThinkingLevel? = .medium

            var body: some View {
                PsycheEffortPicker(levels: [.low, .medium, .high], selection: $effort)
            }
            """
        case .settings:
            return """
            PsycheSettingsSection("General") {
                PsycheSettingsToggleRow("Show previews", isOn: $showPreviews)
            }
            .psycheSettingsScope()
            """
        case .layout:
            return """
            PsycheSection(title: Text("Summary")) {
                PsycheCard { summary }
            }
            """
        case .navigation:
            return """
            NavigationLink {
                destination
            } label: {
                PsycheListRow(title: Text("Files"), icon: .folder, disclosure: true)
            }
            .buttonStyle(PsychePressableButtonStyle())
            """
        case .files:
            return "PsycheFileRow(name: file.name, progress: progress, open: open, remove: remove)"
        case .artwork:
            return "PsycheMediaTile(thumbnail: thumbnail, label: description, open: open)"
        case .status:
            return #"PsycheStatusBadge(title: Text("Scheduled"), icon: .clock)"#
        case .loading:
            return """
            PsycheLoadable(phase: phase, empty: emptyState, retry: refresh) {
                results
            }
            """
        case .notices:
            return """
            PsycheNotice(title: Text("Upload failed"), message: reason,
                         tone: .error, actionTitle: Text("Retry"), action: retry)
            """
        case .sheets:
            return """
            .sheet(isPresented: $isEditing) {
                PsycheEditorSheet(title: Text("Rename"), value: name,
                                  validate: isValid, save: save) { draft in
                    PsycheField(label: Text("Name"), text: draft)
                }
            }
            """
        case .floating:
            return """
            .psycheFloatingPanel(isPresented: $shown, title: Text("Model")) {
                PsycheChoiceList(options: options, selection: $model)
            }
            """
        case .confirmations:
            return """
            .confirmationDialog("Delete this item?", isPresented: $confirm,
                                titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: delete)
                Button("Cancel", role: .cancel) {}
            }
            """
        case .conversations:
            return """
            PsycheConversationRow(title: name, summary: lastMessage,
                                  date: date, status: status, unread: count) {
                avatar
            }
            """
        case .bubbles:
            return """
            PsycheMessageBubble(side: .incoming, message: bodyText,
                                sender: name, neighbors: group) { avatar }
            """
        case .composer:
            return """
            PsycheComposer(draft: $draft, hasAttachment: hasAttachment,
                           add: attach, stop: isRunning ? stop : nil, send: send)
            """
        case .tools:
            return """
            PsycheToolCard(title: name, summary: status, expanded: $expanded) {
                PsycheCodeBlock(text: safeOutput, wraps: true)
            }
            """
        case .approvals:
            return """
            PsycheApprovalCard(requestID: id, title: title, summary: safeSummary,
                               state: state, decide: resolve) {
                EmptyView()
            }
            """
        case .symbols:
            return "PsycheIconView(.chatBubbles, size: PsycheIconMetrics.action)"
        case .portraits:
            return """
            PsychePortrait(shape: .psyche, size: HomeDockMetrics.rowAvatarSize)
            PsychePortraitGroup(faces: [.iris, .atlas], size: HomeDockMetrics.rowAvatarSize)
            """
        default: return nil
        }
    }
}
#endif
