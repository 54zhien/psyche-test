import UIKit
import os

/// A custom UICollectionViewLayout for the chat message list that maintains
/// cached cell heights across layout invalidation cycles.
///
/// Unlike `UICollectionViewCompositionalLayout`, this layout **never discards
/// cached heights for off-screen cells** during invalidation. This eliminates
/// the contentSize collapse-rebuild cycle that causes scroll jitter and
/// scrollbar flickering during streaming updates.
///
/// Cells self-size via `preferredLayoutAttributesFitting` on first appearance.
/// Once a cell's height is known, it's cached and reused until explicitly
/// invalidated (e.g., the streaming cell changes height).
final class MessageListLayout: UICollectionViewLayout {
    // MARK: - Cross-thread cache protection
    //
    // [T-msglist-layout-cache-race] THREADING MODEL. UIKit invokes `prepare()`,
    // `shouldInvalidateLayout(...)`, `invalidationContext(...)` and the
    // `layoutAttributesFor*` accessors from its async-render/layout thread as
    // well as from main (the crashing Thread 15 in crash-20260722-100621 was
    // SwiftUICore render → CoreFoundation runloop → layout). The main thread
    // writes the caches while a snapshot applies, a cell self-sizes, or the
    // width purge runs. Swift Dictionaries/Sets/Arrays are not safe for that
    // concurrent read+write: a whole-dictionary replacement releases the old
    // heap buffer while the layout thread is reading it → SIGSEGV, and the
    // retain/release churn shows up as the main-thread AttributeGraph /
    // objc_destroyWeak hangs in crash-...-100532.
    //
    // Every mutable cache that both threads touch is therefore read and written
    // only inside `withLayoutCacheLock`. Writers that are main-thread by
    // construction assert it in Debug. prepare() builds the changed rows in a
    // local array, then publishes the complete suffix and height together.
    // A concurrent reader never sees a partially updated layout.
    //
    // Cost: one unfair-lock acquisition per cache lookup in `prepare()` (~a few
    // thousand per full re-flow, sub-millisecond) and O(1) for an array/dictionary
    // value read. Deliberately NOT copied per prepare: a dictionary value copy
    // would share storage and force every subsequent streaming height write to
    // copy-on-write the whole dictionary. Streaming scroll stays allocation-free
    // for the caches.
    // Kept extractable for PsycheTests/Standalone/MessageListLayoutCacheLockTests.swift.
    // BEGIN MessageListLayoutCacheLock
    private var _layoutCacheLock = os_unfair_lock_s()

