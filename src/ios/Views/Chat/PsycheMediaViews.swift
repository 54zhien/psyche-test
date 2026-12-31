import SwiftUI
import AVKit
import Photos
import QuickLook


private let psycheLogger = AppLogger(category: "PsycheMedia")
// MARK: - psyche:// Media Provider

// MARK: Media Cache — avoids re-loading/decoding when LazyVStack recycles cells

final class PsycheMediaCache {
    static let shared = PsycheMediaCache()

    /// Downsampled UIImage cache keyed by absolute psyche:// URL string.
    private let imageCache = NSCache<NSString, UIImage>()
    /// Resolved host file URL cache keyed by psyche:// URL string.
    private let resolvedURLCache = NSCache<NSString, NSURL>()

    private init() {
        imageCache.countLimit = 50
    }

    func image(for key: String) -> UIImage? {
        imageCache.object(forKey: key as NSString)
    }

    func setImage(_ image: UIImage, for key: String) {
        imageCache.setObject(image, forKey: key as NSString)
    }

    func resolvedURL(for key: String) -> URL? {
        resolvedURLCache.object(forKey: key as NSString) as URL?
    }

    func setResolvedURL(_ url: URL, for key: String) {
        resolvedURLCache.setObject(url as NSURL, forKey: key as NSString)
    }

    // MARK: - Fingerprint cache

    /// Cached `size|mtime` fingerprints keyed by resolved host path, with the
    /// time each was taken.
    ///
    /// `psycheMediaCacheKey` is evaluated inside `body` (it feeds `.task(id:)`),
    /// so it runs on the main actor once per tile per body pass. Its `stat()`
    /// was previously uncached, and for a `psyche://mounts/<name>/…` source the
    /// underlying resolve also touches the mount's backing volume — on a slow
    /// or unreachable SMB / FileProvider share that blocks the main thread and
    /// trips the scene-update watchdog. A short TTL keeps the mtime-based
    /// invalidation this key exists for (an agent rewriting a chart at the same
    /// path still refreshes within `fingerprintTTL`) while collapsing a whole
    /// scroll's worth of body passes into at most one `stat()` per file.
    private let fingerprintLock = NSLock()
    private var fingerprints: [String: (value: String, takenAt: CFAbsoluteTime)] = [:]
    private let fingerprintTTL: CFAbsoluteTime = 2.0

    /// Returns a cached fingerprint for `path` if one was taken within the TTL.
    func fingerprint(for path: String) -> String? {
        fingerprintLock.lock()
        defer { fingerprintLock.unlock() }
        guard let hit = fingerprints[path] else { return nil }
        guard CFAbsoluteTimeGetCurrent() - hit.takenAt < fingerprintTTL else {
            fingerprints.removeValue(forKey: path)
            return nil
        }
        return hit.value
    }

    func setFingerprint(_ value: String, for path: String) {
        fingerprintLock.lock()
        defer { fingerprintLock.unlock() }
        fingerprints[path] = (value, CFAbsoluteTimeGetCurrent())
    }
}

/// Downsample an image from data using ImageIO to avoid decoding the full bitmap.
func downsampleImage(data: Data, maxPixelSize: CGFloat = 2048) -> UIImage? {
    let options: [CFString: Any] = [
        kCGImageSourceShouldCache: false
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else { return nil }
    let downsampleOptions: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) else {
        // Fallback: try full decode for formats ImageIO can't thumbnail
        return UIImage(data: data)
    }
    return UIImage(cgImage: cgImage)
}

/// Resolve a psyche:// URL with caching to avoid repeated FileManager lookups.
///
/// Cache key is scoped by the active session id because per-session paths
/// (e.g. `psyche://attachments/foo.png`) resolve to different files in
/// `Library/PsycheChat/psyche/<sessionId>/…` depending on which session is
/// active. Keying on `url.absoluteString` alone caused cross-session hits
/// where a bubble in session B resolved to session A's file.
func resolvePsycheFileURLCached(url: URL) -> URL? {
    let sessionScope = AIChatViewModel.activeSessionId ?? "nil"
    let key = "\(sessionScope)|\(url.absoluteString)"
    if let cached = PsycheMediaCache.shared.resolvedURL(for: key) {
        psycheLogger.verbose("[PsycheImage][ResolveCache] HIT url=\(url.absoluteString) → \(cached.path)")
        return cached
    }
    if let resolved = resolvePsycheFileURL(url: url) {
        // Don't persist a mount resolution taken on the main thread: that path
        // is returned unverified (see the mounts branch of resolvePsycheFileURL,
        // which skips `fileExists` on main to avoid blocking on the backing
        // volume). Caching it would poison later off-main callers, which do
        // verify. Non-mount resolutions are always verified, so they cache
        // normally.
        let isUnverifiedMountGuess = Thread.isMainThread && url.host == "mounts"
        if !isUnverifiedMountGuess {
            PsycheMediaCache.shared.setResolvedURL(resolved, for: key)
        }
        psycheLogger.verbose("[PsycheImage][ResolveCache] MISS→resolved url=\(url.absoluteString) → \(resolved.path)")
        return resolved
    }
    psycheLogger.warning("[PsycheImage][ResolveCache] MISS→nil url=\(url.absoluteString)")
    return nil
}

/// Fingerprint-based cache key for a media source string. Combines the
/// source URL with the underlying file's size + mtime so in-memory image
/// caches naturally invalidate whenever the file on disk is rewritten
/// (e.g. the agent regenerates a chart at the same path).
///
/// For `psyche://` sources we resolve to the host file URL and stat it.
/// For `http(s)://` and anything we can't resolve we fall back to the
/// plain source string — remote caches are managed by URL loading layers
/// above us, and a stale in-memory hit there is acceptable for this tool.
/// Returns `nil` only when the source cannot be parsed as a URL.
func psycheMediaCacheKey(for source: String) -> String {
    guard let url = URL(string: source) else { return source }
    return psycheMediaCacheKey(for: url)
}

