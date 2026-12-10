import Foundation
import Photos
import Vision
import CoreGraphics
import UIKit
import NexCore

/// What the photo cleaner looks for.
public enum CleanerCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case similar, screenshots, blurry, bursts, largeVideos
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .similar: "Duplicates and similar"
        case .screenshots: "Screenshots"
        case .blurry: "Blurry photos"
        case .bursts: "Bursts"
        case .largeVideos: "Large videos"
        }
    }
    public var symbol: String {
        switch self {
        case .similar: "square.on.square"
        case .screenshots: "camera.viewfinder"
        case .blurry: "drop.degreesign"
        case .bursts: "square.stack.3d.down.right"
        case .largeVideos: "video"
        }
    }
}

/// One group of assets to review. `suggested` are the ones pre-selected for deletion.
public struct CleanerGroup: Sendable, Identifiable, Hashable {
    public let id: String
    public let category: CleanerCategory
    public let assetIDs: [String]
    public let suggested: Set<String>
    public var bytes: Int64
    /// Extra text per asset (sizes, durations, "Best").
    public var labels: [String: String] = [:]
}

public struct CleanerReport: Sendable {
    public var groups: [CleanerGroup] = []
    public var scanned = 0
    public func groups(_ c: CleanerCategory) -> [CleanerGroup] { groups.filter { $0.category == c } }
}

/// Union-find grouping of near neighbours in a date-sorted list (O(n·window)).
enum SimilarGrouper {
    static func group(count: Int, window: Int, isMatch: (Int, Int) -> Bool) -> [[Int]] {
        var parent = Array(0..<count)
        func find(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for i in 0..<count {
            for j in max(0, i - window)..<i where isMatch(j, i) {
                let a = find(j), b = find(i)
                if a != b { parent[b] = a }
            }
        }
        var groups: [Int: [Int]] = [:]
        for i in 0..<count { groups[find(i), default: []].append(i) }
        return groups.values.filter { $0.count > 1 }.map { $0.sorted() }.sorted { $0[0] < $1[0] }
    }
}

/// Sharpness as the variance of the Laplacian on a small grayscale copy. Below ~60 looks blurry.
enum BlurMeter {
    static func score(_ image: CGImage, side: Int = 256) -> Double {
        let scale = Double(side) / Double(max(image.width, image.height))
        let w = max(3, Int(Double(image.width) * min(1, scale))), h = max(3, Int(Double(image.height) * min(1, scale)))
        var gray = [UInt8](repeating: 0, count: w * h)
        let ok = gray.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return 0 }
        var sum = 0.0, sumSq = 0.0, n = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let c = Int(gray[y * w + x]) * 4
                let lap = Double(c - Int(gray[y * w + x - 1]) - Int(gray[y * w + x + 1]) - Int(gray[(y - 1) * w + x]) - Int(gray[(y + 1) * w + x]))
                sum += lap; sumSq += lap * lap; n += 1
            }
        }
        guard n > 0 else { return 0 }
        let mean = sum / n
        return sumSq / n - mean * mean
    }
}

/// Scans the photo library. Read-only: deleting happens only from the review screen, through iOS's own confirmation.
public struct PhotoCleanerScan: ToolOperation {
    public enum Scope: Int, CaseIterable, Codable, Sendable, Identifiable {
        case recent500 = 500, recent2000 = 2000, recent10000 = 10000, all = 0
        public var id: Int { rawValue }
        public var title: String {
            switch self {
            case .recent500: "Latest 500"
            case .recent2000: "Latest 2,000"
            case .recent10000: "Latest 10,000"
            case .all: "Whole library"
            }
        }
    }