    @inline(__always)
    private func withLayoutCacheLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(&_layoutCacheLock)
        defer { os_unfair_lock_unlock(&_layoutCacheLock) }
        return body()
    }

    /// Main-thread-by-construction writers use this so Debug catches a caller
    /// that starts dispatching a snapshot/cell-config pass off-main.
    @inline(__always)
    private func assertMainThreadWriter() {
        #if DEBUG
        dispatchPrecondition(condition: .onQueue(.main))
        #endif
    }
    // END MessageListLayoutCacheLock

    /// Default estimated height for cells that haven't been measured yet.
    var estimatedItemHeight: CGFloat = 200

    /// Per-item estimated heights based on content analysis (text length, role, etc.).
    /// These are cheaper than full UIHostingConfiguration rendering but much more
    /// accurate than the single `estimatedItemHeight` constant, reducing the
    /// contentSize error that causes visible blank gaps during fast scrolling.
    private var estimatedHeights: [Int: CGFloat] = [:]

    /// Pre-calculated heights from NSAttributedString.boundingRect() for completed
    /// text blocks. More accurate than estimatedHeights (within ~8px) but cheaper
    /// than full UIHostingConfiguration rendering. Set during snapshot application
    /// for blocks that have a cachedAttributedString.
    private var precalcHeights: [Int: CGFloat] = [:]

    func setEstimatedHeight(_ height: CGFloat, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            // Don't overwrite if we already have a real measured height.
            guard heightCache[index] == nil, estimatedHeights[index] != height else { return }
            estimatedHeights[index] = height
            if precalcHeights[index] == nil { markDirty(from: index) }
        }
    }

    func setPrecalcHeight(_ height: CGFloat, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            // Don't overwrite if we already have a real measured height.
            guard heightCache[index] == nil, precalcHeights[index] != height else { return }
            precalcHeights[index] = height
            markDirty(from: index)
        }
    }

    /// [T-stream-precalc-freeze] Drop a precalc that no longer describes the
    /// row - used for rows of a message that is still growing, whose content
    /// outruns any height computed at snapshot time.
    func clearPrecalcHeight(at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            if precalcHeights.removeValue(forKey: index) != nil, heightCache[index] == nil {
                markDirty(from: index)
            }
        }
    }

    /// Keep measured rows from shrinking during a gesture, including the
    /// gap between finger lift and deceleration. New rows and growing content
    /// can still be measured so their contents fit.
    private var deferringSizes = false
    var deferSelfSizing: Bool {
        get { withLayoutCacheLock { deferringSizes } }
        set { withLayoutCacheLock { deferringSizes = newValue } }
    }

    /// When true, `invalidationContext` will NOT set `contentOffsetAdjustment`.
    /// Used during capture-restore layout flushes where the caller handles
    /// offset preservation manually.
    var suppressContentOffsetAdjustment: Bool = false

    /// Index of the actively streaming cell (set by Coordinator).
    /// Used to skip contentOffsetAdjustment for this cell — its growth
    /// at the bottom edge should not push the user's scroll position.
    /// Item index spans of EVERY assistant message actively receiving content.
    /// [T-stream-hover-earlier-streaming] Historically a single `Int?` for the
    /// LAST assistant message with `index >= si` semantics. But with
    /// queued-turn interrupts more than one message streams at once (an
    /// earlier turn's tool blocks keep flushing output while the newest turn
    /// streams text). Cells of an EARLIER streaming message then counted as
    /// "not streaming" in `isStreamingCell`, so each content flush took the
    /// visible-cell contentOffsetAdjustment below — dragging a hovering
    /// reader's viewport down by the growth delta on every flush ("can't
    /// hover on the earlier streaming message"). Ranges are sorted ascending;
    /// the LAST range keeps the historical open-ended tail semantics.
    ///
    /// THREAD SAFETY: this array is
    /// written on the main thread (applySnapshot) but read from `prepare()` /
    /// `invalidationContext(forPreferredLayoutAttributes:)`, which UIKit +
    /// SwiftUI can invoke on a SECONDARY async-render/layout thread (the
    /// crashing Thread 15 in crash-20260722-100621: SwiftUICore render →
    /// CoreFoundation runloop → layout). A Swift `Array` is a value type but
    /// its heap backing buffer is NOT safe for concurrent read+write: a
    /// full-array replacement on main while a background layout iterates it
    /// (`.contains`, `index >=`) races the buffer's release, dereferencing
    /// freed memory → SIGSEGV, and the retain/release churn shows up as the
    /// main-thread AttributeGraph/objc_destroyWeak hangs in crash-...-100532.
    /// The old `Int?` was immune (trivial value; a torn read is at worst a
    /// stale Int). Guard every access with an unfair lock so reads copy a
    /// consistent snapshot and the write is atomic w.r.t. those reads.
    /// [T-user-ask-toggle-drift] Item whose top must stay put while the user
    /// expands or collapses it in place (set by the Coordinator for a moment
    /// around a user toggle). The visible-cell compensation below would
    /// otherwise turn its growth into "content below stays, cell grows
    /// upward". Read from `invalidationContext`, which can run off-main, so
    /// it shares `_streamingLock`.
    private var _topAnchoredIndex: Int?
    var topAnchoredIndex: Int? {
        get {
            os_unfair_lock_lock(&_streamingLock)
            defer { os_unfair_lock_unlock(&_streamingLock) }
            return _topAnchoredIndex
        }
        set {
            os_unfair_lock_lock(&_streamingLock)
            _topAnchoredIndex = newValue
            os_unfair_lock_unlock(&_streamingLock)
        }
    }

    private var _streamingCellRanges: [Range<Int>] = []
    private var _streamingLock = os_unfair_lock_s()

    var streamingCellRanges: [Range<Int>] {
        get {
            os_unfair_lock_lock(&_streamingLock)
            defer { os_unfair_lock_unlock(&_streamingLock) }
            return _streamingCellRanges
        }
        set {
            os_unfair_lock_lock(&_streamingLock)
            _streamingCellRanges = newValue
            os_unfair_lock_unlock(&_streamingLock)
        }
    }

    /// Compat signal for "is anything streaming right now" (grow-animation
    /// gate in MessageListInfrastructure). Reads as the tail streaming
    /// message's first item, matching the old single-index meaning.
    var streamingCellIndex: Int? {
        os_unfair_lock_lock(&_streamingLock)
        defer { os_unfair_lock_unlock(&_streamingLock) }
        return _streamingCellRanges.last?.lowerBound
    }

    /// True while the list is auto-scroll-pinned to the bottom (scrollMode ==
    /// .autoScrolling), set by the Coordinator. When pinned, a streaming cell's
    /// growth SHOULD adjust the content offset by the growth delta — that keeps
    /// the bottom edge of the content glued to the viewport bottom IN THE SAME
    /// layout pass, so newly streamed lines rise smoothly from the bottom
    /// instead of the content snapping taller and an after-the-fact scroll
    /// chasing it ("grow-then-catch-up" jitter). In browse mode this stays
    /// false and streaming growth must NOT push the user's position.
    /// [T-ios-stream-natural-transitions]
    var isAutoScrollPinning: Bool = false

    /// Vertical spacing between cells.
    var itemSpacing: CGFloat = 0

    // Each snapshot publishes both spacing sets together. A snapshot that
    // reconfigures cells without changing grouping preserves the valid prefix.
    private var _turnSpacingAfterIndices: Set<Int> = []
    private var joinedBubbleIndices: Set<Int> = []

    func setRowSpacing(joinedAfter: Set<Int>, turnsAfter: Set<Int>) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            guard joinedBubbleIndices != joinedAfter || _turnSpacingAfterIndices != turnsAfter else { return }
            joinedBubbleIndices = joinedAfter
            _turnSpacingAfterIndices = turnsAfter
            markAllDirty()
        }
    }

    /// Cached heights keyed by item index. Persists across invalidation cycles.
    private var heightCache: [Int: CGFloat] = [:]

    /// Indices where GeometryReader has reported a precise height.
    /// When set, UIKit self-sizing (`preferredLayoutAttributesFitting`)
    /// is completely ignored for that index — GeometryReader is the
    /// single source of truth.  This breaks the oscillation loop where
    /// GeometryReader and UIKit disagree (e.g. empty footer: GR=4pt,
    /// UIKit=157pt due to invisible .sheet/.contextMenu modifiers).
    private var geometryReaderConfirmed: Set<Int> = []

    /// [T-ios-scroll-decel-height-drift] Real measured heights keyed by a
    /// stable content key (messageId+blockId), NOT by item index. The
    /// index-keyed `heightCache` is the live source of truth, but it is keyed
    /// by position: when the Coordinator rebuilds estimates for a fresh
    /// snapshot (or a cell that was never on-screen scrolls into view) the
    /// per-index entry can be absent, so the cell lands at its rough
    /// `estimatedHeights` value and then jumps to the real height on first
    /// self-size — the decel "settle jitter" we instrumented. This map
    /// remembers the last real height UIKit measured for a given content key
    /// (paired with the width it was measured at) so the Coordinator can seed
    /// `precalcHeight` with a near-exact value on re-entry. NO measurement is
    /// performed here — we only cache the height UIKit already computed in
    /// `invalidationContext`, so this cannot reintroduce the historical
    /// sizeThatFits→fillLayoutHole typesetter feedback loop (01939f73 /
    /// 34143a73). Cleared with the index caches on session change.
    private var measuredHeightByContentKey: [String: (height: CGFloat, width: CGFloat)] = [:]

    /// Index → content key for the current snapshot, set by the Coordinator
    /// during snapshot application. Lets `invalidationContext` (which only
    /// knows the item index) write the measured height back under the stable
    /// content key.
    private var contentKeyByIndex: [Int: String] = [:]

    // Reflow only needs plain geometry. Materialize UIKit objects lazily for
    // the requested rows and keep a bounded working set for repeated queries.
    private var itemFrames: [CGRect] = []
    private struct CachedAttributes {
        let index: Int
        let frame: CGRect
        let value: UICollectionViewLayoutAttributes
    }
    private var recentAttributes = [CachedAttributes?](repeating: nil, count: 128)

    /// Total content height (sum of all item heights).
    private var totalHeight: CGFloat = 0

    /// [T-new-session-first-block-jump] Net height change self-sizing has
    /// reported since the last `prepare()`, so `totalHeight` plus this is the
    /// content height those corrections produce, before the next re-flow.
    private var heightDeltaSincePrepare: CGFloat = 0

    // Protected by _layoutCacheLock. Row i owns its height and the gap after
    // it. A change to a footer's hugging policy affects the row above it.
    private var firstDirtyRow = 0
    private var dirtyEnd = Int.max
    private var geometryRevision: UInt = 0
    private var prepareSerial: UInt = 0
    private var preparedWidth: CGFloat = 0
    private var preparedSpacing: CGFloat = 0
    private var preparedEstimate: CGFloat = 0
    private var preparedRanges: [Range<Int>] = []

    private func markDirty(from row: Int) {
        // One row can change the gap carried across its following footer.
        // Beyond that neighbor, only the vertical origin can have changed.
        firstDirtyRow = min(firstDirtyRow, max(0, row))
        dirtyEnd = max(dirtyEnd, max(0, row) + 2)
        geometryRevision &+= 1
    }

    private func markAllDirty() {
        firstDirtyRow = 0
        dirtyEnd = Int.max
        geometryRevision &+= 1
    }

    private func isHuggingFooter(_ index: Int) -> Bool {
        contentKeyByIndex[index]?.hasPrefix("f:") == true && (footerHugByIndex[index] ?? true)
    }

    // MARK: - Core Layout

    override var collectionViewContentSize: CGSize {
        let width = collectionView?.bounds.width ?? 0
        return CGSize(width: width, height: withLayoutCacheLock { totalHeight })
    }

    override func prepare() {
        #if DEBUG
        let t0 = CACurrentMediaTime()
        #endif
        super.prepare()
        guard let cv = collectionView else { return }

        let sectionCount = cv.numberOfSections
        let itemCount = sectionCount > 0 ? cv.numberOfItems(inSection: 0) : 0
        let width = cv.bounds.width
        guard width > 0 else {
            AppLogger(category: "ScrollDiag").info("[ScrollDiag][prepare] SKIP width=0 bounds=\(cv.bounds) itemCount=\(itemCount)")
            return
        }

        let ranges = streamingCellRanges
        let spacing = itemSpacing
        let estimate = estimatedItemHeight
        let start = withLayoutCacheLock { () -> (row: Int, end: Int, y: CGFloat, withheld: Bool, revision: UInt, serial: UInt)? in
            prepareSerial &+= 1
            let reuse = itemFrames.count == itemCount && preparedWidth == width
                && preparedSpacing == spacing && preparedEstimate == estimate && preparedRanges == ranges
            let first = reuse ? min(firstDirtyRow, itemCount) : 0
            if reuse, first == itemCount { return nil }

            // Keep the exact previously published origin. A zero-height footer
            // at the boundary still owes the gap withheld by its predecessor.
            let y = first == 0 ? 0 : itemFrames[first].minY
            let withheld = first > 0 && itemFrames[first - 1].height > 0
                && isHuggingFooter(first) && !Self.isStreamingCell(first, in: ranges)
            return (first, reuse ? min(dirtyEnd, itemCount) : itemCount, y, withheld, geometryRevision, prepareSerial)
        }
        guard let start else { return }

        var y = start.y
        var gapWithheld = start.withheld
        var frames: [CGRect] = []
        frames.reserveCapacity(start.end - start.row)
        for i in start.row..<start.end {
            let isLast = i + 1 == itemCount
            let row = withLayoutCacheLock {
                let height = heightCache[i] ?? precalcHeights[i] ?? estimatedHeights[i]
                return (height: height, hugs: !isLast && isHuggingFooter(i + 1),
                        joined: joinedBubbleIndices.contains(i), newTurn: _turnSpacingAfterIndices.contains(i))
            }
            let h = row.height ?? estimate
            frames.append(CGRect(x: 0, y: y, width: width, height: h))
            y += h
            // Suppress the inter-cell spacing when the NEXT
            // cell is this message's assistantFooter (content key prefix "f:").
            // The footer (meta-info row) should hug the last content block
            // rather than float 8pt below it. Only the block→footer gap is
            // zeroed — every other inter-cell gap (incl. tool-block capsules)
            // keeps its full itemSpacing, so this cannot regress tool spacing.
            // CONTENT-AWARE POLICY (user report 2026-07-21): hug ONLY when the
            // footer shows the quiet meta/usage row (or nothing). Prominent
            // footer content — typing indicator, error banner, resume banner —
            // keeps the full itemSpacing (footerHugByIndex, set by the
            // Coordinator which can see message/vm state). The isStreamingCell
            // check is the timing-robust belt-and-suspenders for the typing
            // indicator: streamingCellRanges updates continuously mid-stream,
            // while the hug flag only refreshes on snapshot applies.
            let nextIsFooter = row.hugs && !Self.isStreamingCell(i + 1, in: ranges)
            // Add trailing spacing unless (a) this is the last cell (no cell
            // follows), (b) the next cell is this message's footer, or (c) this
            // cell is zero-height (an empty text block renders nothing — its
            // trailing gap would double the spacing between its neighbors).
            // [T-ios-empty-textblock-gap]
            // [T-queued-candidate-spacing] ... except an EMPTY hugging footer,
            // which hands on the gap the row above withheld for it: without
            // that, whatever follows it (a queued candidate, the next user
            // bubble) touched the reply. The rule is MessageRowGap.
            y += MessageRowGap.after(height: h, isLast: isLast, nextIsHuggingFooter: nextIsFooter,
                                     gapWithheldBefore: gapWithheld, spacing: spacing)
            if h > 0 && row.joined {
                y += BotBubbleMetrics.joinedSpacing - spacing
            } else if h > 0 && row.newTurn {
                y += PsycheMetrics.Conversation.compactGroupSpacing - spacing
            }
            gapWithheld = nextIsFooter && h > 0
        }
        // Publish one snapshot. A local change moves the unchanged suffix
        // by a single delta without looking up its heights, gaps or footers.
        withLayoutCacheLock {
            guard start.serial == prepareSerial else { return }
            if start.end < itemCount {
                let shift = y - itemFrames[start.end].minY
                itemFrames.replaceSubrange(start.row..<start.end, with: frames)
                if shift != 0 {
                    for index in start.end..<itemCount { itemFrames[index].origin.y += shift }
                    totalHeight += shift
                }
            } else {
                if start.row == 0 {
                    itemFrames = frames
                } else {
                    itemFrames.replaceSubrange(start.row..<itemCount, with: frames)
                }
                totalHeight = y
            }
            preparedWidth = width
            preparedSpacing = spacing
            preparedEstimate = estimate
            preparedRanges = ranges
            if start.revision == geometryRevision {
                firstDirtyRow = itemCount
                dirtyEnd = 0
            }
            heightDeltaSincePrepare = 0
        }
        #if DEBUG
        let elapsed = (CACurrentMediaTime() - t0) * 1000
        let publishedHeight = withLayoutCacheLock { totalHeight }
        ScrollMetricsRecorder.shared.record(
            kind: "prepare", a: Double(itemCount), b: publishedHeight,
            offset: Double(collectionView?.contentOffset.y ?? 0),
            note: String(format: "%.1fms rows=%d", elapsed, start.end - start.row))
        if elapsed >= 5 {
            let (cacheCount, precalcCount, estCount) = withLayoutCacheLock {
                (heightCache.count, precalcHeights.count, estimatedHeights.count)
            }
            AppLogger(category: "ScrollStall").debug("[prepare] #\(start.serial) \(String(format: "%.1f", elapsed))ms items=\(itemCount) totalH=\(String(format: "%.0f", publishedHeight)) cacheHits=\(cacheCount) precalc=\(precalcCount) est=\(estCount)")
        }
        #endif
    }

    private func attributes(at index: Int, frame: CGRect) -> UICollectionViewLayoutAttributes {
        if let entry = withLayoutCacheLock({ recentAttributes[index % recentAttributes.count] }),
           entry.index == index, entry.frame == frame {
            return entry.value
        }
        // Never mutate attributes UIKit may still hold from an earlier pass.
        let value = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
        value.frame = frame
        withLayoutCacheLock {
            let slot = index % recentAttributes.count
            recentAttributes[slot] = CachedAttributes(index: index, frame: frame, value: value)
        }
        return value
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        let frames = withLayoutCacheLock { itemFrames }
        guard !frames.isEmpty else { return nil }
        let margin = min(rect.height * 0.5, 320)
        let first = ChatScrollGeometry.firstVisible(count: frames.count, minY: rect.minY - margin) {
            frames[$0].maxY
        }
        let endY = rect.maxY + margin
        var result: [UICollectionViewLayoutAttributes] = []
        for index in first..<frames.count {
            let frame = frames[index]
            if frame.minY > endY { break }
            result.append(attributes(at: index, frame: frame))
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let index = indexPath.item
        let frame: CGRect? = withLayoutCacheLock {
            itemFrames.indices.contains(index) ? itemFrames[index] : nil
        }
        return frame.map { attributes(at: index, frame: $0) }
    }

    // MARK: - Self-Sizing Support

    /// Only the latest pending shrink for each measured row survives to idle.
    private var deferredHeights: [Int: CGFloat] = [:]

    /// Number of pending deferred heights (for diagnostics).
    var deferredHeightCount: Int { withLayoutCacheLock { deferredHeights.count } }

    /// Commit deferred sizes once the coordinator has captured the reading position.
    func applyDeferredHeights() {
        assertMainThreadWriter()
        #if DEBUG
        var corrections: [(index: Int, old: CGFloat, height: CGFloat, frame: CGRect, key: String, tag: String)] = []
        #endif
        // A newer measurement, changed width or removed row cancels its
        // parked correction. Publish all remaining changes in one transaction.
        withLayoutCacheLock {
            for (index, height) in deferredHeights {
                guard let old = heightCache[index], abs(old - height) > 0.5 else { continue }
                heightCache[index] = height
                markDirty(from: index)
                #if DEBUG
                corrections.append((index, old, height, itemFrames.indices.contains(index) ? itemFrames[index] : .zero,
                                    String(contentKeyByIndex[index]?.prefix(2) ?? ""), metricsTagByIndex[index] ?? ""))
                #endif
            }
            deferredHeights.removeAll(keepingCapacity: true)
        }
        #if DEBUG
        let top = collectionView?.contentOffset.y ?? 0
        let bottom = top + (collectionView?.bounds.height ?? 0)
        for change in corrections {
            let pos = change.frame.maxY <= top ? "above" : (change.frame.minY < bottom ? "inside" : "below")
            ScrollMetricsRecorder.shared.record(kind: "flush", idx: change.index, a: change.old, b: change.height,
                                                key: change.key, pos: pos, offset: top, tag: change.tag)
        }
        #endif
    }

    override func shouldInvalidateLayout(
        forPreferredLayoutAttributes preferredAttributes: UICollectionViewLayoutAttributes,
        withOriginalAttributes originalAttributes: UICollectionViewLayoutAttributes
    ) -> Bool {
        let index = preferredAttributes.indexPath.item
        let preferred = preferredAttributes.size.height
        let original = originalAttributes.size.height

        let delta = abs(preferred - original)
        // New rows need a real height even mid-gesture. Keep a cached row
        // stable on shrink, but let growth through so content isn't clipped.
        // One lock also covers a later measurement cancelling a stale shrink.
        let shouldInvalidate = withLayoutCacheLock {
            if preferred <= original + 0.5 {
                if delta > 0.5, deferringSizes, heightCache[index] != nil, !geometryReaderConfirmed.contains(index) {
                    deferredHeights[index] = preferred
                    return false
                }
            }
            if !deferredHeights.isEmpty { deferredHeights[index] = nil }
            guard delta > 0.5, !geometryReaderConfirmed.contains(index) else { return false }
            return heightCache[index] == nil || delta > 2
        }
        #if DEBUG
        // [ScrollStall] Per-second invalidation summary keyed by idx —
        // identifies cells that flap (re-invalidate repeatedly during scroll).
        if shouldInvalidate {
            // [T-msglist-layout-cache-race] This mutable dictionary was shared by
            // every layout thread; guard it with its own lock (the cache lock is
            // for MessageListLayout instance state, and diagnostics should not
            // lengthen a hot cache critical section).
            var total = 0
            var topStr = ""
            Self.invIdxCountsLock.lock()
            Self.invIdxCounts[index, default: 0] += 1
            let now = CACurrentMediaTime()
            if now - Self.invLastFlush > 1.0 {
                total = Self.invIdxCounts.values.reduce(0, +)
                let top = Self.invIdxCounts.sorted { $0.value > $1.value }.prefix(5)
                topStr = top.map { "idx\($0.key)×\($0.value)" }.joined(separator: " ")
                Self.invIdxCounts.removeAll(keepingCapacity: true)
                Self.invLastFlush = now
            }
            Self.invIdxCountsLock.unlock()
            if total > 0 {
                AppLogger(category: "ScrollStall").debug("[INV] last1s=\(total) cells top: \(topStr)")
            }
        }
        #endif
        return shouldInvalidate
    }
    #if DEBUG
    private static let invIdxCountsLock = NSLock()
    private static var invIdxCounts: [Int: Int] = [:]
    private static var invLastFlush: CFTimeInterval = 0
    #endif

    override func invalidationContext(
        forPreferredLayoutAttributes preferredAttributes: UICollectionViewLayoutAttributes,
        withOriginalAttributes originalAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutInvalidationContext {
        let ctx = super.invalidationContext(
            forPreferredLayoutAttributes: preferredAttributes,
            withOriginalAttributes: originalAttributes
        )

        let index = preferredAttributes.indexPath.item
        let oldHeight = originalAttributes.size.height
        let newHeight = preferredAttributes.size.height
        let delta = newHeight - oldHeight

        let streaming = Self.isStreamingCell(index, in: streamingCellRanges)
        #if DEBUG
        var estimateSrc = "def"
        var contentKey: String?
        var tag = ""
        #endif
        // Publish the new height, its effect on pinning and the reflow decision
        // together. Do not enter the streaming lock from the layout lock.
        let scheduleReflow = withLayoutCacheLock {
            #if DEBUG
            estimateSrc = heightCache[index] != nil ? "cache"
                : (precalcHeights[index] != nil ? "pre" : (estimatedHeights[index] != nil ? "est" : "def"))
            contentKey = contentKeyByIndex[index]
            tag = metricsTagByIndex[index] ?? ""
            #endif
            heightCache[index] = newHeight
            deferredHeights[index] = nil
            markDirty(from: index)
            heightDeltaSincePrepare += delta
            guard abs(delta) > 0.5, !streaming, !pendingFooterReflow else { return false }
            pendingFooterReflow = true
            return true
        }

        #if DEBUG
        if let cv = collectionView {
            let cellTop = originalAttributes.frame.minY
            let viewportTop = cv.contentOffset.y
            let pos = originalAttributes.frame.maxY <= viewportTop ? "above"
                : (cellTop < viewportTop + cv.bounds.height ? "inside" : "below")
            let phase = cv.isDecelerating ? "decel" : (cv.isTracking ? "drag" : "idle")
            ScrollMetricsRecorder.shared.record(
                kind: "inv", idx: index, a: oldHeight, b: newHeight,
                key: contentKey ?? "",
                src: estimateSrc, pos: pos, offset: viewportTop, note: phase,
                tag: tag)
            if cv.isDecelerating, abs(delta) > 2 {
                AppLogger(category: "SettleJitter").info("[SettleJitter][decel-inv] idx=\(index) \(pos) Δ\(String(format: "%+.1f", delta)) (\(String(format: "%.0f", oldHeight))→\(String(format: "%.0f", newHeight))) key=\(contentKey?.prefix(2) ?? "??") src=\(estimateSrc) offset=\(String(format: "%.0f", viewportTop))")
            }
        }
        #endif

        // NOTE: the content-keyed height memo (for scroll-reentry seeding) is
        // written from the cell's own self-size path
        // (SelfSizingCell.preferredLayoutAttributesFitting → recordMeasuredHeight),
        // NOT here. invalidationContext doesn't fire for stable cells during
        // browse/decel and has no streaming-exclusion context, so writing the
        // memo here could capture a mid-stream height. See [T-ios-scroll-decel-height-drift].

        // If the resized cell is above the current viewport, shift the offset
        // so the visible content stays in place.
        // Skip the adjustment while the user is actively scrolling (tracking
        // or decelerating) — UIKit applies contentOffsetAdjustment directly
        // inside the layout cycle, bypassing scrollViewDidScroll, which
        // disrupts the natural deceleration momentum and causes visible jitter.
        if let cv = collectionView, !cv.isTracking, !cv.isDecelerating, !suppressContentOffsetAdjustment {
            let cellTop = originalAttributes.frame.minY
            let cellBottom = originalAttributes.frame.maxY
            let viewportTop = cv.contentOffset.y
            let viewportBottom = viewportTop + cv.bounds.height
            if cellTop < viewportTop && cellBottom <= viewportTop {
                // Cell entirely above viewport — always adjust to keep
                // visible content in place.
                ctx.contentOffsetAdjustment = CGPoint(x: 0, y: delta)
            } else if cellTop >= viewportTop && cellTop < viewportBottom && !streaming
                        && !ToggleAnchorMath.skipsVisibleCompensation(index: index, anchored: topAnchoredIndex) {
                // Cell is visible and NOT the actively streaming cell —
                // adjust offset so content below doesn't jump (e.g. image
                // finished loading and changed the cell's height).
                ctx.contentOffsetAdjustment = CGPoint(x: 0, y: delta)
            } else if streaming && isAutoScrollPinning && delta > 0 {
                // [T-ios-stream-natural-transitions] Actively streaming cell
                // growing at the bottom WHILE pinned to bottom: adjust the
                // offset by the growth delta IN THIS SAME layout pass so the
                // content's bottom edge stays glued to the viewport bottom.
                // The new lines then rise smoothly from the bottom instead of
                // the content snapping taller and the contentSize-KVO scroll
                // chasing it a frame later (the "grow-then-catch-up" jitter).
                // Browse mode keeps the historical skip (isAutoScrollPinning
                // is false), so streaming growth never yanks a reading user.
                //
                // [T-new-session-first-block-jump] Only the part of the growth
                // that pushes the content's bottom past the pin line. Content
                // shorter than the viewport (a new session's first reply) sits
                // at the top with nothing glued to the bottom: adding the full
                // delta pushed the user bubble and reply up by it for one
                // frame, until the bottom pin clamped the offset back to the
                // top limit (offset -116 -> -98 -> -116 on device, an 18pt jump
                // when the first thinking block replaced the typing row).
                let pinLine = viewportTop + cv.bounds.height - cv.adjustedContentInset.bottom
                let (contentHeight, pendingDelta) = withLayoutCacheLock {
                    (totalHeight, heightDeltaSincePrepare)
                }
                let glue = StreamGrowthPin.offsetAdjustment(
                    delta: delta, contentBottomAfter: contentHeight + pendingDelta, pinLine: pinLine)
                if glue > 0 {
                    ctx.contentOffsetAdjustment = CGPoint(x: 0, y: glue)
                }
            }
        }

        // [T-ios-footer-float-firstlayout] UIKit may invalidate only the resized
        // cell, leaving later frames at stale offsets. Reflow nonstreaming height
        // changes on initial layout and while scrolling. Coalesce corrections to
        // one prepare() per run-loop pass to avoid quadratic work.
        if scheduleReflow {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.withLayoutCacheLock { self.pendingFooterReflow = false }
                #if DEBUG
                Self.reflowCount &+= 1
                let now = CACurrentMediaTime()
                if now - Self.reflowLastFlush > 1 {
                    AppLogger(category: "ScrollStall").info("[ReflowGap] last1s coalesced re-flows=\(Self.reflowCount) firstSettle=\(self.suppressContentOffsetAdjustment)")
                    Self.reflowCount = 0
                    Self.reflowLastFlush = now
                }
                #endif
                self.invalidateLayout()
            }
        }

        return ctx
    }

    /// [T-ios-footer-float-firstlayout] Coalescing flag so a burst of first-
    /// layout height corrections triggers a single prepare(), never one per cell.
    private var pendingFooterReflow = false

    #if DEBUG
    private static var reflowCount = 0
    private static var reflowLastFlush: CFTimeInterval = 0
    #endif

    private static func isStreamingCell(_ index: Int, in ranges: [Range<Int>]) -> Bool {
        // Tail streaming message keeps the historical open-ended semantics
        // (`index >= start`): its footer and any late-appended cells count as
        // streaming so growing tail content never takes the offset adjustment.
        if let last = ranges.last, index >= last.lowerBound { return true }
        // Earlier streaming messages (queued-interrupt turns still flushing
        // tool output) match by their exact item span.
        // [T-stream-hover-earlier-streaming]
        return ranges.contains { $0.contains(index) }
    }

    // MARK: - Bounds Change

    // MARK: - Width-change cache purge (debounced)

    /// The width at which the height caches are currently valid. Updated only
    /// when a width change has *settled* (see `scheduleWidthPurge`).
    private var lastSettledWidth: CGFloat = 0

    /// Monotonic token so a newer width change cancels an older pending purge
    /// without needing a cancellable handle (we just ignore stale fires).
    private var widthPurgeToken: UInt = 0

    /// ~1 display frame at 30fps. Long enough that intermediate frames of a
    /// sidebar-collapse / rotation width animation coalesce into a single
    /// purge; short enough that the post-settle re-measure is imperceptible.
    private static let widthSettleDelay: TimeInterval = 0.033

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        // Invalidate when width changes (rotation / sidebar collapse) but not on scroll.
        guard let cv = collectionView else { return false }
        // Skip layout invalidation when the app is backgrounded — UIKit may report
        // transient zero/different bounds during background transitions, which would
        // clear the height cache and cause a brief layout scramble on foreground return.
        if UIApplication.shared.applicationState != .active { return false }

        if newBounds.width != cv.bounds.width && newBounds.width > 0 {
            // [T-ios-ipad-rotate-sidebar-scroll-jank] (issue #31) DO NOT clear
            // the height caches on every frame here. The detail column width
            // ANIMATES during a sidebar collapse (and rotation), so this fires
            // once per animation frame; clearing all caches each time forced
            // every visible cell to re-measure through SwiftUI
            // systemLayoutSizeFitting every frame — a re-measure storm that is
            // the reported scroll jank.
            //
            // Instead: return true so the layout keeps following the animating
            // width using the EXISTING cached heights (cheap — prepare() just
            // re-lays the same heights at the new width), and DEBOUNCE the
            // actual cache purge until the width stops changing for ~1 frame.
            // The single post-settle purge + invalidateLayout() re-measures
            // once at the final width, restoring an exact contentSize — which
            // is what keeps scroll-to-bottom able to reach the true end (the
            // original correctness constraint that motivated clearing the
            // width-dependent precalc/estimated caches).
            scheduleWidthPurge(for: newBounds.width)
            return true
        }
        return false
    }

    /// Debounced width-change cache purge. Each width change cancels any
    /// pending purge (via token) and reschedules; only when the width has been
    /// stable for `widthSettleDelay` do we clear the width-dependent caches and
    /// trigger a single precise re-measure at the settled width.
    private func scheduleWidthPurge(for targetWidth: CGFloat) {
        // [T-msglist-layout-cache-race] The debounce token and settled width are
        // layout-thread state too: shouldInvalidateLayout can arrive on the
        // async-render thread while the debounced block runs on main.
        var token: UInt = 0
        var alreadyValid = false
        withLayoutCacheLock {
            // Already valid at this width (e.g. width animated back to where it
            // started) — nothing to purge.
            if abs(targetWidth - lastSettledWidth) < 0.5 {
                alreadyValid = true
                return
            }
            widthPurgeToken &+= 1
            token = widthPurgeToken
        }
        guard !alreadyValid else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.widthSettleDelay) { [weak self] in
            guard let self else { return }
            // A newer width change superseded this one — let the latest one win.
            guard withLayoutCacheLock({ token == self.widthPurgeToken }) else { return }
            guard let cv = self.collectionView, cv.bounds.width > 0 else { return }
            // Width must have actually settled at the value we scheduled for.
            guard abs(cv.bounds.width - targetWidth) < 0.5 else { return }

            // Clear ALL height caches so cells re-measure at the final width.
            // precalcHeights and estimatedHeights are width-dependent (text
            // wrapping changes at different widths), so they must be cleared
            // too — otherwise prepare() uses stale heights from the old width,
            // producing an incorrect contentSize that prevents scroll-to-bottom
            // from reaching the true end.
            // [T-rotate-scroll-jank] Counts for the log line below, taken
            // before the clear.
            var cleared = false
            var oldWidth: CGFloat = 0
            var dropped = (cache: 0, precalc: 0, est: 0)
            self.withLayoutCacheLock {
                // Nothing to do if it ended up back at the validated width.
                guard abs(cv.bounds.width - self.lastSettledWidth) >= 0.5 else { return }
                dropped = (cache: self.heightCache.count, precalc: self.precalcHeights.count,
                           est: self.estimatedHeights.count)
                oldWidth = self.lastSettledWidth
                self.markAllDirty()
                self.heightCache.removeAll()
                self.precalcHeights.removeAll()
                self.estimatedHeights.removeAll()
                self.geometryReaderConfirmed.removeAll()
                self.deferredHeights.removeAll()
                self.lastSettledWidth = cv.bounds.width
                cleared = true
            }
            guard cleared else { return }

            // [T-rotate-scroll-jank] Re-seed before re-laying out. The clear
            // above used to be the end of it: with cell prefetch disabled,
            // estimates are only ever written by the Coordinator's snapshot
            // pass, so after a rotation every off-screen row fell back to the
            // flat `estimatedItemHeight` (200pt) and was corrected only when
            // it scrolled on screen - mid-glide, without offset compensation.
            // Device log 2026-10-06 09:00:10/15 (portrait -> landscape ->
            // portrait), then 13 such corrections in 5s of scrolling up, the
            // largest +2225pt and +1778pt. The snapshot pass looks up the
            // width-keyed measured memo first, so returning to a width the
            // rows were already measured at restores their exact heights; for
            // a new width it writes the per-kind estimates.
            AppLogger(category: "CellSizing").info("[WidthPurge] width \(String(format: "%.1f", oldWidth))→\(String(format: "%.1f", cv.bounds.width)) cleared cache=\(dropped.cache) precalc=\(dropped.precalc) est=\(dropped.est) items=\(cv.numberOfSections > 0 ? cv.numberOfItems(inSection: 0) : 0) reseed=\(self.onWidthCachesPurged != nil)")
            self.onWidthCachesPurged?()
            self.invalidateLayout()
        }
    }

    /// [T-rotate-scroll-jank] Called after a settled width change has cleared
    /// every width-dependent height, BEFORE the layout is invalidated, so the
    /// owner can re-seed precalc / estimates at the new width.
    var onWidthCachesPurged: (() -> Void)?

    // MARK: - Height Cache Management

    /// Update the height cache when items are inserted, deleted, or moved.
    /// Called by the Coordinator before applying a new snapshot.
    func updateCacheForSnapshot(oldIndexByItem: [MessageListItem: Int], newIds: [MessageListItem]) {
        assertMainThreadWriter()
        // Build the new cache by looking up each new item in the old cache.
        // [T-msglist-layout-cache-race] Read the four old stores for one item in
        // ONE locked step; the replacement dictionaries are built locally and
        // swapped in under the lock, so the layout thread never sees a partial
        // rebuild (and no per-item dictionary copy is made).
        var newCache: [Int: CGFloat] = [:]
        var newEstimated: [Int: CGFloat] = [:]
        var newPrecalc: [Int: CGFloat] = [:]
        var newConfirmed: Set<Int> = []
        var newDeferred: [Int: CGFloat] = [:]
        for (newIndex, item) in newIds.enumerated() {
            guard let oldIndex = oldIndexByItem[item] else { continue }
            let old = withLayoutCacheLock { () -> (CGFloat?, CGFloat?, CGFloat?, Bool, CGFloat?) in
                (heightCache[oldIndex], precalcHeights[oldIndex],
                 estimatedHeights[oldIndex], geometryReaderConfirmed.contains(oldIndex), deferredHeights[oldIndex])
            }
            if let h = old.0 { newCache[newIndex] = h }
            if let h = old.1 { newPrecalc[newIndex] = h }
            if let h = old.2 { newEstimated[newIndex] = h }
            if old.3 { newConfirmed.insert(newIndex) }
            if let height = old.4 { newDeferred[newIndex] = height }
        }
        withLayoutCacheLock {
            markAllDirty()
            heightCache = newCache
            precalcHeights = newPrecalc
            estimatedHeights = newEstimated
            geometryReaderConfirmed = newConfirmed
            deferredHeights = newDeferred
        }
    }

    /// Invalidate the cached height for a specific item index, forcing re-measurement.
    /// Use this for the actively streaming message whose height is changing.
    func invalidateHeight(at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            if heightCache.removeValue(forKey: index) != nil { markDirty(from: index) }
            geometryReaderConfirmed.remove(index)
            deferredHeights[index] = nil
            // [T-ios-scroll-decel-height-drift] Belt-and-suspenders: also drop the
            // content-keyed memo for this index. The content-versioned key already
            // makes a height change miss the old entry, but an explicit invalidate
            // (thinking collapse, async image load, streaming re-measure) should not
            // leave a now-wrong memo that a later same-length edit could match.
            if let key = contentKeyByIndex[index] {
                measuredHeightByContentKey.removeValue(forKey: key)
            }
        }
    }

    /// [T-user-ask-expand-anim] Store a height the caller just measured from
    /// the visible cell, WITHOUT marking it GeometryReader-confirmed (later
    /// self-sizing still applies). Lets an in-place toggle move straight from
    /// the old height to the new one in a single (animated) layout pass,
    /// instead of `invalidateHeight` dropping the cell to its estimate first.
    func setMeasuredHeight(_ height: CGFloat, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            deferredHeights[index] = nil
            if heightCache.updateValue(height, forKey: index) != height { markDirty(from: index) }
        }
    }

    /// Directly set the cached height for a specific item index.
    /// Used when the SwiftUI GeometryReader reports a height that differs
    /// from what `preferredLayoutAttributesFitting` returned, bypassing
    /// the unreliable self-sizing cycle.
    func setCachedHeight(_ height: CGFloat, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            deferredHeights[index] = nil
            if heightCache.updateValue(height, forKey: index) != height { markDirty(from: index) }
            geometryReaderConfirmed.insert(index)
        }
    }

    /// Read the cached height for a specific item index, if any.
    func cachedHeight(at index: Int) -> CGFloat? {
        withLayoutCacheLock { heightCache[index] }
    }

    /// Check if a precalculated height exists for this index.
    func precalcHeight(at index: Int) -> CGFloat? {
        withLayoutCacheLock { precalcHeights[index] }
    }

    func hasPrecalcHeight(at index: Int) -> Bool {
        withLayoutCacheLock { precalcHeights[index] != nil }
    }

    // Called only under _layoutCacheLock. A revision in the text itself
    // does not move a row until its measured height actually changes.
    private func updateContentKey(_ key: String, at index: Int) {
        let old = contentKeyByIndex.updateValue(key, forKey: index)
        if (old?.hasPrefix("f:") == true) != key.hasPrefix("f:") { markDirty(from: index - 1) }
    }

    // MARK: - [T-ios-scroll-decel-height-drift] Content-keyed real-height memo

    /// Register the stable content key for an item index in the current
    /// snapshot. Called by the Coordinator while building estimates so a later
    /// `invalidationContext` can record the measured height under this key.
    func setContentKey(_ key: String, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            updateContentKey(key, at: index)
        }
    }

    /// Per-footer spacing policy, decided by the Coordinator
    /// from the footer's CONTENT (it knows message/vm state; the layout does
    /// not): true → the footer hugs the block above (no itemSpacing) — the
    /// meta/usage row case; false → keep the full itemSpacing — prominent
    /// content (typing indicator, error banner, resume banner) reads as its own
    /// bubble and looks cramped glued to a tool capsule. Missing entry
    /// defaults to hug (the common settled case). Rebuilt on every snapshot
    /// apply, same lifecycle as contentKeyByIndex.
    private var footerHugByIndex: [Int: Bool] = [:]

    /// Returns true when the stored policy changed (the caller then owes the
    /// layout an `invalidateLayout()` if it is outside a snapshot apply).
    @discardableResult
    func setFooterHug(_ hug: Bool, at index: Int) -> Bool {
        assertMainThreadWriter()
        return withLayoutCacheLock {
            let changed = (footerHugByIndex[index] ?? true) != hug
            if changed { markDirty(from: index - 1) }
            footerHugByIndex[index] = hug
            return changed
        }
    }

    #if DEBUG
    /// [T-ios-scroll-metrics-ring] index → stable content-hash tag, so layout-
    /// side events (inv/flush) can carry the same cell identity the cells and
    /// seed loop record. Diagnostic only.
    private var metricsTagByIndex: [Int: String] = [:]
    func setMetricsTag(_ tag: String, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            metricsTagByIndex[index] = tag
        }
    }
    #endif

    /// Return the last real measured height for this content key IF it was
    /// measured at (approximately) the given width. Width-sensitive because a
    /// height measured in portrait is wrong after rotation / sidebar resize.
    func measuredHeight(forKey key: String, width: CGFloat) -> CGFloat? {
        withLayoutCacheLock {
            guard let entry = measuredHeightByContentKey[key],
                  abs(entry.width - width) < 1 else { return nil }
            return entry.height
        }
    }

    /// [T-ios-scroll-decel-height-drift] Record a real height a cell just
    /// measured, keyed by the cell's content key. Called from
    /// `SelfSizingCell.preferredLayoutAttributesFitting` on EVERY successful
    /// self-size — NOT from `invalidationContext`, because the latter only fires
    /// when `shouldInvalidateLayout` returns true, and during browse/decel that
    /// returns false for stable cells (so the height would be measured but never
    /// memoized). The cell carries its own key (robust against the idx=-1 reuse
    /// window). The width is the bounds width, matching the seed lookup basis in
    /// configureCell. No measurement happens here; we store a height the cell
    /// already computed.
    func recordMeasuredHeight(forKey key: String, height: CGFloat, boundsWidth: CGFloat) {
        guard height >= 4, boundsWidth > 1 else { return }
        // NEVER memoize footer heights. The footer's
        // content key is version-less ("f:<messageId>") because its content is
        // driven by transient runtime state (typing indicator, retry countdown,
        // error banner, usage row) rather than message content. A footer that
        // once measured 30–90pt tall mid-stream would be re-seeded at that stale
        // height on EVERY session re-entry, leaving a tall phantom gap between
        // the last block and the footer until a scroll forces re-measurement.
        // Footers are trivially cheap to self-size from the 4pt estimate, so
        // skipping the memo costs nothing.
        guard !key.hasPrefix("f:") else { return }
        // [T-msglist-layout-cache-race] This runs from the self-size path, which
        // UIKit can execute on the async-render thread, while the main thread
        // rebuilds these maps during a snapshot apply.
        var stableKey: String?
        withLayoutCacheLock {
            measuredHeightByContentKey[key] = (height: height, width: boundsWidth)
            // Cross-load memo: the same content measured in an earlier load of
            // any session seeds the estimate (never the measured height) next time.
            stableKey = stableHeightKeyByContentKey[Self.stripRenderQualifier(key)]
        }
        if let stable = stableKey {
            CrossLoadHeightMemo.shared.record(stable, width: boundsWidth, height: height)
        }
    }

    // MARK: - [T-scroll-estimate-fidelity] Cross-load memo link

    /// contentKey → content-hash key of the same row, registered by the
    /// Coordinator. contentKeys embed runtime ids regenerated on every load,
    /// so the cross-load memo is keyed by content instead.
    private var stableHeightKeyByContentKey: [String: String] = [:]

    /// Install both keys together. A background layout reader should never
    /// see a new row key paired with a previous render's stable key.
    func setSnapshotKeys(_ contentKey: String, stableKey: String?, at index: Int) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            updateContentKey(contentKey, at: index)
            stableHeightKeyByContentKey[contentKey] = stableKey
        }
    }

    /// `key` without the `:r<signal>` render-state suffix that
    /// SelfSizingCell.renderQualifiedKey appends.
    static func stripRenderQualifier(_ key: String) -> String {
        guard let range = key.range(of: ":r", options: .backwards) else { return key }
        let suffix = key[range.upperBound...]
        guard !suffix.isEmpty, suffix.allSatisfy({ $0.isNumber || $0 == "-" }) else { return key }
        return String(key[..<range.lowerBound])
    }

    /// Drop a single memo entry — used to evict an actively-streaming cell's
    /// key so a stale mid-stream height can't be seeded onto it.
    func invalidateMemo(forKey key: String) {
        assertMainThreadWriter()
        withLayoutCacheLock {
            measuredHeightByContentKey[key] = nil
        }
    }

    /// Clear all cached heights (e.g., on session change).
    func clearHeightCache() {
        assertMainThreadWriter()
        withLayoutCacheLock {
            markAllDirty()
            heightCache.removeAll()
            precalcHeights.removeAll()
            estimatedHeights.removeAll()
            geometryReaderConfirmed.removeAll()
            deferredHeights.removeAll()
            measuredHeightByContentKey.removeAll()
            contentKeyByIndex.removeAll()
            footerHugByIndex.removeAll()
            _turnSpacingAfterIndices.removeAll()
            joinedBubbleIndices.removeAll()
            stableHeightKeyByContentKey.removeAll()
        }
    }

    // MARK: - Diagnostics

    var debugCachedHeightCount: Int { withLayoutCacheLock { heightCache.count } }
    var debugPrecalcHeightCount: Int { withLayoutCacheLock { precalcHeights.count } }
}

