import Foundation
import CryptoKit
import Photos
import UIKit
import Vision

struct LibraryPhoto: Identifiable {
    let asset: PHAsset
    let protection: String?
    var id: String { asset.localIdentifier }
    var pixelCount: Int { asset.pixelWidth * asset.pixelHeight }

    init(_ asset: PHAsset) {
        self.asset = asset
        if asset.isFavorite { protection = AppLocalized("Favorite") }
        else if asset.mediaSubtypes.contains(.photoLive) { protection = AppLocalized("Live Photo") }
        else if asset.burstIdentifier != nil { protection = AppLocalized("Burst") }
        else if asset.hasAdjustments { protection = AppLocalized("Edited") }
        else if !asset.canPerform(.delete) || !asset.sourceType.contains(.typeUserLibrary) {
            protection = AppLocalized("Read only")
        } else if PHAssetResource.assetResources(for: asset).contains(where: { $0.type == .alternatePhoto }) {
            protection = AppLocalized("Multiple originals")
        } else { protection = nil }
    }

    func matches(_ other: PHAsset) -> Bool {
        asset.localIdentifier == other.localIdentifier && asset.modificationDate == other.modificationDate
            && asset.pixelWidth == other.pixelWidth && asset.pixelHeight == other.pixelHeight
            && asset.mediaSubtypes == other.mediaSubtypes && asset.isFavorite == other.isFavorite
            && asset.hasAdjustments == other.hasAdjustments && !other.isHidden
    }
}

struct LibraryPhotoGroup: Identifiable {
    let id = UUID()
    let identical: Bool
    let photos: [LibraryPhoto]
    var keeperID: String
    var selected = Set<String>()

    init(assets: [PHAsset], identical: Bool) {
        self.identical = identical
        let sorted = assets.map(LibraryPhoto.init).sorted { left, right in
            if left.asset.isFavorite != right.asset.isFavorite { return left.asset.isFavorite }
            if (left.protection != nil) != (right.protection != nil) { return left.protection != nil }
            if left.pixelCount != right.pixelCount { return left.pixelCount > right.pixelCount }
            return (left.asset.creationDate ?? .distantFuture) < (right.asset.creationDate ?? .distantFuture)
        }
        photos = sorted
        keeperID = sorted[0].id
    }

    var removable: Set<String> {
        Set(photos.lazy.filter { $0.id != keeperID && $0.protection == nil }.map(\.id))
    }

    mutating func keep(_ id: String) {
        guard photos.contains(where: { $0.id == id }) else { return }
        keeperID = id
        selected.remove(id)
    }

    mutating func toggle(_ photo: LibraryPhoto) {
        guard photo.id != keeperID, photo.protection == nil else { return }
        if !selected.insert(photo.id).inserted { selected.remove(photo.id) }
    }
}

struct LibraryPhotoScan {
    var total = 0
    var inspected = 0
    var skipped = 0
    var groups: [LibraryPhotoGroup] = []
}

/// Bridge PhotoKit callbacks with prompt cancellation. PhotoKit may call a
/// completion before it returns a request ID, or more than once for an image.
private final class PhotoRead<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value?, Never>?
    private var stop: (() -> Void)?
    private var ended = false
    private var cancelled = false

    func load(_ start: (@escaping (Value?) -> Void) -> () -> Void) async -> Value? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                guard !ended else {
                    lock.unlock()
                    continuation.resume(returning: nil)
                    return
                }
                self.continuation = continuation
                lock.unlock()
                let cancel = start { [self] in finish($0, cancel: false) }
                lock.lock()
                if !ended { stop = cancel }
                let shouldCancel = cancelled
                lock.unlock()
                if shouldCancel { cancel() }
            }
        } onCancel: {
            self.finish(nil, cancel: true)
        }
    }

    private func finish(_ value: Value?, cancel: Bool) {
        lock.lock()
        guard !ended else { lock.unlock(); return }
        ended = true
        cancelled = cancel
        let waiter = continuation
        let handler = stop
        continuation = nil
        stop = nil
        lock.unlock()
        if cancel { handler?() }
        waiter?.resume(returning: value)
    }
}