func psycheMediaCacheKey(for url: URL) -> String {
    let base = url.absoluteString
    // Non-psyche schemes: return as-is, we don't own that file's lifecycle.
    guard url.scheme == "psyche" else { return base }
    guard let fileURL = resolvePsycheFileURLCached(url: url) else {
        // File not resolvable (yet) — use the base key so a later real
        // fingerprint load replaces it naturally.
        return base
    }
    let path = fileURL.path
    // This runs inside `body` (it feeds `.task(id:)`), so it must stay cheap
    // and must never block on a mount's backing volume. Serve a recent
    // fingerprint when we have one; see PsycheMediaCache.fingerprint(for:).
    if let cached = PsycheMediaCache.shared.fingerprint(for: path) {
        return cached
    }
    // Stat without going through FileManager's attribute wrapper — it
    // allocates a dictionary and is measurably slower.
    var st = stat()
    guard stat(path, &st) == 0 else { return base }
    // Seconds + nanoseconds (APFS has nanosecond-resolution mtime, HFS+
    // only seconds — either way we capture every rewrite we care about).
    let secs = st.st_mtimespec.tv_sec
    let nsecs = st.st_mtimespec.tv_nsec
    let size = st.st_size
    let key = "\(base)|\(size)|\(secs).\(nsecs)"
    PsycheMediaCache.shared.setFingerprint(key, for: path)
    return key
}

let psycheAudioExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "ogg", "flac"]
let psycheVideoExtensions: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "webm"]
let psycheImageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff"]
let psycheTextExtensions: Set<String> = [
    "txt", "log", "json", "yaml", "yml", "toml", "xml", "plist",
    "csv", "tsv", "py", "swift", "js", "ts", "jsx", "tsx", "c", "cpp",
    "h", "rs", "go", "java", "rb", "sh", "bash", "zsh", "css", "sql",
    "conf", "ini", "cfg", "env", "gitignore", "dockerfile"
]
let psycheMarkdownExtensions: Set<String> = ["md", "markdown"]
let psycheHTMLExtensions: Set<String> = ["html", "htm", "svg"]
let psycheDocumentExtensions: Set<String> = [
    "pdf",
    // Microsoft Office
    "doc", "docx", "xls", "xlsx", "ppt", "pptx",
    // iWork
    "pages", "numbers", "key",
    // Rich text
    "rtf", "rtfd",
]

/// Where the in-app file browser should be rooted for a
/// resolved psyche:// folder, and how to label that root: the namespace
/// directory (`/var/psyche/<host>`, or `/var/psyche/mounts/<name>` for a user
/// mount), so the breadcrumb reads like the path the agent wrote and the user
/// can walk up to the namespace but not out of it. Mirrors the bases
/// `resolvePsycheFileURL` resolves against; when the folder is somehow not
/// under the expected base, the browser is rooted at the folder itself.
@MainActor
func psycheFolderBrowseRoot(url: URL, resolved: URL, sessionId: String?) -> (root: URL, label: String) {
    let host = url.host ?? ""
    let components = url.path.split(separator: "/").map(String.init)
    var label = "/var/psyche/\(host)"
    let base: URL?
    switch host {
    case "skills": base = AIChatViewModel.psycheSkillsPersistentDir
    case "memory": base = AIChatViewModel.psycheMemoryPersistentDir
    case "shared": base = AIChatViewModel.psycheSharedPersistentDir
    case "mounts":
        if let name = components.first {
            label += "/\(name)"
            base = MountedFoldersManager.shared.resolvedURL(forName: name)
        } else {
            base = nil
        }
    default:
        base = (sessionId ?? AIChatViewModel.activeSessionId).map {
            AIChatViewModel.psychePersistentBase
                .appendingPathComponent($0, isDirectory: true)
                .appendingPathComponent(host, isDirectory: true)
        }
    }
    let folderPath = resolved.standardized.path
    if let base, folderPath == base.standardized.path || folderPath.hasPrefix(base.standardized.path + "/") {
        return (base, label)
    }
    return (resolved, resolved.lastPathComponent)
}

