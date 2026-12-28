import SwiftUI
import UIKit

private final class RoomScrollView: UIScrollView {
    var layoutRows: (() -> Void)?
    var onLeaveWindow: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { onLeaveWindow?() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutRows?()
    }
}

/// Lay out the visible window around a stable message. A row is measured with
/// the same hosting controller that draws it, before any frame is assigned.
/// Only offscreen, never-mounted rows contribute estimates to the scroll range.
struct RoomTranscript<Row: Identifiable & Equatable, Style: Equatable, Content: View>: UIViewControllerRepresentable {
    let rows: [Row]
    let style: Style
    let top: CGFloat
    let bottom: CGFloat
    let jump: Int
    let indicator: ChatScrollIndicator.Source
    let composerPanel: ComposerAttachmentPanel
    @Binding var away: Bool
    let atLatestPage: Bool
    let isBotReply: (Row) -> Bool
    var historyTarget: String? = nil
    var onReachEdge: (Bool) -> Void = { _ in }
    @ViewBuilder let row: (Row) -> Content

    func makeUIViewController(context: Context) -> Timeline {
        let controller = Timeline()
        controller.loadViewIfNeeded()
        controller.viewport.composer = composerPanel
        controller.attach(indicator)
        return controller
    }

    func updateUIViewController(_ controller: Timeline, context: Context) {
        controller.apply(self)
    }

    static func dismantleUIViewController(_ controller: Timeline, coordinator: ()) {
        controller.detach()
    }

    final class Timeline: UIViewController, UIScrollViewDelegate {
        private struct RowBody: View {
            let content: Content
            let width: CGFloat
            let resized: (CGSize) -> Void

            var body: some View {
                content
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: width, alignment: .topLeading)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { resized($0) }
            }
        }

        private final class Entry {
            let row: Row
            var index: Int = 0
            var height: CGFloat?
            var pending: CGFloat?
            var host: UIHostingController<RowBody>?
            var generation: UInt = 0

            init(_ row: Row) { self.row = row }
        }

        let viewport = ConversationViewport()
        private let scroll = RoomScrollView()
        private var model: RoomTranscript?
        private var entries: [Entry] = []
        private var mounted: [Row.ID: Entry] = [:]
        /// Prefix heights for a binary search on a fling or a thumb drag.
        private var starts: [CGFloat] = [0]
        private var layoutWidth: CGFloat = 0
        private var position = RoomScrollPosition()
        private var anchor: (id: Row.ID, screenY: CGFloat)?
        private var centerTarget: Int?
        private var displayedTarget: String?
        private var visibleFirst: Row.ID?
        private var visibleLast: Row.ID?
        private var scrubbing = false
        private var interacting: Bool { scroll.isTracking || scroll.isDragging || scroll.isDecelerating || scrubbing }
        private var adjusting = false
        private var lastAway = false
        private var followingBeforeDrag = true
        private var changedByPan = false
        private let jumpAnimator = ConversationScrollAnimator()
        private var pendingArrival: ConversationArrival<Row.ID>?

        private var mountedRows: [ConversationArrival<Row.ID>.Row] {
            mounted.compactMap { id, entry in
                guard let view = entry.host?.viewIfLoaded else { return nil }
                return (id, view)
            }
        }

        private func captureArrival(from previous: RoomTranscript?, to next: RoomTranscript) -> ConversationArrival<Row.ID>? {
            guard let previous, previous.atLatestPage, next.atLatestPage,
                  position.followsBottom, !interacting, !jumpAnimator.isRunning,
                  let tail = previous.rows.last?.id, next.rows.last?.id != tail,
                  let last = next.rows.lastIndex(where: { $0.id == tail }) else { return nil }
            let added = next.rows.dropFirst(last + 1)
            guard !added.isEmpty, added.allSatisfy(next.isBotReply) else { return nil }
            return ConversationArrival(incoming: Set(added.map(\.id)), mounted: mountedRows, in: scroll)
        }

