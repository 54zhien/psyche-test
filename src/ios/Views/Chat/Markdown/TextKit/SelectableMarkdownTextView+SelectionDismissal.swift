//  touchesBegan: a tap outside the selection clears it on the same tap
//  (instead of the first tap being swallowed), and Shift+click extends the
//  selection from the anchor. The anchor is stored in the core file.

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

/// Each list owns one tap recognizer. Observe the selected text before the
/// tap, including selections left visible after UIKit has moved first responder.
/// No window-wide recognizer: edit-menu actions and handles remain UIKit's.
final class ConversationSelectionTap: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    private weak var selected: UITextView?
    private weak var atTouchDown: UITextView?

    init(in list: UIScrollView) {
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(tapped))
        delegate = self
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        list.addGestureRecognizer(self)
    }

    static func track(_ text: UITextView) {
        var ancestor = text.superview
        while let view = ancestor {
            if let list = view as? UIScrollView,
               let tap = list.gestureRecognizers?.first(where: { $0 is ConversationSelectionTap }) as? ConversationSelectionTap {
                tap.selected = text
                return
            }
            ancestor = view.superview
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let selected, selected.selectedRange.length > 0,
              let view, selected.isDescendant(of: view) else { return false }
        atTouchDown = selected
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func tapped() {
        guard let text = atTouchDown, !modifierFlags.contains(.shift),
              let view, text.isDescendant(of: view), let range = text.selectedTextRange,
              !range.isEmpty else { return }
        let point = location(in: text)
        if text.bounds.insetBy(dx: -18, dy: -18).contains(point) {
            for end in [range.start, range.end] {
                if text.caretRect(for: end).insetBy(dx: -18, dy: -18).contains(point) { return }
            }
            if text.selectionRects(for: range).contains(where: { $0.rect.contains(point) }) { return }
        }
        clear(text)
    }

    func dismiss() {
        guard let selected, let view, selected.isDescendant(of: view) else { return }
        clear(selected)
    }

    private func clear(_ text: UITextView) {
        guard let range = text.selectedTextRange, !range.isEmpty else { return }
        (text as? SelectableMarkdownTextView)?.selectionAnchor = nil
        text.selectedTextRange = text.textRange(from: range.start, to: range.start)
        if text.isFirstResponder { text.resignFirstResponder() }
        if selected === text { selected = nil }
    }
}

extension SelectableMarkdownTextView {
    // MARK: Selection Dismissal

    /// Clear text selection on the first tap outside the selected range.
    ///
    /// By default, UITextView (isSelectable=true, isEditable=false) intercepts the
    /// first tap to manipulate the selection, so the outer SwiftUI .onTapGesture
    /// never fires — the user has to tap twice to dismiss the selection and trigger
    /// the parent's tap handler. This override detects a tap outside the current
    /// selection and immediately clears it, then lets the touch propagate normally
    /// so the parent view responds on the same tap.
    ///
    /// When Shift is held (external keyboard), extends the selection from the
    /// anchor to the tap point.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, textStorage.length > 0 else {
            super.touchesBegan(touches, with: event)
            return
        }

        let point = touch.location(in: self)
        let glyphIndex = layoutManager.glyphIndex(for: point, in: textContainer, fractionOfDistanceThroughGlyph: nil)
        guard glyphIndex < layoutManager.numberOfGlyphs else {
            super.touchesBegan(touches, with: event)
            return
        }
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        let isShift = event?.modifierFlags.contains(.shift) == true

        // Tap on a link: always let UITextView handle it so the link-interaction
        // path (primaryActionFor / shouldInteractWith) fires. Otherwise a stale
        // selection from a prior interaction (which survives until SwiftUI
        // recycles the view) would cause the selection-handling branch below to
        // swallow the touch and the link would silently no-op.
        if !isShift,
           charIndex < textStorage.length,
           textStorage.attribute(.link, at: charIndex, effectiveRange: nil) != nil {
            super.touchesBegan(touches, with: event)
            return
        }

        // Shift+click: extend selection from anchor to clicked position.
        if isShift {
            let anchor = selectionAnchor ?? selectedRange.location
            let newStart = min(anchor, charIndex)
            let newEnd = max(anchor, charIndex)
            selectedRange = NSRange(location: newStart, length: newEnd - newStart)
            // Keep the original anchor so further Shift+clicks extend from the same point.
            if selectionAnchor == nil { selectionAnchor = anchor }
            return
        }

        // Non-shift click resets the anchor.
        selectionAnchor = nil

        let sel = selectedRange
        guard sel.length > 0 else {
            super.touchesBegan(touches, with: event)
            return
        }

        // If the tap lands inside or at the edge of the selected range, let UITextView
        // handle it normally (the user may be tapping or dragging a selection handle).
        let selEnd = sel.location + sel.length
        let isInOrAtEdge = NSLocationInRange(charIndex, sel) || charIndex == selEnd

        if isInOrAtEdge {
            super.touchesBegan(touches, with: event)
            return
        }

        // Also check if the touch point is geometrically close to a selection handle.
        let selGlyphRange = layoutManager.glyphRange(forCharacterRange: sel, actualCharacterRange: nil)
        let selRect = layoutManager.boundingRect(forGlyphRange: selGlyphRange, in: textContainer)
        let handleMargin: CGFloat = 44
        if selRect.insetBy(dx: -handleMargin, dy: -handleMargin).contains(point) {
            super.touchesBegan(touches, with: event)
            return
        }

        // Tap is outside the selection — clear it immediately so this single tap
        // also propagates to the parent SwiftUI view as expected.
        selectedRange = NSRange(location: charIndex, length: 0)
        resignFirstResponder()
        // Do NOT call super: we've already cleared the selection and we want the
        // touch to fall through to the scroll view / SwiftUI gesture recognizers.
    }
}