/// Resolve a psyche:// URL to a host filesystem URL.
/// Maps directly to persistent storage: Library/PsycheChat/psyche/<sessionId>/<subdir>/<path>
/// No dependency on iSH boot or bind mounts.
///
/// Pass `sessionId` when the caller knows
/// which session owns the reference (e.g. a link tapped inside a specific
/// chat) — the `activeSessionId` fallback is the frontmost-UI session and can
/// briefly diverge during session switches or concurrent background runs.
func resolvePsycheFileURL(url: URL, sessionId: String? = nil) -> URL? {
    guard let host = url.host else {
        psycheLogger.warning("[ResolvePsycheURL] no host in URL: \(url.absoluteString)")
        return nil
    }
    // Try the single-decoded subpath first; fall back to a double-decoded
    // variant when a link arrives double-encoded. [T-fix-double-encoding]
    let subPaths = PsycheURLPathDecoding.subPathCandidates(for: url)

    let fm = FileManager.default

    // Primary: resolve via the owning session → persistent directory
    if let sid = sessionId ?? AIChatViewModel.activeSessionId {
        for subPath in subPaths {
            let persistURL = AIChatViewModel.psychePersistentBase
                .appendingPathComponent(sid, isDirectory: true)
                .appendingPathComponent(host, isDirectory: true)
                .appendingPathComponent(subPath)
            let exists = fm.fileExists(atPath: persistURL.path)
            psycheLogger.verbose("[PsycheImage][Resolve] \(url.absoluteString) → session=\(sid) → \(persistURL.path) exists=\(exists)")
            if exists { return persistURL }
        }
    }

    // Fallback: global directories (skills, memory) are not per-session
    let globalDirs: [(subdir: String, url: URL)] = [
        ("skills", AIChatViewModel.psycheSkillsPersistentDir),
        ("memory", AIChatViewModel.psycheMemoryPersistentDir),
        ("shared", AIChatViewModel.psycheSharedPersistentDir),
    ]
    for (subdir, globalDir) in globalDirs where host == subdir {
        for subPath in subPaths {
            let candidate = globalDir.appendingPathComponent(subPath)
            if fm.fileExists(atPath: candidate.path) {
                psycheLogger.verbose("[PsycheImage][Resolve] \(url.absoluteString) → global \(subdir) → \(candidate.path)")
                return candidate
            }
        }
    }

    // User-mounted external folders: psyche://mounts/<name>/<path>
    // → resolve <name> through MountedFoldersManager, then append <path>.
    if host == "mounts" {
        for subPath in subPaths {
            let pieces = subPath.split(separator: "/", maxSplits: 1)
            guard let mountName = pieces.first.map(String.init) else { continue }
            // MountedFoldersManager is @MainActor — hop over briefly when
            // called from a non-main thread.
            let mountURL: URL? = {
                if Thread.isMainThread {
                    return MainActor.assumeIsolated {
                        MountedFoldersManager.shared.resolvedURL(forName: mountName)
                    }
                } else {
                    var result: URL?
                    DispatchQueue.main.sync {
                        result = MountedFoldersManager.shared.resolvedURL(forName: mountName)
                    }
                    return result
                }
            }()
            if let mountURL {
                let relative = pieces.count > 1 ? String(pieces[1]) : ""
                // Build the candidate by string concatenation, NOT
                // `mountURL.appendingPathComponent(relative)`. On a `file:` URL
                // without an `isDirectory:` hint, `appendingPathComponent` asks
                // the filesystem whether the base is a directory — on a
                // FileProvider- or network-backed mount that is a synchronous
                // XPC round-trip to the owning provider, which stalls whatever
                // thread we're on. `URL(fileURLWithPath:)` on a fully-formed
                // path does no such lookup.
                let candidate: URL = relative.isEmpty
                    ? mountURL
                    : URL(fileURLWithPath: mountURL.path + "/" + relative)
                // `fileExists` on an unreachable mount blocks the same way.
                // This resolver is reached from `body` via
                // `psycheMediaCacheKey`, so on the main thread we accept the
                // candidate unverified — a wrong guess just means the async
                // image load fails and shows a placeholder, whereas a blocked
                // main thread means a watchdog SIGKILL. Off-main callers keep
                // the precise check.
                if Thread.isMainThread {
                    psycheLogger.verbose("[PsycheImage][Resolve] \(url.absoluteString) → mount '\(mountName)' → \(candidate.path) (unverified, main thread)")
                    return candidate
                }
                if fm.fileExists(atPath: candidate.path) {
                    psycheLogger.verbose("[PsycheImage][Resolve] \(url.absoluteString) → mount '\(mountName)' → \(candidate.path)")
                    return candidate
                }
            }
        }
    }

    // [T-ios-psycheurl-cross-session-isolation] DO NOT scan other sessions.
    // psyche://attachments/<file> is session-scoped: it must only resolve
    // inside the ACTIVE session's directory (handled above), plus the genuinely
    // global dirs (skills/memory/shared) and user-mounted folders. The old
    // "scan all session directories and return the first same-named file"
    // fallback was a P0 isolation leak — psyche-model-use emits fixed names like
    // model-use-zimage-0.jpg, so session B referencing that path would silently
    // resolve to session A's image. Not-found is the correct, safe result for a
    // cross-session reference.
    psycheLogger.warning("[PsycheImage][Resolve] \(url.absoluteString) → not found in active session, global dirs, or mounts (cross-session scan disabled for isolation)")
    return nil
}

/// The in-flight preview is a temporary first frame. Replace it with a bitmap
/// sized for this tile and screen, without reusing a smaller grid rendition.
struct AttachmentMediaTile: View {
    let fingerprint: String
    let side: CGFloat
    let video: Bool
    var radius: CGFloat = PsycheRadius.md
    var showsPlay = true
    let resolve: () -> URL?
    @Environment(\.displayScale) private var scale
    @Environment(\.sendingThumbnail) private var sendingThumbnail
    @State private var loaded: (request: AttachmentThumbnailRequest, image: UIImage)?

    var body: some View {
        let request = AttachmentThumbnailRequest(fingerprint, side: side, scale: scale, video: video)
        let current = loaded?.request == request ? loaded?.image : nil
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            if let image = current ?? request.cached ?? sendingThumbnail?.image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: side, height: side)
            } else {
                ZStack {
                    PsycheColors.bgSecondary
                    PsycheIconView(systemName: video ? "film" : "photo", size: 22)
                        .foregroundStyle(PsycheColors.iconSecondary)
                }
            }
            if video && showsPlay {
                PsycheIconView(.play, size: 11)
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Color(uiColor: PsycheUIColors.mediaBadgeScrim), in: Circle())
                    .padding(4)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .accessibilityHidden(true)
        .task(id: request) {
            if let cached = request.cached {
                sendingThumbnail?.update(cached)
                loaded = (request, cached)
                return
            }
            if let preview = sendingThumbnail?.image { loaded = (request, preview) }
            guard let url = resolve(), let image = await request.load(url), !Task.isCancelled else { return }
            sendingThumbnail?.update(image)
            loaded = (request, image)
        }
    }
}

struct UserMediaAttachmentTile: View {
    let meta: AttachmentMeta
    let tileSize: CGFloat
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            // Path + size + mtime keep in-place edits from reusing stale previews.
            AttachmentMediaTile(fingerprint: psycheMediaCacheKey(for: meta.psycheURL),
                                side: tileSize, video: meta.isVideo) {
                guard let url = URL(string: meta.psycheURL) else { return nil }
                return resolvePsycheFileURLCached(url: url)
            }
            .overlay {
                RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                    .strokeBorder(PsycheColors.hairline, lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.08), radius: 2, x: 0, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Preview attachment: \(meta.fileName)"))
    }
}

@MainActor
protocol MessageHighlightSource: AnyObject {
    var onOpenURL: ((URL) -> Void)? { get }
    var onTapSnippet: ((MessageLinkTarget) -> Void)? { get }
}

