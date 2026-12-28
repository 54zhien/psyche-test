//  - TableCellLabel: the cheap steady-state cell (a UILabel). A long press
//    swaps it for a TableCellTextView so the text can be selected, and the
//    label comes back when the selection is dismissed.
//  - TableCellTextView: the selectable cell (links, edit menu, read aloud).
//
//  Both were `private` while the module was one file; internal now so
//  TableAttachment.swift can build them.

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

final class TableCellTextView: UITextView, UITextViewDelegate, MessageHighlightSource {
    var onOpenURL: ((URL) -> Void)?
    /// Called when the text view resigns first responder (selection dismissed).
    var onResignFirstResponder: (() -> Void)?
    /// Closure that copies the entire table. Set by TableCellLabel when promoting.
    var copyTableAction: (() -> Void)?
    /// [T-ios-copy-table-image] Closure that copies the full table as a PNG image.
    var copyTableImageAction: (() -> Void)?

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        self.delegate = self
    }

    /// Match the TextKit stack used for body text and selections.
    convenience init() {
        let textStorage = NSTextStorage()
        let layoutManager = PsycheLayoutManager()
        let textContainer = NSTextContainer()
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)
        self.init(frame: .zero, textContainer: textContainer)
        layoutManager.owner = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // [T-ios-table-cell-image-menu] iOS 16 ONLY: drop the system
    // UIContextMenuInteraction so a promoted table cell never pops the
    // "Copy Image" / "Save to Camera Roll" preview menu for the cell's inline
    // attachments. Same rationale as SelectableMarkdownTextView.addInteraction;
    // iOS 17+ keeps the (handled) system menu.
    override func addInteraction(_ interaction: any UIInteraction) {
        if #unavailable(iOS 17.0), interaction is UIContextMenuInteraction {
            return
        }
        super.addInteraction(interaction)
    }

    // Responder changes are synchronous again.
    // The deferred-resign guard that used to live here (c1fd59e1f) returned
    // `false` mid-batch-update, which violates UIKit's rebase contract and
    // fired the NSInternalInconsistencyException in
    // _resignOrRebaseFirstResponderViewWithIndexPathMapping: (TestFlight
    // 1.13(15)). The invariant is now enforced one level up: applySnapshot
    // calls endEditing BEFORE the structural apply, so by the time a batch
    // update runs there is no first responder to resign or rebase — which
    // also removes the AttributeGraph re-entry the deferral was built for.
    // `become` registers this view as the tracked responder so that gate
    // knows when it must act.
    override func becomeFirstResponder() -> Bool {
        let cv = findCollectionView()
        cv?.offsetLocked = true
        let result = super.becomeFirstResponder()
        cv?.offsetLocked = false
        if result {
            cv?.trackedTextResponder = self
            ConversationSelectionTap.track(self)
        }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let cv = findCollectionView()
        if cv?.isApplyingSnapshot == true {
            // Should be unreachable: applySnapshot ends editing before the
            // apply. If some path still gets here, run `super` synchronously —
            // the pre-c1fd59e1f behavior. In this window a synchronous super
            // is an OCCASIONAL AttributeGraph crash while returning false is a
            // GUARANTEED rebase assertion, so synchronous strictly dominates.
            // WARN so any hit is visible in logs.
            responderLogger.warning("[Responder] table-cell resignFirstResponder DURING applySnapshot — pre-apply endEditing missed this responder")
        }
        cv?.offsetLocked = true
        let result = super.resignFirstResponder()
        cv?.offsetLocked = false
        if cv?.trackedTextResponder === self { cv?.trackedTextResponder = nil }
        onResignFirstResponder?()
        return result
    }

    var onTapSnippet: ((MessageLinkTarget) -> Void)? {
        var parent = superview
        while let view = parent {
            if let body = view as? SelectableMarkdownTextView { return body.onTapSnippet }
            parent = view.superview
        }
        return nil
    }

    func enableHighlightActions(openURL: ((URL) -> Void)?) {
        onOpenURL = openURL
        let tap = MessageHighlightTap(target: nil, action: nil)
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        addGestureRecognizer(tap)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if let tap = gestureRecognizer as? MessageHighlightTap { return tap.hasHighlight }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    private func findCollectionView() -> NoAnimationCollectionView? {
        var view: UIView? = superview
        while let v = view {
            if let cv = v as? NoAnimationCollectionView { return cv }
            view = v.superview
        }
        return nil
    }

    // MARK: Edit menu — append "Copy Table" + "Add to Chat Input" alongside the standard items.

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // Allow our own table commands first — copyTableImage's selector name
        // contains "image", so it must be whitelisted BEFORE the iOS-16 image
        // filter below or it would be swallowed.
        if action == #selector(copyTable) { return copyTableAction != nil }
        if action == #selector(copyTableImage) { return copyTableImageAction != nil }
        if action == #selector(addSelectionToChatInput(_:)) {
            return selectedRange.length > 0
        }
        if action == #selector(readSelectedAloud) { return selectedRange.length > 0 }
        if action == #selector(readAllAloud) { return !text.isEmpty }
        // Read-only: never offer edit actions. Also block system Speak
        // (we provide our own TTS via VoiceOutputPlayer).
        let blocked: Set<String> = ["paste:", "cut:", "delete:", "_addShortcut:",
                                     "_speak:", "_accessibilitySpeak:"]
        let actionName = NSStringFromSelector(action)
        if actionName.contains("speak") || actionName.contains("Speak") { return false }
        if blocked.contains(actionName) { return false }
        // iOS 16: a table cell that lays out an inline NSTextAttachment with a
        // transparent placeholder image makes UIKit add system "Copy Image" /
        // "Save to Camera Roll" / "Share Image" items — with a black preview,
        // since the placeholder is 1×1 transparent. Copying that is meaningless
        // (the real action is "Copy Table Image"). Filter the system image
        // selectors so only the text/table actions remain. iOS 17+ uses
        // UIEditMenuInteraction and doesn't surface these. Mirrors the same
        // guard in SelectableMarkdownTextView.canPerformAction.
        if actionName.localizedCaseInsensitiveContains("image") {
            return false
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func copy(_ sender: Any?) {
        guard selectedRange.length > 0 else { return }
        UIPasteboard.general.string = SelectionTextExpander.expand(textStorage, in: selectedRange, includeCode: true)
    }

    @objc func copyTable() {
        copyTableAction?()
    }

    @objc func copyTableImage() {
        copyTableImageAction?()
    }

    @objc func readSelectedAloud() {
        guard selectedRange.length > 0 else { return }
        let snippet = SelectionTextExpander.expand(textStorage, in: selectedRange, includeCode: true)
        VoiceOutputPlayer.shared.stopAll()
        Self.activateReadAloudState()
        VoiceOutputPlayer.shared.enqueueSegmented(snippet, sessionId: VoiceOutputPlayer.manualOwnerId)
    }

    @objc func readAllAloud() {
        VoiceOutputPlayer.shared.stopAll()
        Self.activateReadAloudState()
        let full = NSRange(location: 0, length: textStorage.length)
        let snippet = SelectionTextExpander.expand(textStorage, in: full, includeCode: true)
        VoiceOutputPlayer.shared.enqueueSegmented(snippet, sessionId: VoiceOutputPlayer.manualOwnerId)
    }

    /// Menu-triggered read-aloud bypasses AIChatViewModel's reply-TTS flow, so
    /// mirror `readReplyFromStart`'s pre-flight here: force the global
    /// read-replies switch ON (runtime state + persisted pref, un-muting if
    /// needed) and push "reading" to the capsule — via the active chat VM when
    /// one is registered, else directly on the global state object.
    static func activateReadAloudState() {
        // [T-tts-external-pause-stuck] Explicit read-aloud overrides a leftover
        // external-audio pause (see VoiceOutputPlayer.clearPauseForExplicitReadAloud).
        VoiceOutputPlayer.shared.clearPauseForExplicitReadAloud()
        let state = VoiceOutputState.shared
        if !state.isEnabled { state.isEnabled = true }   // didSet persists to prefs
        if state.isMuted { state.isMuted = false }
        if let vm = state.activeController as? AIChatViewModel {
            vm.isReadingAloud = true
            vm.speechPaused = false
            vm.syncSpeechStateToGlobal(registerActive: true)
        } else {
            state.syncState(reading: true, paused: false,
                            speed: VoiceOutputPreferences.speedMultiplier)
        }
    }

    /// Same as SelectableMarkdownTextView.addSelectionToChatInput — posts a
    /// `chatInputAppendRequested` notification with the selected cell text.
    /// AIChatView listens and routes to `AIChatViewModel.appendToInputText`.
    @objc func addSelectionToChatInput(_ sender: Any?) {
        guard selectedRange.length > 0 else { return }
        // [T-selection-add-to-input-attachments] Cells can hold inline math
        // attachments; expand them instead of passing a bare U+FFFC.
        let snippet = SelectionTextExpander.expand(attributedText ?? NSAttributedString(),
                                                   in: selectedRange, includeCode: true)
        NotificationCenter.default.post(
            name: .chatInputAppendRequested,
            object: nil,
            userInfo: ["text": snippet]
        )
        resignFirstResponder()
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        // Build ONE inline menu so the order is explicit and stable, then insert
        // it after the system edit menu. Desired order (top→bottom):
        //   Add to Chat Input  →  Copy Table  →  Copy Table Image
        // i.e. the high-frequency "Add to Chat Input" sits first, with the table
        // copy actions after it. [T-ios-copy-table-menu-order]
        var children: [UICommand] = []
        if selectedRange.length > 0 {
            children.append(
                UICommand(
                    title: AppLocalized("Add to Chat Input"),
                    image: PsycheIcon.uiImage(for: "text.insert", pointSize: 18),
                    action: #selector(addSelectionToChatInput(_:))
                )
            )
        }
        if copyTableAction != nil {
            children.append(
                UICommand(
                    title: AppLocalized("Copy Table"),
                    image: PsycheIcon.uiImage(for: "tablecells", pointSize: 18),
                    action: #selector(copyTable)
                )
            )
            // [T-ios-copy-table-image] Offer copying the whole table as an image.
            if copyTableImageAction != nil {
                children.append(
                    UICommand(
                        title: AppLocalized("Copy Table Image"),
                        image: PsycheIcon.uiImage(for: "tablecells.badge.ellipsis", pointSize: 18),
                        action: #selector(copyTableImage)
                    )
                )
            }
        }
        // TTS actions — read selected or read all via VoiceOutputPlayer.
        if selectedRange.length > 0 {
            children.append(
                UICommand(
                    title: AppLocalized("Read Selected Aloud"),
                    image: PsycheIcon.uiImage(for: "speaker.wave.2", pointSize: 17),
                    action: #selector(readSelectedAloud)
                )
            )
        }
        children.append(
            UICommand(
                title: AppLocalized("Read All Aloud"),
                image: PsycheIcon.uiImage(for: "play.circle", pointSize: 17),
                action: #selector(readAllAloud)
            )
        )
        // Remove system Speak menu if present.
        builder.remove(menu: .speech)
        let menu = UIMenu(title: "", options: .displayInline, children: children)
        builder.insertSibling(menu, afterMenu: .standardEdit)
    }

    @available(iOS 17.0, *)
    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard let url = MessageHighlightMark.link(for: textItem, in: textView), let onOpenURL else { return defaultAction }
        let range = textItem.range
        return UIAction { [weak textView] _ in
            MessageLinkTarget.anchored(in: textView, range: range) { onOpenURL(url) }
        }
    }

    @available(iOS 17.0, *)
    func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
        guard let url = MessageHighlightMark.link(for: textItem, in: textView), let onOpenURL else {
            return UITextItem.MenuConfiguration(preview: nil, menu: defaultMenu)
        }
        let menu = MessageLinkTarget.longPressMenu(for: url) { onOpenURL(url) }
        return UITextItem.MenuConfiguration(preview: nil, menu: menu)
    }

    func textView(_ textView: UITextView, shouldInteractWith URL: URL, in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
        if let onOpenURL {
            MessageLinkTarget.anchored(in: textView, range: characterRange) { onOpenURL(URL) }
            return false
        }
        return true
    }
}