enum LibraryPhotoIO {
    static func image(_ asset: PHAsset, pixels: CGFloat, network: Bool) async -> UIImage? {
        let manager = PHImageManager.default()
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = network
        options.resizeMode = .fast
        options.deliveryMode = .highQualityFormat
        options.version = .current
        return await PhotoRead<UIImage>().load { finish in
            let id = manager.requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels),
                                          contentMode: .aspectFit, options: options) { image, info in
                if (info?[PHImageCancelledKey] as? Bool) == true || info?[PHImageErrorKey] != nil {
                    finish(nil)
                } else if image == nil || (info?[PHImageResultIsDegradedKey] as? Bool) != true {
                    finish(image)
                }
            }
            return { manager.cancelImageRequest(id) }
        }
    }

    /// Hash a single, unedited original only for close candidates. Never
    /// treat the same thumbnail, filename or file size as proof of identity.
    static func originalDigest(_ asset: PHAsset, network: Bool) async -> Data? {
        guard !asset.hasAdjustments, !asset.mediaSubtypes.contains(.photoLive) else { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        guard resources.count == 1, let photo = resources.first, photo.type == .photo else { return nil }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = network
        let manager = PHAssetResourceManager.default()
        return await PhotoRead<Data>().load { finish in
            var digest = SHA256()
            var received = false
            let id = manager.requestData(for: photo, options: options) { chunk in
                digest.update(data: chunk)
                if !chunk.isEmpty { received = true }
            } completionHandler: { error in
                finish(error == nil && received ? Data(digest.finalize()) : nil)
            }
            return { manager.cancelDataRequest(id) }
        }
    }
}

/// The grid and two independent 64-bit fingerprints are used for candidate
/// retrieval only. Preserve color so the same layout with different pictures
/// does not count as a match.
private struct PhotoSignature {
    let grid: [UInt8]
    let gradient: UInt64
    let light: UInt64
    let aspect: Double

    init?(_ image: UIImage, asset: PHAsset) {
        guard let cg = image.cgImage, asset.pixelHeight > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 16, height: 16,
                                          bitsPerComponent: 8, bytesPerRow: 64,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                            | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(cg, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            return true
        }
        guard rendered else { return nil }
        var luminance = [Int]()
        luminance.reserveCapacity(256)
        var grid = [UInt8]()
        grid.reserveCapacity(448)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let y = (Int(pixels[i]) * 77 + Int(pixels[i + 1]) * 150 + Int(pixels[i + 2]) * 29) >> 8
            luminance.append(y)
            grid.append(UInt8(y))
        }
        let average = luminance.reduce(0, +) / 256
        var grad: UInt64 = 0, light: UInt64 = 0
        for y in 0..<8 {
            for x in 0..<8 {
                let i = y * 32 + x * 2
                let bit = UInt64(1) << (8 * y + x)
                let left = luminance[i] + luminance[i + 16]
                let right = luminance[i + 1] + luminance[i + 17]
                if left < right { grad |= bit }
                if left + right >= average * 4 { light |= bit }
                for c in 0..<3 {
                    let start = i * 4 + c
                    let upper = Int(pixels[start]) + Int(pixels[start + 4])
                    let lower = Int(pixels[start + 64]) + Int(pixels[start + 68])
                    grid.append(UInt8((upper + lower) / 4))
                }
            }
        }
        self.grid = grid
        gradient = grad
        self.light = light
        aspect = Double(asset.pixelWidth) / Double(asset.pixelHeight)
    }

    var buckets: [UInt32] {
        var keys = [UInt32]()
        for (index, bits) in [gradient, light].enumerated() {
            for band in 0..<4 {
                let part = UInt32(truncatingIfNeeded: bits >> (16 * band)) & 0xffff
                keys.append(UInt32(index * 4 + band) << 16 | part)
            }
        }
        return keys
    }

    func difference(from other: Self) -> Int? {
        guard abs(aspect / other.aspect - 1) < 0.075,
              (light ^ other.light).nonzeroBitCount <= 13,
              (gradient ^ other.gradient).nonzeroBitCount <= 22 else { return nil }
        var distance = 0
        let limit = 14 * grid.count
        for i in grid.indices {
            distance += abs(Int(grid[i]) - Int(other.grid[i]))
            if distance > limit { return nil }
        }
        return distance
    }

    static func features(_ image: UIImage) -> VNFeaturePrintObservation? {
        guard let cg = image.cgImage else { return nil }
        let request = VNGenerateImageFeaturePrintRequest()
        if #available(iOS 17.0, *) { request.revision = VNGenerateImageFeaturePrintRequestRevision2 }
        else { request.revision = VNGenerateImageFeaturePrintRequestRevision1 }
        request.imageCropAndScaleOption = .scaleFit
        do {
            try VNImageRequestHandler(cgImage: cg).perform([request])
            return request.results?.first as? VNFeaturePrintObservation
        } catch { return nil }
    }

    static func similar(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) -> Bool {
        guard a.requestRevision == b.requestRevision else { return false }
        var distance: Float = .infinity
        do { try a.computeDistance(&distance, to: b) } catch { return false }
        // Conservative starting thresholds. Vision revisions use different
        // distance scales. No visual match is ever auto-selected for removal.
        return distance.isFinite && distance < (a.requestRevision == 1 ? 5.5 : 0.32)
    }
}