// BEGIN ChatScrollGeometry
/// UIKit's valid vertical range starts at -adjustedContentInset.top.
/// A short conversation can end at a negative offset, including one whose
/// last few points are revealed by dismissing the keyboard.
struct ChatScrollGeometry {
    let top: CGFloat
    let bottom: CGFloat

    init(content: CGFloat, viewport: CGFloat, insetTop: CGFloat, insetBottom: CGFloat) {
        top = -insetTop
        bottom = max(-insetTop, content - viewport + insetBottom)
    }

    func distance(from offset: CGFloat) -> CGFloat {
        bottom > top + 0.5 ? max(0, bottom - offset) : 0
    }

    func nearBottom(offset: CGFloat, wasNear: Bool) -> Bool {
        // Hysteresis prevents tiny self-sizing corrections from flickering
        // the button on and off. Rubber-banding below the end is always near.
        distance(from: offset) <= (wasNear ? 32 : 16)
    }

    func restoring(offset: CGFloat, before: CGFloat?, after: CGFloat?) -> CGFloat {
        let correction: CGFloat
        if let before, let after { correction = after - before } else { correction = 0 }
        return min(bottom, max(top, offset + correction))
    }

    static func firstVisible(count: Int, minY: CGFloat, maxY: (Int) -> CGFloat) -> Int {
        var lower = 0
        var upper = count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if maxY(middle) < minY { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }
}
// END ChatScrollGeometry