/// Resolve a link, mention or inline snippet once, on finger down. A short
/// release can show the menu before UIKit finishes resolving text-item taps.
final class MessageHighlightTap: UITapGestureRecognizer {
    fileprivate private(set) var press: MessageHighlightAnchor?
    var hasHighlight: Bool { press != nil }
    private var origin = CGPoint.zero
    private var beganAt: TimeInterval = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        releasePress()
        guard let text = view as? UITextView, let touch = touches.first,
              touches.count == 1, touch.tapCount == 1, text.selectedRange.length == 0,
              text.textStorage.length > 0 else { return }
        origin = touch.location(in: text)
        beganAt = touch.timestamp
        if let body = text as? SelectableMarkdownTextView,
           body.attachmentViews.contains(where: { $0.frame.contains(origin) }) { return }
        let point = CGPoint(x: origin.x - text.textContainerInset.left, y: origin.y - text.textContainerInset.top)
        let manager = text.layoutManager
        let glyph = manager.glyphIndex(for: point, in: text.textContainer)
        guard glyph < manager.numberOfGlyphs else { return }
        let index = manager.characterIndexForGlyph(at: glyph)
        let full = NSRange(location: 0, length: text.textStorage.length)
        guard index < full.length else { return }
        let attributes = text.textStorage.attributes(at: index, effectiveRange: nil)
        let keys: [NSAttributedString.Key] = [.link, RoomMarkdownMentions.mentionKey, .inlineCodeText]
        guard let key = keys.first(where: { attributes[$0] != nil }) else { return }
        var range = NSRange()
        _ = text.textStorage.attribute(key, at: index, longestEffectiveRange: &range, in: full)
        guard let anchor = MessageHighlightAnchor(in: text, range: range, at: origin),
              anchor.line.insetBy(dx: -3, dy: -2).contains(origin) else { return }
        press = anchor
        anchor.highlight()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard press != nil, let point = touches.first?.location(in: view) else { return }
        if hypot(point.x - origin.x, point.y - origin.y) > 10 { releasePress() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard state == .possible || state == .ended,
              let press, !press.handled, let text = press.source, let source = text as? MessageHighlightSource,
              let touch = touches.first, touch.timestamp - beganAt < 0.35,
              text.selectedRange.length == 0, NSMaxRange(press.range) <= text.textStorage.length else { return }
        let point = touch.location(in: text)
        guard hypot(point.x - origin.x, point.y - origin.y) <= 10 else { return }
        let attributes = text.textStorage.attributes(at: press.range.location, effectiveRange: nil)
        if let url = attributes[.link] as? URL, let open = source.onOpenURL {
            MessageLinkTarget.anchored(in: text, range: press.range) { open(url) }
        } else if let id = attributes[RoomMarkdownMentions.mentionKey] as? String, let show = source.onTapSnippet {
            let label = (text.textStorage.string as NSString).substring(with: press.range)
            MessageLinkTarget.anchored(in: text, range: press.range) { show(MessageLinkTarget(code: label, mentionID: id)) }
        } else if attributes[.link] == nil, let code = attributes[.inlineCodeText] as? String {
            if let show = source.onTapSnippet {
                MessageLinkTarget.anchored(in: text, range: press.range) { show(MessageLinkTarget(code: code)) }
            } else {
                UIPasteboard.general.string = code
                PsycheToast.showCopied(in: text.window)
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        releasePress()
    }

    override func reset() {
        super.reset()
        guard let current = press else { return }
        if !current.presented { current.fade() }
        // A delayed UITextItem callback for this same touch must not present
        // the menu twice. A new finger down always replaces the old press.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self, weak current] in
            if self?.press === current { self?.releasePress() }
        }
    }

    private func releasePress() {
        if let press, !press.presented { press.fade() }
        press = nil
    }
}

@MainActor
fileprivate final class MessageHighlightAnchor {
    weak var source: UITextView?
    let range: NSRange
    let line: CGRect
    private let fragments: [CGRect]
    var presented = false
    var handled = false
    private var marker: UIView?

    init?(in text: UITextView, range supplied: NSRange, at point: CGPoint?) {
        let storage = text.textStorage
        guard supplied.location != NSNotFound, supplied.length > 0,
              NSMaxRange(supplied) <= storage.length else { return nil }
        // A system action may describe only the icon or a single styled run.
        // Resolve the complete link before asking TextKit for its painted spans.
        var range = supplied
        if storage.attribute(.link, at: supplied.location, effectiveRange: nil) != nil {
            _ = storage.attribute(.link, at: supplied.location, longestEffectiveRange: &range,
                                  in: NSRange(location: 0, length: storage.length))
        }
        let manager = text.layoutManager
        let container = text.textContainer
        let inset = text.textContainerInset
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rects: [CGRect] = []
        // Unlike selectionRects, unselected glyph enclosures do not extend a
        // wrapped link across unused space to the end of the previous line.
        manager.enumerateEnclosingRects(forGlyphRange: glyphs,
                                        withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                        in: container) { rect, _ in
            guard rect.isFiniteRect, !rect.isEmpty else { return }
            let span = rect.offsetBy(dx: inset.left, dy: inset.top)
            // TextKit can return a separate box for the inline icon or a bidi
            // run. Join only adjacent pieces of the same visual line.
            if let last = rects.last, abs(last.midY - span.midY) < min(last.height, span.height) * 0.45,
               last.insetBy(dx: -1, dy: 0).intersects(span) {
                rects[rects.count - 1] = last.union(span)
            } else {
                rects.append(span)
            }
        }
        guard let first = rects.first else { return nil }
        self.source = text
        self.range = range
        self.fragments = rects
        if let point {
            func distance(_ r: CGRect) -> CGFloat {
                hypot(max(0, abs(r.midX - point.x) - r.width / 2),
                      max(0, abs(r.midY - point.y) - r.height / 2))
            }
            self.line = rects.min { distance($0) < distance($1) } ?? first
        } else {
            self.line = first
        }
    }

    func highlight() {
        guard let source, marker == nil, NSMaxRange(range) <= source.textStorage.length else { return }
        // Fill a single shape so the joints never become darker. Short ends on
        // opposite sides of a wrap stay separate, with no band over plain text.
        let path = UIBezierPath()
        var previous: CGRect?
        for fragment in fragments {
            let rect = fragment.insetBy(dx: -2.5, dy: -0.5)
            let radius = min(5, rect.height * 0.26, rect.width / 2)
            path.append(UIBezierPath(roundedRect: rect, cornerRadius: radius))
            if let last = previous, rect.midY > last.midY, abs(rect.minY - last.maxY) < 4 {
                let left = max(last.minX, rect.minX)
                let right = min(last.maxX, rect.maxX)
                if right > left {
                    path.append(UIBezierPath(rect: CGRect(x: left, y: last.midY,
                                                         width: right - left, height: rect.midY - last.midY)))
                }
            }
            previous = rect
        }
        let frame = path.bounds
        let view = UIView(frame: frame)
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        path.apply(CGAffineTransform(translationX: -frame.minX, y: -frame.minY))
        let shape = CAShapeLayer()
        shape.frame = view.bounds
        shape.path = path.cgPath
        let ink = source.textStorage.attribute(.foregroundColor, at: range.location,
                                               effectiveRange: nil) as? UIColor ?? source.tintColor ?? .label
        shape.fillColor = ink.withAlphaComponent(0.16).cgColor
        view.layer.addSublayer(shape)
        source.addSubview(view)
        marker = view
    }

    func fade() {
        presented = false
        guard let marker else { return }
        self.marker = nil
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.16,
                       delay: 0, options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]) {
            marker.alpha = 0
        } completion: { _ in marker.removeFromSuperview() }
    }
}