/// Lightweight UILabel used for table cells without links.
/// On long-press the label is swapped out for a UITextView so the user can select text,
/// then swapped back when the selection is dismissed — keeping the steady-state cost
/// at ~1-2 KB instead of ~35 KB per UITextView.
final class TableCellLabel: UILabel, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    /// The attributed string to hand off to the UITextView when activated.
    var selectableAttributedText: NSAttributedString?
    /// Closure that copies the entire parent table. Set during `makeView`.
    var copyTableAction: (() -> Void)?
    /// [T-ios-copy-table-image] Closure that copies the full table as a PNG image.
    var copyTableImageAction: (() -> Void)?
    /// Currently promoted UITextView (if any). Kept to clean up on dealloc/reuse.
    private weak var activeTextView: TableCellTextView?
    /// Window-level tap gesture used to dismiss the promoted text view.
    private var dismissTap: UITapGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = true
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        lp.minimumPressDuration = 0.4
        addGestureRecognizer(lp)

        // Double-tap selects the cell text and shows the edit menu — mirrors
        // the long-press and right-click flows so users on iPad without a
        // trackpad can reach Copy quickly.
        let dt = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        dt.numberOfTapsRequired = 2
        addGestureRecognizer(dt)

        // Right-click (external mouse / trackpad secondary) promotes the cell
        // to a selectable UITextView so the native edit menu can appear.
        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        removeDismissTap()
        activeTextView?.removeFromSuperview()
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        promoteToTextView()
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        promoteToTextView()
    }

    // MARK: UIContextMenuInteractionDelegate

    /// Right-click (external mouse / trackpad) promotes the cell to a
    /// selectable UITextView with its text already selected — matching the
    /// long-press flow. Returning nil suppresses UIKit's default context menu
    /// so UITextView's native edit menu (Copy / Look Up / etc.) takes over.
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        promoteToTextView()
        return nil
    }

    /// Replace this label with a selectable UITextView and immediately activate selection.
    private func promoteToTextView() {
        guard let parent = superview, activeTextView == nil else { return }

        let tv = TableCellTextView()
        tv.isEditable = false
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainer.lineFragmentPadding = 0
        tv.attributedText = selectableAttributedText ?? attributedText

        // Give the text view a taller frame than the label so the selection
        // handles have enough touch area. Vertically pad around the text so
        // the content stays visually centered at the label's original position.
        let extraPad: CGFloat = 12
        tv.frame = CGRect(
            x: frame.origin.x,
            y: frame.origin.y - extraPad,
            width: frame.width,
            height: frame.height + extraPad * 2
        )
        tv.textContainerInset = UIEdgeInsets(top: extraPad, left: 0, bottom: extraPad, right: 0)

        // When the user taps away or the copy menu closes, the text view resigns
        // first responder. Swap back to the lightweight label at that point.
        tv.onResignFirstResponder = { [weak self] in
            self?.demoteTextView()
        }

        // Pass through the "Copy Table" action so it appears in the edit menu.
        tv.copyTableAction = copyTableAction
        tv.copyTableImageAction = copyTableImageAction

        activeTextView = tv
        isHidden = true
        parent.addSubview(tv)

        // Register the custom menu items, then select all and show the menu.
        // Order matches buildMenu: Add to Chat Input → Copy Table → Copy Table
        // Image. [T-ios-copy-table-menu-order]
        UIMenuController.shared.menuItems = [
            UIMenuItem(title: AppLocalized("Add to Chat Input"), action: #selector(TableCellTextView.addSelectionToChatInput(_:))),
            UIMenuItem(title: AppLocalized("Copy Table"), action: #selector(TableCellTextView.copyTable)),
            // [T-ios-copy-table-image]
            UIMenuItem(title: AppLocalized("Copy Table Image"), action: #selector(TableCellTextView.copyTableImage)),
        ]

        // Select all text after a run-loop turn so TextKit finishes layout.
        DispatchQueue.main.async { [weak self, weak tv] in
            guard let tv else { return }
            tv.becomeFirstResponder()
            tv.selectedRange = NSRange(location: 0, length: tv.attributedText?.length ?? 0)

            // Show the edit menu over the text view.
            UIMenuController.shared.showMenu(from: tv, rect: tv.bounds)

            // Install the dismiss-tap after a short delay so it doesn't
            // immediately interfere with the menu presentation.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.installDismissTap()
            }
        }
    }

    /// Adds a tap recognizer to the window so that tapping *anywhere* outside
    /// the edit menu dismisses the promoted text view.
    private func installDismissTap() {
        guard let window = activeTextView?.window, dismissTap == nil else { return }
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleDismissTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        window.addGestureRecognizer(tap)
        dismissTap = tap
    }

    private func removeDismissTap() {
        if let tap = dismissTap {
            tap.view?.removeGestureRecognizer(tap)
            dismissTap = nil
        }
    }

    @objc private func handleDismissTap(_ gesture: UITapGestureRecognizer) {
        // Let the text view resign naturally — this triggers demoteTextView()
        // via onResignFirstResponder. Calling demoteTextView() directly here
        // would remove the text view before a menu action (e.g. Copy) completes.
        activeTextView?.resignFirstResponder()
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // Don't let the dismiss tap fire while the edit menu is visible —
        // otherwise it kills the text view before Copy can execute.
        if gestureRecognizer === dismissTap, UIMenuController.shared.isMenuVisible {
            return false
        }
        return true
    }

    /// Remove the promoted UITextView and show the label again.
    private func demoteTextView() {
        removeDismissTap()
        activeTextView?.onResignFirstResponder = nil
        activeTextView?.removeFromSuperview()
        activeTextView = nil
        isHidden = false
        UIMenuController.shared.menuItems = nil
    }
}