        override func loadView() {
            view = viewport
            viewport.install(scroll)
            scroll.backgroundColor = .clear
            scroll.delegate = self
            scroll.keyboardDismissMode = .interactive
            scroll.contentInsetAdjustmentBehavior = .never
            scroll.alwaysBounceVertical = true
            if #available(iOS 26.0, *) {
                scroll.topEdgeEffect.isHidden = true
                scroll.bottomEdgeEffect.isHidden = true
            }
            scroll.layoutRows = { [weak self] in self?.layoutRows() }
            scroll.onLeaveWindow = { [weak self] in self?.jumpAnimator.cancel() }
        }

        func attach(_ source: ChatScrollIndicator.Source) {
            source.onScrub = { [weak self] in self?.scrubbed() }
            source.onScrubEnd = { [weak self] in self?.endScrub() }
            source.scrollView = scroll
        }

        func detach() {
            viewport.stopFollowing()
            jumpAnimator.cancel()
            scroll.layoutRows = nil
            scroll.onLeaveWindow = nil
            scroll.delegate = nil
            if let source = model?.indicator, source.scrollView === scroll {
                source.scrollView = nil
                source.onScrub = nil
                source.onScrubEnd = nil
            }
            for entry in mounted.values { unmount(entry) }
            mounted.removeAll()
            model = nil
        }

        func apply(_ next: RoomTranscript) {
            let wantsJump = model != nil && model?.jump != next.jump
            if wantsJump, let old = model?.rows, old.first?.id != next.rows.first?.id,
               let last = old.last, !next.rows.contains(where: { $0.id == last.id }) {
                // Snapshot the outgoing hosts before a disjoint page unmounts
                // them. Lay out only the new bottom window behind the snapshot.
                startJump(replacingContent: { [weak self] in
                    guard let self else { return }
                    self.position = RoomScrollPosition()
                    self.updateRows(next, wantsJump: true)
                })
                return
            }
            if wantsJump { position.showHistoryTarget() }
            updateRows(next, wantsJump: wantsJump)
            if wantsJump {
                scroll.layoutIfNeeded()
                startJump()
            }
        }

        private func updateRows(_ next: RoomTranscript, wantsJump: Bool) {
            let previous = model
            let styleChanged = previous?.style != next.style
            let targetChanged = previous?.historyTarget != next.historyTarget
            let rowsChanged = styleChanged || targetChanged || previous?.rows != next.rows
            let insets = UIEdgeInsets(top: next.top, left: 0, bottom: next.bottom, right: 0)
            if wantsJump || targetChanged || styleChanged {
                pendingArrival = nil
            } else if rowsChanged, let arrival = captureArrival(from: previous, to: next) {
                pendingArrival = arrival
            }
            model = next
            guard rowsChanged || wantsJump || scroll.contentInset != insets else { return }

            if rowsChanged {
                // Capture before remapping indices. A changed neighbor, divider
                // or portrait invalidates the affected geometry, even at equal count.
                if anchor == nil { anchor = readingAnchor() }
                // Ordinary replies append or replace the tail. Only build an
                // ID map when a page is prepended, removed or reordered.
                let aligned = entries.count <= next.rows.count &&
                    entries.indices.allSatisfy { entries[$0].row.id == next.rows[$0].id }
                let old = aligned || styleChanged ? [:] : Dictionary(uniqueKeysWithValues: entries.map { ($0.row.id, $0) })
                entries = next.rows.enumerated().map { i, row in
                    let prior = aligned && i < entries.count ? entries[i] : old[row.id]
                    if !styleChanged, let prior, prior.row == row,
                       !targetChanged || (String(describing: row.id) != previous?.historyTarget
                                         && String(describing: row.id) != next.historyTarget) {
                        prior.index = i
                        return prior
                    }
                    let entry = Entry(row)
                    entry.index = i
                    return entry
                }
                for (id, entry) in mounted where !entries.indices.contains(entry.index) || entries[entry.index] !== entry {
                    unmount(entry)
                    mounted[id] = nil
                }
                rebuildOffsets()
                centerTarget = nil
                if !wantsJump, let target = next.historyTarget, displayedTarget != target,
                   let index = entries.firstIndex(where: { String(describing: $0.row.id) == target }) {
                    jumpAnimator.cancel()
                    centerTarget = index
                    position.showHistoryTarget()
                    updateJumpButton()
                }
                if next.historyTarget == nil { displayedTarget = nil }
            }
            if wantsJump { centerTarget = nil }
            if scroll.contentInset != insets {
                adjusting = true
                scroll.contentInset = insets
                adjusting = false
            }
            scroll.setNeedsLayout()
        }

        private func rebuildOffsets(from first: Int = 0) {
            if starts.count != entries.count + 1 {
                starts = Array(repeating: 0, count: entries.count + 1)
            }
            for i in first..<entries.count {
                starts[i + 1] = starts[i] + (entries[i].height ?? 96)
            }
        }

        private func index(at y: CGFloat) -> Int {
            var low = 0
            var high = entries.count
            while high - low > 1 {
                let mid = (low + high) / 2
                if starts[mid] <= y { low = mid } else { high = mid }
            }
            return low
        }

        private func readingAnchor() -> (id: Row.ID, screenY: CGFloat)? {
            guard !entries.isEmpty, layoutWidth > 0 else { return nil }
            let offset = scroll.contentOffset.y
            let i = index(at: offset + scroll.contentInset.top)
            return (entries[i].row.id, starts[i] - offset)
        }

        private func mount(_ entry: Entry, model: RoomTranscript) {
            guard entry.host == nil else { return }
            let width = layoutWidth
            let generation = entry.generation
            let body = RowBody(content: model.row(entry.row), width: width) { [weak self, weak entry] size in
                guard let self, let entry, entry.generation == generation, entry.host != nil,
                      abs(size.width - width) < 0.5, size.height.isFinite, size.height > 0 else { return }
                // Async media and Markdown may settle after the first fit. Keep
                // the last observation, not the frame of the container.
                let height = ceil(size.height)
                entry.pending = height == entry.height ? nil : height
                if entry.pending != nil { self.scroll.setNeedsLayout() }
            }
            let host = UIHostingController(rootView: body)
            entry.host = host
            mounted[entry.row.id] = entry
            if #available(iOS 16.4, *) { host.safeAreaRegions = [] }
            addChild(host)
            host.view.backgroundColor = .clear
            host.view.frame = CGRect(x: 0, y: 0, width: width, height: entry.height ?? 0)
            scroll.addSubview(host.view)
            host.didMove(toParent: self)
            if entry.height == nil {
                let size = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
                if size.height.isFinite, size.height >= 0 { entry.height = max(1, ceil(size.height)) }
            }
        }

        private func unmount(_ entry: Entry) {
            guard let host = entry.host else { return }
            entry.generation &+= 1
            entry.host = nil
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }

        private func layoutRows() {
            let viewport = scroll.bounds
            guard !adjusting, viewport.width > 1, viewport.height > 1, let model else { return }
            adjusting = true
            defer { adjusting = false }
            guard !entries.isEmpty else {
                scroll.contentSize = .zero
                anchor = nil
                visibleFirst = nil
                visibleLast = nil
                return
            }

            let insets = scroll.contentInset
            let follow = position.followsBottom && !interacting
            let focus: Int, screenY: CGFloat
            if let anchor, let row = entries.firstIndex(where: { $0.row.id == anchor.id }) {
                focus = row
                screenY = anchor.screenY
            } else {
                focus = index(at: viewport.minY + insets.top)
                screenY = starts[focus] - viewport.minY
            }
            anchor = nil
            let minimum = -insets.top
            let previousMax = max(minimum, scroll.contentSize.height + insets.bottom - viewport.height)
            // Preserve native rubber-banding at either edge. During a drag we
            // compensate only for height changes before the reading position.
            let overscroll = interacting ? viewport.minY - min(previousMax, max(minimum, viewport.minY)) : 0

            var firstChanged = entries.count
            if layoutWidth != viewport.width {
                for entry in mounted.values { unmount(entry) }
                mounted.removeAll(keepingCapacity: true)
                layoutWidth = viewport.width
                for entry in entries {
                    entry.height = nil
                    entry.pending = nil
                }
                firstChanged = 0
            } else {
                for entry in mounted.values {
                    if let height = entry.pending {
                        entry.pending = nil
                        if entry.height != height {
                            entry.height = height
                            firstChanged = min(firstChanged, entry.index)
                        }
                    }
                }
            }
            if firstChanged < entries.count { rebuildOffsets(from: firstChanged) }

            let padding = min(320, max(120, viewport.height * 0.32))
            var range: ClosedRange<Int>
            var y: CGFloat
            // Expand the window if short rows expose more content. A pass
            // repeats only after measuring a previously unmeasured message.
            repeat {
                let maximum = max(minimum, starts[entries.count] + insets.bottom - viewport.height)
                if let target = centerTarget {
                    let center = (viewport.height + insets.top - insets.bottom) / 2
                    y = min(maximum, max(minimum, (starts[target] + starts[target + 1]) / 2 - center))
                } else if follow {
                    y = maximum
                } else {
                    y = min(maximum, max(minimum, starts[focus] - screenY - overscroll)) + overscroll
                }
                range = index(at: y - padding)...index(at: y + viewport.height + padding)
                firstChanged = entries.count
                var remaining = viewport.height + padding - insets.bottom
                for step in 0..<range.count {
                    // Open long conversations from the newest message. A
                    // single tall reply can fill the viewport on its own.
                    let i = follow ? range.upperBound - step : range.lowerBound + step
                    let entry = entries[i]
                    if entry.host == nil {
                        let prior = entry.height
                        mount(entry, model: model)
                        if entry.height != prior { firstChanged = min(firstChanged, i) }
                    }
                    if follow {
                        remaining -= entry.height ?? 96
                        if remaining <= 0, firstChanged < entries.count { break }
                    }
                }
                if firstChanged < entries.count { rebuildOffsets(from: firstChanged) }
            } while firstChanged < entries.count
            if centerTarget != nil {
                displayedTarget = model.historyTarget
                centerTarget = nil
            }

            UIView.performWithoutAnimation {
                for (id, entry) in mounted where !range.contains(entry.index) {
                    unmount(entry)
                    mounted[id] = nil
                }
                let size = CGSize(width: layoutWidth, height: starts[entries.count])
                if scroll.contentSize != size { scroll.contentSize = size }
                if abs(scroll.bounds.minY - y) > 0.01 { scroll.bounds.origin.y = y }
                for i in range {
                    let frame = CGRect(x: 0, y: starts[i], width: layoutWidth, height: starts[i + 1] - starts[i])
                    if let host = entries[i].host, host.view.frame != frame { host.view.frame = frame }
                }
            }
            if let arrival = pendingArrival {
                pendingArrival = nil
                if follow { arrival.animate(mountedRows, in: scroll) }
            }
            notifyEdges(top: y, bottom: y + viewport.height)
        }

        private func notifyEdges(top: CGFloat, bottom: CGFloat) {
            let first = top < starts[1] ? entries.first?.row.id : nil
            let last = bottom > starts[entries.count - 1] ? entries.last?.row.id : nil
            if let first, first != visibleFirst { requestPage(older: true, id: first) }
            if let last, last != visibleLast { requestPage(older: false, id: last) }
            visibleFirst = first
            visibleLast = last
        }

        private func requestPage(older: Bool, id: Row.ID) {
            DispatchQueue.main.async { [weak self] in
                guard let self, (older ? self.visibleFirst : self.visibleLast) == id else { return }
                self.model?.onReachEdge(older)
            }
        }

        private func resumeFollowing() {
            position = RoomScrollPosition()
            updateJumpButton()
            scroll.setNeedsLayout()
        }

        private func startJump(replacingContent: (() -> Void)? = nil) {
            jumpAnimator.start(in: scroll, replacingContent: replacingContent, destination: { [scroll] in
                max(-scroll.contentInset.top, scroll.contentSize.height + scroll.contentInset.bottom - scroll.bounds.height)
            }, completion: { [weak self] in self?.scroll.setNeedsLayout() })
            // The animation moves the rendered layers. Keep the real rows
            // pinned as the keyboard and composer change height underneath.
            resumeFollowing()
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            if jumpAnimator.isRunning {
                jumpAnimator.cancel()
                userScrolled()
            }
            followingBeforeDrag = position.followsBottom
            changedByPan = false
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !adjusting, !jumpAnimator.isRunning, interacting || UIAccessibility.isVoiceOverRunning else { return }
            if !changedByPan, abs(scroll.panGestureRecognizer.translation(in: scroll).y) > 3 { changedByPan = true }
            userScrolled()
        }

        private func scrubbed() {
            scrubbing = true
            jumpAnimator.cancel()
            userScrolled()
        }

        private func endScrub() {
            scrubbing = false
            scroll.setNeedsLayout()
        }

        private func userScrolled() {
            ChatScrollActivity.noteMoving()
            let distance = scroll.contentSize.height + scroll.contentInset.bottom - scroll.bounds.maxY
            position.userMoved(distanceFromBottom: distance)
            updateJumpButton()
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !changedByPan && followingBeforeDrag { resumeFollowing() }
            if !decelerate { scroll.setNeedsLayout() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scroll.setNeedsLayout() }

        func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
            jumpAnimator.cancel()
            position.userMoved(distanceFromBottom: scroll.contentSize.height - scroll.bounds.height
                               + scroll.contentInset.bottom + scroll.contentInset.top)
            updateJumpButton()
            return true
        }

        private func updateJumpButton() {
            let away = !position.followsBottom
            guard away != lastAway else { return }
            lastAway = away
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastAway == away else { return }
                self.model?.away = away
            }
        }
    }
}