private extension CGRect {
    var isFiniteRect: Bool { !isNull && !isInfinite && midX.isFinite && midY.isFinite }
}

/// Carry the source through synchronous OpenURLAction handlers without
/// retaining a message cell or sharing a last tapped position across windows.
struct MessageLinkTarget {
    let id = UUID()
    @TaskLocal private static var tap: MessageHighlightAnchor?
    fileprivate let anchor = MessageLinkTarget.tap
    @TaskLocal fileprivate static var openChosen = false

    @MainActor
    static func anchored(in view: UITextView?, range: NSRange, at point: CGPoint? = nil, perform: () -> Void) {
        guard let view, range.location != NSNotFound else { perform(); return }
        let press = view.gestureRecognizers?.compactMap { $0 as? MessageHighlightTap }.first?.press
        let anchor: MessageHighlightAnchor?
        if let press, NSIntersectionRange(press.range, range).length > 0 {
            guard !press.handled else { return }
            press.handled = true
            anchor = press
        } else {
            anchor = MessageHighlightAnchor(in: view, range: range, at: point)
        }
        $tap.withValue(anchor, operation: perform)
    }

    let url: URL?
    let sessionID: String?
    let literal: String
    let mentionID: String?

    init(url: URL, sessionID: String? = nil) {
        self.url = url
        self.sessionID = sessionID
        literal = url.absoluteString
        mentionID = nil
    }

    init(code: String, mentionID: String? = nil) {
        url = nil
        sessionID = nil
        literal = code
        self.mentionID = mentionID
    }

    var scheme: String { url?.scheme?.lowercased() ?? "" }
    var web: Bool { (scheme == "https" || scheme == "http") && url?.host?.isEmpty == false }
    var internalLink: Bool { scheme == "psyche" }

    var externalLabel: String? {
        switch scheme {
        case "mailto": return AppLocalized("Send Email")
        case "tel", "facetime", "facetime-audio": return AppLocalized("Call")
        case "sms": return AppLocalized("Send Message")
        case "", "http", "https", "data", "file", "javascript", "blob", "about": return nil
        default: return AppLocalized("Open")
        }
    }
}

extension MessageLinkTarget {
    /// Long press has already presented the system's menu. Forward the chosen
    /// operation through the normal URL router exactly once.
    @MainActor
    static func longPressMenu(for url: URL, open: @escaping () -> Void) -> UIMenu {
        MessageLinkTarget(url: url).menu(allowFile: true, addToInput: nil) { _ in
            $openChosen.withValue(true, operation: open)
        }
    }

    @MainActor
    fileprivate func menu(allowFile: Bool, addToInput: ((MessageLinkTarget) -> Void)?,
                          openInside: @escaping (MessageLinkTarget) -> Void) -> UIMenu {
        var items: [UIMenuElement] = []
        func add(_ title: String, _ image: String, _ perform: @escaping () -> Void) {
            // Let UIKit lay out the compact edit bar. Per-action subtitles
            // force a large context menu and duplicate the touched text.
            items.append(UIAction(title: title, image: UIImage(systemName: image)) { _ in perform() })
        }

        if let url {
            if web {
                add(AppLocalized("Open in Psyche"), "safari") { openInside(self) }
                add(AppLocalized("Open in Default Browser"), "arrow.up.right.square") {
                    UIApplication.shared.open(url)
                }
            } else if internalLink {
                if allowFile || ["settings", "open_terminal", "views"].contains(url.host ?? "") {
                    let title = url.host == "settings" ? AppLocalized("Open Settings") : AppLocalized("Open in Psyche")
                    add(title, "arrow.up.forward.app") { openInside(self) }
                }
            } else if let title = externalLabel {
                let icon = scheme == "mailto" ? "envelope" : scheme == "sms" ? "message"
                    : ["tel", "facetime", "facetime-audio"].contains(scheme) ? "phone" : "arrow.up.right.square"
                add(title, icon) { UIApplication.shared.open(url) }
            }
        }
        add(url == nil ? AppLocalized("Copy") : AppLocalized("Copy Link"), "doc.on.doc") {
            UIPasteboard.general.string = literal
            PsycheHaptics.play(.tap)
        }
        if url == nil, let addToInput {
            add(AppLocalized("Add to Chat Input"), "text.append") { addToInput(self) }
        }
        return UIMenu(children: items)
    }
}

/// One presenter per destination. A tap goes straight from TextKit to UIKit;
/// it doesn't publish a new value through the entire conversation view.
@MainActor
final class MessageLinkPresenter {
    fileprivate weak var host: InlineMessageActions.MenuHost?
    func show(_ link: MessageLinkTarget) { host?.show(link) }
    func dismiss() { host?.dismiss() }
}