enum PhotoLibraryScanner {
    private struct Anchor {
        let position: Int
        let signature: PhotoSignature
        var matches = [Int]()
        var allIdentical = true
        var digest: Data?
        var attemptedDigest = false
    }

    struct Album: Identifiable {
        let collection: PHAssetCollection
        var id: String { collection.localIdentifier }
        var name: String { collection.localizedTitle ?? AppLocalized("Album") }
    }

    struct Progress {
        let inspected: Int
        let total: Int
        let groups: Int
        let skipped: Int
    }

    static func albums() async -> [Album] {
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var result = [Album]()
        collections.enumerateObjects { collection, _, _ in
            if collection.estimatedAssetCount != 0 { result.append(Album(collection: collection)) }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func scan(days: Int, album: Album?, network: Bool,
                     progress: @escaping @MainActor (Progress) -> Void) async throws -> LibraryPhotoScan {
        let options = PHFetchOptions()
        var conditions = [NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)]
        if days > 0, let start = Calendar.current.date(byAdding: .day, value: -days, to: Date()) {
            conditions.append(NSPredicate(format: "creationDate >= %@", start as NSDate))
        }
        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: conditions)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = true
        let assets: PHFetchResult<PHAsset>
        if let album { assets = PHAsset.fetchAssets(in: album.collection, options: options) }
        else { assets = PHAsset.fetchAssets(with: options) }

        var anchors = [Anchor]()
        var buckets = [UInt32: [Int]]()
        var result = LibraryPhotoScan(total: assets.count)
        var groupCount = 0
        let prints = NSCache<NSNumber, VNFeaturePrintObservation>()
        prints.countLimit = 128
        var lastReport = Date.distantPast
        for i in 0..<assets.count {
            try Task.checkCancellation()
            if Date().timeIntervalSince(lastReport) >= 0.14 {
                await progress(.init(inspected: i, total: assets.count, groups: groupCount, skipped: result.skipped))
                lastReport = Date()
            }
            let asset = assets.object(at: i)
            result.inspected += 1
            guard let image = await LibraryPhotoIO.image(asset, pixels: 320, network: network),
                  let signature = autoreleasepool(invoking: { PhotoSignature(image, asset: asset) }) else {
                result.skipped += 1
                continue
            }
            // Bound work for large libraries and runs of nearly blank images.
            // Adjacent shots can still match when all fingerprint bands differ.
            let keys = signature.buckets
            var candidates = Set(anchors.indices.suffix(12))
            for key in keys {
                if let indices = buckets[key] { candidates.formUnion(indices) }
            }
            var closest = [(Int, Int)]()
            for j in candidates {
                if let score = signature.difference(from: anchors[j].signature) { closest.append((j, score)) }
            }
            closest.sort { a, b in a.1 == b.1 ? a.0 > b.0 : a.1 < b.1 }
            var visualMatch: Int?
            var exactMatch: Int?
            var features: VNFeaturePrintObservation?
            var digest: Data?
            var attemptedDigest = false
            for (j, distance) in closest.prefix(6) {
                try Task.checkCancellation()
                let anchor = assets.object(at: anchors[j].position)
                if distance <= signature.grid.count * 2, asset.pixelWidth == anchor.pixelWidth,
                   asset.pixelHeight == anchor.pixelHeight {
                    if !attemptedDigest {
                        digest = await LibraryPhotoIO.originalDigest(asset, network: network)
                        attemptedDigest = true
                    }
                    if let digest {
                        if !anchors[j].attemptedDigest {
                            anchors[j].digest = await LibraryPhotoIO.originalDigest(anchor, network: network)
                            anchors[j].attemptedDigest = true
                        }
                        if digest == anchors[j].digest { exactMatch = j; break }
                    }
                }
                guard visualMatch == nil else { continue }
                if features == nil { features = autoreleasepool { PhotoSignature.features(image) } }
                guard let features else { continue }
                let key = NSNumber(value: j)
                var other = prints.object(forKey: key)
                if other == nil, let preview = await LibraryPhotoIO.image(anchor, pixels: 320, network: network) {
                    other = autoreleasepool { PhotoSignature.features(preview) }
                    if let other { prints.setObject(other, forKey: key) }
                }
                if let other, PhotoSignature.similar(features, other) { visualMatch = j }
            }
            if let match = exactMatch ?? visualMatch {
                // Always compare against the original representative. Don't
                // turn A≈B and B≈C into an unverified A≈C deletion group.
                if anchors[match].matches.isEmpty { groupCount += 1 }
                anchors[match].matches.append(i)
                if exactMatch == nil { anchors[match].allIdentical = false }
            } else {
                let j = anchors.count
                anchors.append(Anchor(position: i, signature: signature, digest: digest, attemptedDigest: attemptedDigest))
                if let features { prints.setObject(features, forKey: NSNumber(value: j)) }
                for key in keys {
                    if buckets[key]?.count == 16 { buckets[key]?.removeFirst() }
                    buckets[key, default: []].append(j)
                }
            }
        }
        try Task.checkCancellation()
        for anchor in anchors where !anchor.matches.isEmpty {
            try Task.checkCancellation()
            let items = ([anchor.position] + anchor.matches).map { assets.object(at: $0) }
            result.groups.append(LibraryPhotoGroup(assets: items, identical: anchor.allIdentical))
        }
        result.groups.sort { lhs, rhs in
            if lhs.identical != rhs.identical { return lhs.identical }
            return lhs.photos.count > rhs.photos.count
        }
        return result
    }

