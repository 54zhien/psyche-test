import SwiftUI
import UIKit

struct WebAppAddToHomeSheet: View {
    let htmlURL: URL
    let sourceSessionId: String?

    @Environment(\.dismiss) private var dismiss
    @State private var classification: WebAppPathClassifier.Classified?
    @State private var unsupportedScope = false
    @State private var titleInput = ""
    @State private var category: WebPageCategory = .other
    @State private var opening = false
    @State private var errorMessage: String?

    private var title: String {
        titleInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                if unsupportedScope {
                    unsupportedSection
                } else if classification == nil {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                } else {
                    Section {
                        HStack(spacing: PsycheSpacing.md) {
                            PsycheIconView(systemName: category.symbol, size: 22)
                                .foregroundStyle(category.color)
                                .frame(width: 42, height: 42)
                                .background(category.color.opacity(0.15), in: Circle())
                                .accessibilityHidden(true)
                            TextField("Title", text: $titleInput)
                                .textInputAutocapitalization(.words)
                                .submitLabel(.done)
                        }
                        .settingsListCardRow()
                    }
                    categorySection
                    Section {
                        Text("In Shortcuts, search for “Open Local Web Page”, choose your saved page, then select “Add to Home Screen” from the shortcut menu.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .settingsListCardRow()
                        if let errorMessage {
                            Text(verbatim: errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .settingsListCardRow()
                        }
                        Button {
                            save(openEditor: true)
                        } label: {
                            Group {
                                if opening { ProgressView() }
                                else { Text("Create Shortcut").fontWeight(.semibold) }
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .modifier(PsycheFloatingGlassSurface(shape: Capsule()))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        Button("Copy Local Link") { save(openEditor: false) }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    .disabled(opening || title.isEmpty)
                }
            }
            .psycheSettingsFlatListCanvas()
            .navigationTitle("Add to Home Screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task { await loadPage() }
        }
        .psycheEditorPresentation()
    }

    @ViewBuilder
    private var unsupportedSection: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Can't add this file")
                        .font(.subheadline.weight(.semibold))
                    Text("Only files inside a session, the shared folder, or a mounted folder can be added to the Home Screen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                PsycheIconView(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            .settingsListCardRow()
        }
    }

    @ViewBuilder
    private var categorySection: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                ForEach(WebPageCategory.allCases, id: \.self) { c in
                    Button {
                        category = c
                    } label: {
                        VStack(spacing: 4) {
                            ZStack {
                                Circle()
                                    .fill(c.color.opacity(0.22))
                                    .frame(width: 44, height: 44)
                                PsycheIconView(systemName: c.symbol, size: 20)
                                    .foregroundStyle(c.color)
                                if category == c {
                                    Circle()
                                        .strokeBorder(c.color, lineWidth: 2.5)
                                        .frame(width: 44, height: 44)
                                }
                            }
                            Text(LocalizedStringKey(c.label))
                                .font(.caption2)
                                .foregroundStyle(category == c ? c.color : .secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(category == c ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
            .settingsOutlinedListRows()
        } header: {
            Text("Category").settingsSectionHeading()
        }
    }

    @MainActor
    private func loadPage() async {
        guard let cls = WebAppPathClassifier.classify(hostURL: htmlURL) else {
            unsupportedScope = true
            return
        }
        let url = htmlURL
        let name = await Task.detached(priority: .userInitiated) {
            WebAppHtmlMetadata.title(at: url)
        }.value
        guard !Task.isCancelled else { return }
        titleInput = name ?? url.deletingPathExtension().lastPathComponent
        classification = cls
    }

    @MainActor
    private func save(openEditor: Bool) {
        guard let cls = classification, !title.isEmpty, !opening else { return }
        let page = WebAppShortcut(
            htmlPath: cls.htmlPath, pathScope: cls.scope, scopeContext: cls.scopeContext,
            title: title, iconRef: .preset("category:\(category.rawValue)"),
            sourceSessionId: sourceSessionId
        )
        guard page.allowsLocalAccess else {
            errorMessage = AppLocalized("This session is locked")
            return
        }
        guard (try? WebAppPathResolver.resolve(page)) != nil else {
            errorMessage = AppLocalized("This page is no longer available.")
            return
        }
        errorMessage = nil
        opening = true
        Task { @MainActor in
            defer { opening = false }
            guard let id = await ChatStore.shared.saveWebAppShortcut(page),
                  let link = WebAppShortcut.localURL(id: id) else {
                errorMessage = AppLocalized("Couldn’t save this shortcut.")
                return
            }
            guard ExternalEntryGate.accessible, page.allowsLocalAccess else { return }
            if openEditor {
                guard let editor = URL(string: "shortcuts://create-shortcut"),
                      await UIApplication.shared.open(editor) else {
                    errorMessage = AppLocalized("Couldn’t open Shortcuts. Copy the local link and use Open URLs in Shortcuts.")
                    return
                }
                dismiss()
            } else {
                UIPasteboard.general.setItems(
                    [["public.utf8-plain-text": link.absoluteString]],
                    options: [.localOnly: true]
                )
                PsycheToast.showCopied(in: nil)
            }
        }
    }
}

enum WebPageCategory: String, CaseIterable, Hashable {
    case code, writing, research, analysis, creative, chat
    case math, translation, health, finance, travel, education
    case design, productivity, support, other

    var label: String {
        switch self {
        case .code:         return "Code"
        case .writing:      return "Writing"
        case .research:     return "Research"
        case .analysis:     return "Analysis"
        case .creative:     return "Creative"
        case .chat:         return "Chat"
        case .math:         return "Math"
        case .translation:  return "Translation"
        case .health:       return "Health"
        case .finance:      return "Finance"
        case .travel:       return "Travel"
        case .education:    return "Education"
        case .design:       return "Design"
        case .productivity: return "Productivity"
        case .support:      return "Support"
        case .other:        return "Other"
        }
    }

    var symbol: String {
        switch self {
        case .code:         return "terminal.fill"
        case .writing:      return "doc.text.fill"
        case .research:     return "globe.americas.fill"
        case .analysis:     return "chart.pie.fill"
        case .creative:     return "paintbrush.pointed.fill"
        case .chat:         return "bubble.left.fill"
        case .math:         return "number.circle.fill"
        case .translation:  return "character.bubble"
        case .health:       return "heart.fill"
        case .finance:      return "banknote.fill"
        case .travel:       return "map.fill"
        case .education:    return "book.closed.fill"
        case .design:       return "paintpalette.fill"
        case .productivity: return "calendar.badge.checkmark"
        case .support:      return "gearshape.fill"
        case .other:        return "square.grid.2x2.fill"
        }
    }

    var color: Color {
        switch self {
        case .code:         return .orange
        case .writing:      return .blue
        case .research:     return .teal
        case .analysis:     return .indigo
        case .creative:     return .pink
        case .chat:         return .green
        case .math:         return .purple
        case .translation:  return .cyan
        case .health:       return .red
        case .finance:      return .mint
        case .travel:       return .orange
        case .education:    return .blue
        case .design:       return .pink
        case .productivity: return .yellow
        case .support:      return .brown
        case .other:        return .gray
        }
    }
}