struct MessageLinkMenu: ViewModifier {
    let presenter: MessageLinkPresenter
    var addToInput: ((MessageLinkTarget) -> Void)? = nil
    let openInside: (MessageLinkTarget) -> Void

    func body(content: Content) -> some View {
        content.background {
            InlineMessageActions(presenter: presenter, addToInput: addToInput, openInside: openInside)
                .accessibilityHidden(true)
        }
    }
}

fileprivate struct InlineMessageActions: UIViewRepresentable {
    let presenter: MessageLinkPresenter
    let addToInput: ((MessageLinkTarget) -> Void)?
    let openInside: (MessageLinkTarget) -> Void

    func makeUIView(context: Context) -> MenuHost { MenuHost() }

    func updateUIView(_ host: MenuHost, context: Context) {
        if host.actions?.presenter !== presenter {
            host.detach()
            presenter.host = host
        }
        host.actions = self
    }

    static func dismantleUIView(_ host: MenuHost, coordinator: ()) { host.detach() }

    final class MenuHost: UIView, UIEditMenuInteractionDelegate {
        fileprivate var actions: InlineMessageActions?
        private lazy var interaction = UIEditMenuInteraction(delegate: self)
        private var active: MessageLinkTarget?
        private var anchor = CGRect.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            addInteraction(interaction)
        }
        required init?(coder: NSCoder) { nil }
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

        func detach() {
            dismiss()
            if actions?.presenter.host === self { actions?.presenter.host = nil }
            actions = nil
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { dismiss() }
        }

        func dismiss() {
            guard let current = active else { return }
            active = nil
            current.anchor?.fade()
            interaction.dismissMenu()
        }

        func show(_ link: MessageLinkTarget) {
            guard let window, !bounds.isEmpty, let actions else { return }
            if MessageLinkTarget.openChosen, link.url != nil {
                actions.openInside(link)
                return
            }
            if active?.anchor !== link.anchor { active?.anchor?.fade() }
            active = link
            let visible = convert(window.bounds, from: window).intersection(bounds)
            if let mark = link.anchor, let source = mark.source, source.window === window,
               !source.convert(mark.line, to: self).intersection(visible).isEmpty {
                anchor = source.convert(mark.line, to: self).intersection(visible).insetBy(dx: 0, dy: -3)
                mark.presented = true
                mark.highlight()
            } else {
                anchor = CGRect(x: visible.midX, y: max(visible.minY, visible.maxY - 100), width: 1, height: 1)
            }
            let config = UIEditMenuConfiguration(identifier: link.id as NSUUID,
                sourcePoint: CGPoint(x: anchor.midX, y: anchor.midY))
            interaction.presentEditMenu(with: config)
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                                 menuFor configuration: UIEditMenuConfiguration,
                                 suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let active, let actions, configuration.identifier as? UUID == active.id else { return nil }
            return active.menu(allowFile: active.sessionID != nil, addToInput: actions.addToInput,
                               openInside: actions.openInside)
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                                 targetRectFor configuration: UIEditMenuConfiguration) -> CGRect { anchor }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                                 willDismissMenuFor configuration: UIEditMenuConfiguration,
                                 animator: UIEditMenuInteractionAnimating) {
            guard let current = active, configuration.identifier as? UUID == current.id else { return }
            // Old dismissals must never clear a newly tapped adjacent link.
            active = nil
            current.anchor?.fade()
        }
    }
}

/// Isolated hosting controllers (rooms and tool output) have no direct chat
/// view model. Keep file resolution tied to the Bot that supplied the link.
struct MessageLinkPreviewHost: ViewModifier {
    let presenter: MessageLinkPresenter
    var addToInput: ((MessageLinkTarget) -> Void)? = nil
    let previewWeb: (URL) -> Void
    @State private var file: URL?
    @State private var folder: PsycheFolderBrowseTarget?

    func body(content: Content) -> some View {
        content
            .modifier(MessageLinkMenu(presenter: presenter, addToInput: addToInput, openInside: open))
            .quickLookPreview($file)
            .sheet(item: $folder) { item in
                NavigationStack {
                    FileBrowserView(rootPath: item.root, initialPath: item.folder, rootLabel: item.label)
                }
            }
            .modifier(DismissImmersiveCoversListener {
                presenter.dismiss()
                file = nil
                folder = nil
            })
    }

    private func open(_ link: MessageLinkTarget) {
        guard let url = link.url else { return }
        if link.web {
            previewWeb(url)
        } else if ["settings", "open_terminal", "views"].contains(url.host ?? "") {
            DeepLinkRouter.handle(url: url, shareCoordinator: .shared)
        } else if let sid = link.sessionID, let path = resolvePsycheFileURL(url: url, sessionId: sid) {
            if path.hasDirectoryPath || url.hasDirectoryPath {
                let (root, label) = psycheFolderBrowseRoot(url: url, resolved: path, sessionId: sid)
                folder = PsycheFolderBrowseTarget(root: root, folder: path, label: label)
            } else {
                file = path
            }
        } else {
            PsycheToast.show(AppLocalized("File Not Found"), duration: 3, systemImage: "exclamationmark.triangle.fill")
        }
    }
}

/// Environment action for handling psyche:// and http(s):// URL taps.
///
/// Cell-level views (MessageRowView, MarkdownBlockView) live inside UICollectionView
/// cells whose window hierarchy is unstable. Presenting a sheet from those views causes
/// SwiftUI to drop the transition animation. To fix this, the actual sheet state and
/// presentation lives on AIChatView (a stable NavigationStack root), and cell-level
/// views forward URL taps up through this environment action.
struct PsycheURLAction {
    let showSnippet: ((MessageLinkTarget) -> Void)?
    let handler: (URL) -> OpenURLAction.Result

    init(showSnippet: ((MessageLinkTarget) -> Void)? = nil, handler: @escaping (URL) -> OpenURLAction.Result) {
        self.showSnippet = showSnippet
        self.handler = handler
    }

