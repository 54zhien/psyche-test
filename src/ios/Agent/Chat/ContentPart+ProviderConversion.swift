//  [ContentPart] -> provider wire formats: Anthropic content blocks (with the
//  JSON / media-type helpers, private to this file) and Gemini parts.

import CryptoKit
import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

/// Shared across request builders. Hash the final bytes (after any resize),
/// since a media reference can be overwritten and reused by a later turn.
final class ImageBase64Cache: @unchecked Sendable {
    static let shared = ImageBase64Cache()
    private static let budget = 32 * 1024 * 1024
    private static let fingerprintBudget = 4 * 1024 * 1024
    private static let recentLimit = 4

    // Boxing keeps the Swift String storage shared even when an NSString
    // bridge would otherwise materialize a second copy of a large payload.
    private final class Entry {
        let value: String
        init(_ value: String) { self.value = value }
    }

    private let entries = NSCache<NSData, Entry>()
    private var warningObserver: NSObjectProtocol?

    // A small set of immutable byte snapshots avoids hashing the same images
    // on every tool round. Reuse a digest only after full byte equality.
    private let lock = NSLock()
    private var recent: [(bytes: Data, key: NSData)] = []

    private init() {
        entries.totalCostLimit = Self.budget - Self.fingerprintBudget
        entries.countLimit = 256
        warningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.recent.removeAll() }
            self.entries.removeAllObjects()
        }
    }

    deinit {
        if let warningObserver { NotificationCenter.default.removeObserver(warningObserver) }
    }

    private func cacheKey(for data: Data) -> NSData {
        let small = data.count <= Self.fingerprintBudget / Self.recentLimit
        if small {
            let candidates = lock.withLock { recent }
            if let match = candidates.first(where: { $0.bytes == data }) { return match.key }
        }
        var fingerprint = Data(SHA256.hash(data: data))
        withUnsafeBytes(of: data.count) { fingerprint.append(contentsOf: $0) }
        let key = fingerprint as NSData
        if small {
            // Copy just this range. Data slices can retain a much larger file.
            let snapshot = data.withUnsafeBytes { Data($0) }
            lock.withLock {
                if recent.count == Self.recentLimit { recent.removeFirst() }
                recent.append((snapshot, key))
            }
        }
        return key
    }

    func encode(_ data: Data) -> String {
        guard data.count <= Self.budget / 4 else { return data.base64EncodedString() }
        let key = cacheKey(for: data)
        if let hit = entries.object(forKey: key) { return hit.value }
        let value = data.base64EncodedString()
        entries.setObject(Entry(value), forKey: key, cost: value.utf8.count)
        return value
    }
}

// MARK: - Anthropic Conversion

extension Array where Element == ContentPart {
    /// Convert to Anthropic MessageParameter.Message.Content,
    /// loading media files as base64 via the store.
    func toAnthropicContent(store: ChatStore) async -> MessageParameter.Message.Content {
        var objects: [MessageParameter.Message.Content.ContentObject] = []

        for part in self {
            switch part {
            case .text(let s):
                objects.append(.text(s))

            case .mediaRef(let ref):
                // [T-paste-mediaref] Same gate as toAgentMessage: pasted text
                // is content, not an image, and must never be base64'd as one.
                if PastePlaceholder.isPastedTextRef(ref) {
                    if let data = await store.loadMediaData(ref),
                       let s = String(data: data, encoding: .utf8) {
                        objects.append(.text(s))
                    } else {
                        objects.append(.text(PastePlaceholder.unavailableMarker))
                    }
                } else if let data = await store.loadMediaData(ref) {
                    let base64 = ImageBase64Cache.shared.encode(data)
                    let mediaType = anthropicMediaType(for: ref.mimeType)
                    objects.append(.image(.init(type: .base64, mediaType: mediaType, data: base64)))
                }

            case .toolUse(let tu):
                let input = parseJSONToDynamicContent(tu.input)
                objects.append(.toolUse(tu.toolUseId, tu.name, input))

            case .toolResult(let tr):
                objects.append(.toolResult(tr.toolUseId, tr.output, isError: !tr.success))
            }
        }

        if objects.count == 1, case .text(let s) = objects[0] {
            return .text(s)
        }
        return .list(objects)
    }
}

private func anthropicMediaType(for mimeType: String) -> MessageParameter.Message.Content.ImageSource.MediaType {
    switch mimeType.lowercased() {
    case "image/png": return .png
    case "image/gif": return .gif
    case "image/webp": return .webp
    default: return .jpeg
    }
}

/// Convert JSON string to Anthropic's DynamicContent input format.
private func parseJSONToDynamicContent(_ json: String) -> MessageResponse.Content.Input {
    guard let data = json.data(using: .utf8),
          let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return ["input": .string(json)]
    }
    var result: MessageResponse.Content.Input = [:]
    for (key, value) in dict {
        if let s = value as? String {
            result[key] = .string(s)
        } else if let n = value as? NSNumber {
            if CFBooleanGetTypeID() == CFGetTypeID(n) {
                result[key] = .bool(n.boolValue)
            } else {
                result[key] = .integer(n.intValue)
            }
        }
    }
    return result
}

func parseJSONToDict(_ json: String) -> [String: Any] {
    guard let data = json.data(using: .utf8),
          let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return [:]
    }
    return dict
}

// MARK: - Gemini Conversion

extension Array where Element == ContentPart {
    /// Convert to Gemini parts array [[String: Any]],
    /// loading media files as base64 via the store.
    func toGeminiParts(store: ChatStore) async -> [[String: Any]] {
        var parts: [[String: Any]] = []

        for part in self {
            switch part {
            case .text(let s):
                parts.append(["text": s])

            case .mediaRef(let ref):
                // [T-paste-mediaref] Pasted text inlines as a text part.
                if PastePlaceholder.isPastedTextRef(ref) {
                    if let data = await store.loadMediaData(ref),
                       let s = String(data: data, encoding: .utf8) {
                        parts.append(["text": s])
                    } else {
                        parts.append(["text": PastePlaceholder.unavailableMarker])
                    }
                } else if let data = await store.loadMediaData(ref) {
                    let base64 = ImageBase64Cache.shared.encode(data)
                    parts.append([
                        "inlineData": [
                            "mimeType": ref.mimeType,
                            "data": base64,
                        ]
                    ])
                }

            case .toolUse(let tu):
                let args = parseJSONToDict(tu.input)
                parts.append(GeminiConversation.functionCallPart(
                    name: tu.name, args: args
                ))

            case .toolResult(let tr):
                var response: [String: Any] = [
                    "output": tr.output,
                    "success": tr.success,
                ]
                if let ref = tr.mediaRef, let data = await store.loadMediaData(ref) {
                    response["image_base64"] = ImageBase64Cache.shared.encode(data)
                    response["image_mime_type"] = ref.mimeType
                }
                parts.append(GeminiConversation.functionResponsePart(
                    name: "", response: response
                ))
            }
        }

        return parts
    }
}
