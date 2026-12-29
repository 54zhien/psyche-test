import SwiftUI

/// A selector with immediate commit. The host supplies an accessible search
/// index because Text may contain localization, interpolation or styled runs.
struct PsycheChoiceSheet<ID: Hashable>: View {
    let title: Text
    let options: [PsycheOption<ID>]
    @Binding var selection: ID
    var searchIndex: ((ID) -> String)? = nil
    var onSelect: ((ID) -> Void)? = nil
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var filtered: [PsycheOption<ID>] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let searchIndex else { return options }
        return options.filter { searchIndex($0.id).localizedCaseInsensitiveContains(key) }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                if searchIndex != nil { PsycheSearchField(query: $query) }
                ScrollView {
                    if options.isEmpty {
                        PsycheEmptyState(icon: .sliders, title: Text("No options available"))
                    } else if filtered.isEmpty {
                        PsycheEmptyState(icon: .search, title: Text("No results"),
                                         actionTitle: Text("Clear search"), action: { query = "" })
                    } else {
                        PsycheChoiceList(options: filtered, selection: $selection) { id in
                            onSelect?(id)
                            dismiss()
                        }
                    }
                }
                .psychePanelScrollBehavior().scrollDismissesKeyboard(.interactively)
            }
            .padding(.horizontal, PsycheMetrics.Settings.pageInset)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .psychePanelPresentation()
    }
}

/// Value-type drafts are isolated until Save. This API commits synchronously.
/// An asynchronous confirmation belongs in a host-managed editor.
struct PsycheEditorSheet<Value: Equatable, Fields: View>: View {
    let title: Text
    @State private var original: Value
    private let validate: (Value) -> Bool
    private let save: (Value) -> Void
    private let fields: (Binding<Value>) -> Fields
    @State private var draft: Value
    @State private var discarding = false
    @Environment(\.dismiss) private var dismiss

    init(title: Text, value: Value, validate: @escaping (Value) -> Bool = { _ in true },
         save: @escaping (Value) -> Void,
         @ViewBuilder fields: @escaping (Binding<Value>) -> Fields) {
        self.title = title
        self._original = State(initialValue: value)
        self._draft = State(initialValue: value)
        self.validate = validate
        self.save = save
        self.fields = fields
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PsycheMetrics.Settings.sectionGap) { fields($draft) }
                    .padding(.horizontal, PsycheMetrics.Settings.pageInset)
                    .padding(.vertical, PsycheSpacing.lg)
                    .frame(maxWidth: PsycheComponentMetrics.pageWidth, alignment: .leading)
            }
            .psychePanelScrollBehavior().scrollDismissesKeyboard(.interactively)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if draft == original { dismiss() } else { discarding = true }
                    }
                    .confirmationDialog("Discard changes?", isPresented: $discarding, titleVisibility: .visible) {
                        Button("Discard changes", role: .destructive) { dismiss() }
                        Button("Keep editing", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard validate(draft) else { return }
                        save(draft)
                        dismiss()
                    }
                    .disabled(draft == original || !validate(draft))
                }
            }
        }
        .interactiveDismissDisabled(draft != original)
        .psycheEditorPresentation()
    }
}

/// An in-page, transient palette. Only the handle captures downward drags.
/// Long forms should use a system editor sheet with its own navigation stack.
private struct PsycheFloatingPanelHost<Panel: View>: ViewModifier {
    @Binding var presented: Bool
    let title: Text
    @ViewBuilder var panel: () -> Panel
    @Environment(\.psycheReduceMotion) private var reduceMotion
    @GestureState private var offset: CGFloat = 0
    @State private var measured: CGFloat = 260
    @State private var headerHeight: CGFloat = PsycheControlHeight.standard
    @AccessibilityFocusState private var headingFocused: Bool

    private func close() { presented = false }

    private var handle: some View {
        Capsule().fill(PsycheColors.borderHeavy)
            .frame(width: PsycheControlHeight.compact, height: PsycheSpacing.xs)
            .frame(maxWidth: .infinity, minHeight: PsycheSpacing.xxl)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 5)
                .updating($offset) { drag, value, _ in value = max(0, drag.translation.height) }
                .onEnded { drag in
                    if drag.translation.height > 72 || (drag.translation.height > 12 && drag.predictedEndTranslation.height > 170) {
                        close()
                    }
                })
            .accessibilityHidden(true)
    }

    private func surface(limit: CGFloat) -> some View {
        VStack(spacing: 0) {
            handle
            HStack {
                title.font(PsycheTypography.titleLarge).lineLimit(2)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .accessibilityAddTraits(.isHeader).accessibilityFocused($headingFocused)
                Spacer()
                PsycheIconButton(icon: .close, label: Text("Close"), emphasis: .plain, action: close)
            }
            .padding(.leading, PsycheSpacing.xl).padding(.trailing, PsycheSpacing.sm)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { headerHeight = $0 }
            .layoutPriority(1)
            ScrollView {
                VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                    panel()
                }
                .padding(.horizontal, PsycheSpacing.xl)
                .padding(.top, PsycheSpacing.sm).padding(.bottom, PsycheSpacing.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: {
                    if $0 > 0 { measured = $0 }
                }
            }
            .frame(height: min(measured, max(0, limit - headerHeight - PsycheSpacing.xxl)))
            .psychePanelScrollBehavior().scrollDismissesKeyboard(.interactively)
        }
        .frame(maxWidth: PsycheComponentMetrics.pageWidth)
    }

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!presented).accessibilityHidden(presented)
            .overlay {
                if presented {
                    GeometryReader { proxy in
                        ZStack(alignment: .bottom) {
                            PsycheColors.bgScrim.ignoresSafeArea()
                                .onTapGesture(perform: close).accessibilityHidden(true)
                            surface(limit: max(1, proxy.size.height - 2 * PsycheSpacing.md))
                                .psycheFloatingGlassSheet(cornerRadius: PsycheComponentMetrics.panelRadius)
                                .accessibilityElement(children: .contain)
                                .accessibilityAddTraits(.isModal)
                                .accessibilityAction(.escape, close)
                                .padding(PsycheSpacing.md)
                                .offset(y: reduceMotion ? 0 : offset)
                                .onAppear { headingFocused = true }
                                .animation(PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion),
                                           value: offset == 0)
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                    .transition(reduceMotion ? .identity : .opacity)
                }
            }
            .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: presented)
    }
}

extension View {
    func psycheFloatingPanel<Panel: View>(isPresented: Binding<Bool>, title: Text,
                                          @ViewBuilder content: @escaping () -> Panel) -> some View {
        modifier(PsycheFloatingPanelHost(presented: isPresented, title: title, panel: content))
    }
}