    func callAsFunction(_ url: URL) -> OpenURLAction.Result { handler(url) }
}

private struct PsycheURLKey: EnvironmentKey {
    static let defaultValue = PsycheURLAction { _ in .systemAction }
}

extension EnvironmentValues {
    var openPsycheURL: PsycheURLAction {
        get { self[PsycheURLKey.self] }
        set { self[PsycheURLKey.self] = newValue }
    }
}

/// Thin modifier that overrides `\.openURL` for a subtree and forwards to the
/// top-level `\.openPsycheURL` action. Keeps cell-internal views from holding their
/// own sheet @State (which would break presentation animations).
struct PsycheOpenURLHandler: ViewModifier {
    @Environment(\.openPsycheURL) private var openPsycheURL

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                openPsycheURL(url)
            })
    }
}


extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

// MARK: - psyche:// Image File Preview (from URL handler)

/// Fullscreen image preview loading from a local file URL.
struct PsycheImageFilePreviewView: View {
    let fileURL: URL
    @Environment(\.dismiss) private var dismiss
    @State private var loadedImage: UIImage?

    var body: some View {
        if let image = loadedImage {
            ImagePreviewView(image: image, source: .file(fileURL))
        } else {
            ZStack {
                Color.black.ignoresSafeArea()
                ProgressView()
                    .tint(.white)
            }
            .overlay(alignment: .topLeading) {
                Button { dismiss() } label: {
                    PsycheIconView(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .modifier(PsycheFloatingGlassSurface(shape: Circle()))
                }
                .padding(.horizontal)
                .padding(.top, 2)
            }
            .task(id: fileURL) {
                let image = await loadOriginalImageFile(fileURL)
                guard !Task.isCancelled else { return }
                loadedImage = image
            }
        }
    }
}

// MARK: - psyche:// Text/Code Preview

/// File-preview navigation title that toggles between the file's last path
/// component and its full path on tap. Long paths get middle-truncated since
/// the directory prefix tends to be less load-bearing than the filename
/// itself. Mirrors the Android-side affordance (issue #493).
struct PreviewTitleToggle: View {
    let fileURL: URL
    @Binding var showFullPath: Bool

    var body: some View {
        Text(showFullPath ? fileURL.path : fileURL.lastPathComponent)
            .font(.headline)
            .lineLimit(1)
            .truncationMode(.middle)
            .contentShape(Rectangle())
            .onTapGesture { showFullPath.toggle() }
    }
}

/// mtime+size fingerprint of an on-disk file, used to invalidate a preview's
/// load `.task` when the agent rewrites the file in place.
///
/// [T-ios-file-preview-stale-cache] The text/markdown previews are presented
/// via `.sheet(item: $previewFile)` where the item is a `URL` keyed by
/// `absoluteString`. When the agent rewrites a file in place the path — hence
/// the URL identity — is unchanged, so SwiftUI may reuse the existing preview
/// view without re-running a bare `.task {}` (which only fires once per view
/// appearance). The bubble image path already solved this with
/// `.task(id: psycheMediaCacheKey(...))`; mirror it here with a cheap stat so a
/// same-path rewrite re-reads the file. Unlike psycheMediaCacheKey this takes the
/// already-resolved disk URL directly (no psyche:// re-resolve).
private func filePreviewFingerprint(_ url: URL) -> String {
    // Evaluated inline in `body` as a `.task(id:)` argument, so it runs on the
    // main actor on every body pass. `fileURL` can point into a mounted
    // external folder, where `stat()` on an unreachable volume blocks the main
    // thread — go through the shared TTL cache for the same reason
    // `psycheMediaCacheKey` does.
    let path = url.path
    if let cached = PsycheMediaCache.shared.fingerprint(for: path) {
        return cached
    }
    var st = stat()
    guard stat(path, &st) == 0 else { return url.absoluteString }
    let key = "\(url.absoluteString)|\(st.st_size)|\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
    PsycheMediaCache.shared.setFingerprint(key, for: path)
    return key
}

struct PsycheTextPreviewView: View {
    let fileURL: URL
    @Environment(\.dismiss) private var dismiss
    @State private var text: String = ""
    @State private var isLoading = true
    @State private var showShareSheet = false
    @State private var showFullPath = false

    var body: some View {
        NavigationView {
            ZStack {
                PsycheColors.bgSecondary.ignoresSafeArea()
                if isLoading {
                    ProgressView()
                } else {
                    PsycheTextView(text: text)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        PsycheIconView(systemName: "xmark.circle.fill")
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                }
                ToolbarItem(placement: .principal) {
                    PreviewTitleToggle(fileURL: fileURL, showFullPath: $showFullPath)
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            PrintHelper.printText(text, jobName: fileURL.lastPathComponent)
                        } label: {
                            PsycheLabel(AppLocalized("Print"), icon: .printer)
                        }
                        .disabled(text.isEmpty)
                        Button { showShareSheet = true } label: {
                            PsycheLabel(AppLocalized("Share"), icon: .share)
                        }
                    } label: {
                        PsycheIconView(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                PsycheShareSheet(url: fileURL)
            }
        }
        // Re-read when the file's mtime/size changes, not just on first
        // appearance, so an in-place rewrite shows current bytes.
        // [T-ios-file-preview-stale-cache]
        .task(id: filePreviewFingerprint(fileURL)) {
            await loadFileContent()
        }
    }

    private func loadFileContent() async {
        let url = fileURL
        let content: String = await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else {
                return "Unable to read file."
            }
            return String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .ascii)
                ?? "Unable to decode file content."
        }.value
        await MainActor.run {
            text = content
            isLoading = false
        }
    }
}

// MARK: - UITextView wrapper (TextKit 2 lazy layout)

private struct PsycheTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView(usingTextLayoutManager: true)
        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = .clear
        textView.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
        textView.textColor = .label
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        textView.dataDetectorTypes = []
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        if textView.text != text {
            textView.text = text
        }
    }
}

// MARK: - psyche:// Markdown Preview