    public enum Strictness: String, CaseIterable, Codable, Sendable, Identifiable {
        case exact, similar, loose
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .exact: "Exact duplicates"
            case .similar: "Similar"
            case .loose: "Loosely similar"
            }
        }
        /// Feature-print distance (revision 2 prints, 0 = identical).
        var threshold: Float {
            switch self {
            case .exact: 0.08
            case .similar: 0.35
            case .loose: 0.55
            }
        }
    }

    public struct Options: Codable, Sendable, Hashable {
        public var categories: Set<CleanerCategory> = Set(CleanerCategory.allCases)
        public var scope: Scope = .recent2000
        public var strictness: Strictness = .similar
        /// Laplacian variance below this counts as blurry.
        public var blurThreshold = 60.0
        /// Videos at least this big (MB).
        public var videoMinMB = 200
        public init() {}
    }

    public var toolID: String { PhotoCleanerTool.id }
    public init() {}

    public func run(options o: Options, context: JobContext) async throws -> CleanerReport {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw JobFailure("Allow NexUtility to access your photos in Settings › Privacy › Photos.")
        }
        var report = CleanerReport()

        if o.categories.contains(.screenshots) {
            let fetch = PHFetchOptions()
            fetch.predicate = NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
            fetch.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let ids = Self.ids(PHAsset.fetchAssets(with: .image, options: fetch))
            if !ids.isEmpty {
                report.groups.append(CleanerGroup(id: "screenshots", category: .screenshots, assetIDs: ids, suggested: [], bytes: 0))
            }
        }

        if o.categories.contains(.bursts) {
            let fetch = PHFetchOptions()
            fetch.includeAllBurstAssets = true
            fetch.predicate = NSPredicate(format: "burstIdentifier != nil")
            fetch.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            var bursts: [String: [PHAsset]] = [:]
            PHAsset.fetchAssets(with: .image, options: fetch).enumerateObjects { a, _, _ in
                if let b = a.burstIdentifier { bursts[b, default: []].append(a) }
            }
            for (id, assets) in bursts where assets.count > 1 {
                // Keep the picks (or the key photo); suggest the rest.
                var keep = assets.filter { $0.burstSelectionTypes.contains(.userPick) || $0.isFavorite }
                if keep.isEmpty { keep = assets.filter { $0.burstSelectionTypes.contains(.autoPick) || $0.representsBurst }.prefix(1).map { $0 } }
                if keep.isEmpty, let first = assets.first { keep = [first] }
                let keepIDs = Set(keep.map(\.localIdentifier))
                let ids = assets.map(\.localIdentifier)
                report.groups.append(CleanerGroup(id: "burst-\(id)", category: .bursts, assetIDs: ids,
                                                  suggested: Set(ids).subtracting(keepIDs), bytes: 0,
                                                  labels: Dictionary(uniqueKeysWithValues: keepIDs.map { ($0, "Keep") })))
            }
        }

        if o.categories.contains(.largeVideos) {
            let fetch = PHFetchOptions()
            fetch.sortDescriptors = [NSSortDescriptor(key: "duration", ascending: false)]
            var big: [(String, Int64)] = []
            let videos = PHAsset.fetchAssets(with: .video, options: fetch)
            videos.enumerateObjects { a, i, stop in
                let size = PhotoAssetSize.bytes(a)
                if size >= Int64(o.videoMinMB) * 1_000_000 { big.append((a.localIdentifier, size)) }
                if i > 3000 { stop.pointee = true }
            }
            big.sort { $0.1 > $1.1 }
            if !big.isEmpty {
                report.groups.append(CleanerGroup(id: "videos", category: .largeVideos, assetIDs: big.map(\.0), suggested: [],
                                                  bytes: big.reduce(0) { $0 + $1.1 },
                                                  labels: Dictionary(uniqueKeysWithValues: big.map {
                                                      ($0.0, ByteCountFormatter.string(fromByteCount: $0.1, countStyle: .file)) })))
            }
        }

        if o.categories.contains(.similar) || o.categories.contains(.blurry) {
            try scanPhotos(options: o, context: context, report: &report)
        }
        return report
    }

    private func scanPhotos(options o: Options, context: JobContext, report: inout CleanerReport) throws {
        let fetch = PHFetchOptions()
        fetch.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        fetch.predicate = NSPredicate(format: "(mediaSubtypes & %d) == 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
        if o.scope != .all { fetch.fetchLimit = o.scope.rawValue }
        let result = PHAsset.fetchAssets(with: .image, options: fetch)
        var assets: [PHAsset] = []
        result.enumerateObjects { a, _, _ in assets.append(a) }
        assets.reverse()   // oldest first, so neighbours in time sit together

        let manager = PHImageManager.default()
        let request = PHImageRequestOptions()
        request.isSynchronous = true
        request.deliveryMode = .highQualityFormat
        request.resizeMode = .fast
        request.isNetworkAccessAllowed = false

        var prints: [VNFeaturePrintObservation?] = Array(repeating: nil, count: assets.count)
        var sharpness: [Double] = Array(repeating: 0, count: assets.count)
        for (i, asset) in assets.enumerated() {
            try context.checkCancellation()
            if i % 20 == 0 { context.report(Double(i) / Double(max(1, assets.count)), "Looking at photo \(i + 1) of \(assets.count)") }
            autoreleasepool {
                var thumb: CGImage?
                manager.requestImage(for: asset, targetSize: CGSize(width: 360, height: 360), contentMode: .aspectFit, options: request) { img, _ in
                    thumb = img?.cgImage
                }
                guard let thumb else { return }
                sharpness[i] = BlurMeter.score(thumb)
                if o.categories.contains(.similar) {
                    let req = VNGenerateImageFeaturePrintRequest()
                    try? VNImageRequestHandler(cgImage: thumb).perform([req])
                    prints[i] = req.results?.first
                }
            }
        }
        report.scanned = assets.count

        if o.categories.contains(.similar) {
            let threshold = o.strictness.threshold
            let groups = SimilarGrouper.group(count: assets.count, window: 8) { a, b in
                guard let pa = prints[a], let pb = prints[b] else { return false }
                // Only photos taken within 10 minutes of each other count as the same moment.
                if let da = assets[a].creationDate, let db = assets[b].creationDate, abs(da.timeIntervalSince(db)) > 600,
                   o.strictness != .exact { return false }
                var d: Float = 0
                guard (try? pa.computeDistance(&d, to: pb)) != nil else { return false }
                return d <= threshold
            }
            for g in groups {
                // Keep a favourite, else the sharpest, then the biggest.
                let best = g.max { a, b in
                    let fa = assets[a].isFavorite, fb = assets[b].isFavorite
                    if fa != fb { return fb }
                    if abs(sharpness[a] - sharpness[b]) > 5 { return sharpness[a] < sharpness[b] }
                    return assets[a].pixelWidth * assets[a].pixelHeight < assets[b].pixelWidth * assets[b].pixelHeight
                } ?? g[0]
                let ids = g.map { assets[$0].localIdentifier }
                let keep = assets[best].localIdentifier
                report.groups.append(CleanerGroup(id: "similar-\(ids[0])", category: .similar, assetIDs: ids,
                                                  suggested: Set(ids).subtracting([keep]), bytes: 0, labels: [keep: "Best"]))
            }
        }

        if o.categories.contains(.blurry) {
            let blurry = assets.indices.filter { sharpness[$0] > 0 && sharpness[$0] < o.blurThreshold && !assets[$0].isFavorite }
            if !blurry.isEmpty {
                let ids = blurry.reversed().map { assets[$0].localIdentifier }
                report.groups.append(CleanerGroup(id: "blurry", category: .blurry, assetIDs: ids, suggested: [], bytes: 0))
            }
        }
    }

    static func ids(_ result: PHFetchResult<PHAsset>) -> [String] {
        var ids: [String] = []
        ids.reserveCapacity(result.count)
        result.enumerateObjects { a, _, _ in ids.append(a.localIdentifier) }
        return ids
    }
}

enum PhotoAssetSize {
    /// Original file size (Photos keeps it on the resource; 0 when unknown).
    static func bytes(_ asset: PHAsset) -> Int64 {
        PHAssetResource.assetResources(for: asset).reduce(Int64(0)) { sum, r in
            sum + ((r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0)
        }
    }

    static func bytes(ids: [String]) -> Int64 {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var total: Int64 = 0
        fetch.enumerateObjects { a, _, _ in total += bytes(a) }
        return total
    }
}