    enum ChangeError: LocalizedError {
        case stale, empty
        var errorDescription: String? {
            switch self {
            case .stale: return AppLocalized("Your photo library or permissions changed. Scan again before making changes.")
            case .empty: return AppLocalized("Choose photos first.")
            }
        }
    }

    /// A snapshot includes every intended removal AND the photo promised to
    /// remain in each affected group. Refetch every item at confirmation.
    struct Selection {
        let removals: [LibraryPhoto]
        let keepers: [LibraryPhoto]

        init(groups: [LibraryPhotoGroup]) {
            let active = groups.filter { !$0.selected.isEmpty }
            removals = active.flatMap { group in
                let allowed = group.removable.intersection(group.selected)
                return group.photos.filter { allowed.contains($0.id) }
            }
            keepers = active.compactMap { group in group.photos.first { $0.id == group.keeperID } }
        }
    }

    static func delete(_ selection: Selection) async throws {
        guard !selection.removals.isEmpty, !selection.keepers.isEmpty else { throw ChangeError.empty }
        let ids = Set(selection.removals.map(\.id))
        guard ids.isDisjoint(with: selection.keepers.map(\.id)) else { throw ChangeError.stale }
        let reviewed = selection.removals + selection.keepers
        let assets = try validated(reviewed)
        var removals = [PHAsset]()
        for asset in assets where ids.contains(asset.localIdentifier) {
            guard LibraryPhoto(asset).protection == nil else { throw ChangeError.stale }
            removals.append(asset)
        }
        guard removals.count == ids.count else { throw ChangeError.stale }
        try Task.checkCancellation()
        let confirmed = removals
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(confirmed as NSArray)
        }
    }

    static func saveKeepers(_ keepers: [LibraryPhoto], album: String) async throws {
        let assets = try validated(keepers)
        guard !assets.isEmpty, !album.isEmpty else { throw ChangeError.empty }
        try Task.checkCancellation()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: album)
            request.addAssets(assets as NSArray)
        }
    }

    private static func validated(_ reviewed: [LibraryPhoto]) throws -> [PHAsset] {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { throw ChangeError.stale }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: reviewed.map(\.id), options: nil)
        var current = [String: PHAsset]()
        result.enumerateObjects { asset, _, _ in current[asset.localIdentifier] = asset }
        return try reviewed.map { item in
            guard let asset = current[item.id], item.matches(asset) else { throw ChangeError.stale }
            return asset
        }
    }
}