/// On iPad the default `.sheet` presents as a ~540pt-wide form sheet which
/// wastes most of the screen for long-form markdown. iOS 18 introduced
/// `presentationSizing(.page)` to widen the form sheet to a more readable
/// page-style width. iPhone keeps the default behavior either way.
// Non-private so cross-file preview sheets (e.g. PsycheLinkPreviewView in
// WebPreviewSheet.swift) can reuse the same wide-sizing logic.
// [T-ios-html-preview-wide-sheet]
struct WideSheetSizingModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}

struct PsycheMarkdownPreviewView: View {
    let fileURL: URL
    @Environment(\.dismiss) private var dismiss
    @State private var markdownContent: String = ""
    @State private var isLoading = true
    @State private var showShareSheet = false
    @State private var showFullPath = false

    var body: some View {
        NavigationView {
            ZStack {
                PsycheColors.bgCanvas.ignoresSafeArea()
                if isLoading {
                    ProgressView()
                } else {
                    // [T-markdown-preview-paginate] PaginatedMarkdownView
                    // transparently degrades to a single ScrollView +
                    // SelectableMarkdownView for normal-sized files; only
                    // huge documents (> 50K chars) get split into
                    // LazyVStack segments so we don't trip CALayer's
                    // backing-store ceiling.
                    PaginatedMarkdownView(markdown: markdownContent)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        PsycheIconView(systemName: "xmark.circle.fill")
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                }
                ToolbarItem(placement: .principal) {
                    PreviewTitleToggle(fileURL: fileURL, showFullPath: $showFullPath)
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            PrintHelper.printText(markdownContent, jobName: fileURL.lastPathComponent)
                        } label: {
                            PsycheLabel(AppLocalized("Print"), icon: .printer)
                        }
                        .disabled(markdownContent.isEmpty)
                        Button { showShareSheet = true } label: {
                            PsycheLabel(AppLocalized("Share"), icon: .share)
                        }
                        Button {
                            VoiceOutputPlayer.shared.stopAll()
                            VoiceOutputPlayer.shared.enqueueSegmented(markdownContent, sessionId: VoiceOutputPlayer.manualOwnerId)
                        } label: {
                            PsycheLabel(AppLocalized("Read Aloud"), icon: .speakerQuiet)
                        }
                        .disabled(markdownContent.isEmpty)
                    } label: {
                        PsycheIconView(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                PsycheShareSheet(url: fileURL)
            }
        }
        .modifier(WideSheetSizingModifier())
        // Re-read on in-place rewrite (mtime/size change), not just first
        // appearance. [T-ios-file-preview-stale-cache]
        .task(id: filePreviewFingerprint(fileURL)) {
            await loadFileContent()
        }
    }

    private func loadFileContent() async {
        let url = fileURL
        let content: String = await Task.detached(priority: .userInitiated) {
            (try? String(contentsOf: url, encoding: .utf8)) ?? "Unable to read file."
        }.value
        await MainActor.run {
            markdownContent = content
            isLoading = false
        }
    }
}

// MARK: - psyche:// HTML Preview

struct PsycheHTMLPreviewView: View {
    let fileURL: URL
    var onExpand: ((WebViewHolder) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @StateObject private var holder: WebViewHolder
    @State private var showShareSheet = false
    @State private var showAddToHomeSheet = false
    @State private var desktopMode: Bool = false

    @State private var showFullPath = false

    init(fileURL: URL, sessionId: String? = nil, onExpand: ((WebViewHolder) -> Void)? = nil) {
        self.fileURL = fileURL
        self.onExpand = onExpand
        _holder = StateObject(wrappedValue: WebViewHolder(url: fileURL, localFile: true, sessionId: sessionId))
    }

    var body: some View {
        NavigationView {
            ReusableWebView(webView: holder.webView)
                .onAppear { holder.startIfNeeded() }
                .ignoresSafeArea()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { dismiss() } label: {
                            PsycheIconView(systemName: "xmark.circle.fill")
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                    }
                    ToolbarItem(placement: .principal) {
                        // Tap to toggle between the page/file label and the
                        // full file path. Web pageTitle wins over the filename
                        // when present, matching the previous behavior.
                        let label = showFullPath
                            ? fileURL.path
                            : (holder.pageTitle.isEmpty ? fileURL.lastPathComponent : holder.pageTitle)
                        Text(label)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .contentShape(Rectangle())
                            .onTapGesture { showFullPath.toggle() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        WebPreviewMoreMenu(
                            url: fileURL,
                            holder: holder,
                            allowOpenInSafari: false,
                            desktopMode: $desktopMode,
                            showShareSheet: $showShareSheet,
                            onExpand: { onExpand?(holder) },
                            onAddToHomeScreen: { showAddToHomeSheet = true }
                        )
                    }
                }
                .sheet(isPresented: $showShareSheet) {
                    PsycheShareSheet(url: fileURL)
                }
                .sheet(isPresented: $showAddToHomeSheet) {
                    WebAppAddToHomeSheet(htmlURL: fileURL,
                                      sourceSessionId: AIChatViewModel.activeSessionId)
                }
        }
        .presentationDetents([.large])
        // [T-ios-html-preview-wide-sheet] Widen to a page-style sheet on
        // iPad/Mac, matching PsycheMarkdownPreviewView. iPhone unaffected.
        .modifier(WideSheetSizingModifier())
        .presentationDragIndicator(.hidden)
        .preferredColorScheme(appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil)
    }
}


// MARK: - psyche:// Document Preview
//
// Documents (pdf / Office / iWork / rtf) are presented from AIChatView via
// SwiftUI's `.quickLookPreview($previewDocumentFile)` — see
// [T-ios-office-preview-toolbar] there. The previous
// UIViewControllerRepresentable wrapper (a bare QLPreviewController inside a
// .sheet) never got QuickLook's system chrome: inside a sheet QL is a child
// of the hosting controller, so no Done and no Share were installed. Its
// [T-ios-file-preview-stale-cache] reloadData() workaround is obsolete with
// the native presentation, which builds a fresh preview per open.
