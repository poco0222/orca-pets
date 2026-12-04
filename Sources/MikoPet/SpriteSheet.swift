import CoreGraphics
import Foundation
import ImageIO
import MikoPetCore

enum SpriteSheetError: Error, LocalizedError {
    case decodeFailed(URL)
    case invalidBadgeImage(badge: PetBadge, url: URL)
    case dimensionMismatch(expectedWidth: Int, expectedHeight: Int, actualWidth: Int, actualHeight: Int)
    case cropFailed(state: String, frameIndex: Int)

    var errorDescription: String? {
        switch self {
        case let .decodeFailed(url):
            return "Failed to decode spritesheet image at '\(url.path)'."
        case let .invalidBadgeImage(badge, url):
            return "Failed to decode badge '\(badge.rawValue)' at '\(url.path)'."
        case let .dimensionMismatch(expectedWidth, expectedHeight, actualWidth, actualHeight):
            return "Spritesheet size \(actualWidth)×\(actualHeight) does not match manifest \(expectedWidth)×\(expectedHeight)."
        case let .cropFailed(state, frameIndex):
            return "Failed to crop frame \(frameIndex) for state '\(state)'."
        }
    }
}

@MainActor
final class SpriteSheet {
    let manifest: AnimationManifest
    let badgeImages: [PetBadge: CGImage]
    private let assets: ResolvedAssets
    private var cache: StateFrameCache<[CGImage]>
    private var sharedImage: CGImage?
    private var failedStates: Set<PetStateName> = []

    init(assets: ResolvedAssets, maxCachedStates: Int = 4) throws {
        self.assets = assets
        manifest = assets.manifest
        cache = StateFrameCache(capacity: maxCachedStates)
        var images: [PetBadge: CGImage] = [:]
        for (badge, url) in assets.badgeURLs {
            guard let data = try? Data(contentsOf: url),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetType(source) as String? != "public.png" || BadgePNG.hasValidChunks(data),
                  let image = Self.decodedImage(from: source), image.width > 0, image.height > 0 else {
                throw SpriteSheetError.invalidBadgeImage(badge: badge, url: url)
            }
            images[badge] = image
        }
        badgeImages = images
        _ = try loadFrames(for: .idle)
    }

    private nonisolated static func decodedImage(from source: CGImageSource) -> CGImage? {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        return image
    }

    private nonisolated static func decode(_ url: URL, width: Int, height: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = decodedImage(from: source) else {
            throw SpriteSheetError.decodeFailed(url)
        }
        guard image.width == width, image.height == height else {
            throw SpriteSheetError.dimensionMismatch(expectedWidth: width, expectedHeight: height,
                                                     actualWidth: image.width, actualHeight: image.height)
        }
        return image
    }

    private nonisolated static func slice(
        _ name: String, assets: ResolvedAssets, shared: inout CGImage?,
        decodeSheet: (URL, Int, Int) throws -> CGImage = SpriteSheet.decode
    ) throws -> [CGImage] {
        let manifest = assets.manifest
        guard let state = manifest.states[name] else { throw SpriteSheetError.cropFailed(state: name, frameIndex: 0) }
        let width = state.frameWidth ?? manifest.frameWidth
        let height = state.frameHeight ?? manifest.frameHeight
        let image: CGImage
        let columns: Int
        let firstRow: Int
        let strideX: Int
        let strideY: Int
        if state.sheet == nil, let row = state.row, let url = assets.spritesheetURL {
            image = try shared ?? decodeSheet(url, manifest.expectedSheetWidth, manifest.expectedSheetHeight)
            shared = image
            columns = state.frames
            firstRow = row
            strideX = manifest.frameWidth
            strideY = manifest.frameHeight
        } else if let cols = state.columns, let rows = state.rows, let url = assets.declaredSheetURLs[name] {
            image = try decodeSheet(url, width * cols, height * rows)
            columns = cols
            firstRow = 0
            strideX = width
            strideY = height
        } else {
            throw SpriteSheetError.cropFailed(state: name, frameIndex: 0)
        }
        return try (0..<state.frames).map { index in
            let rect = CGRect(x: (index % columns) * strideX, y: (firstRow + index / columns) * strideY, width: width, height: height)
            guard let frame = image.cropping(to: rect) else { throw SpriteSheetError.cropFailed(state: name, frameIndex: index) }
            return frame
        }
    }

    func loadFrames(for state: PetStateName) throws -> [CGImage] {
        let resolved = manifest.resolvedStateName(for: state)
        if let frames = cache.frames(for: resolved) { return frames }
        let frames = try Self.slice(resolved.rawValue, assets: assets, shared: &sharedImage)
        cache.insert(frames, for: resolved)
        return frames
    }

    nonisolated static func decodeDeclaredFrames(for state: PetStateName, assets: ResolvedAssets) throws -> [CGImage] {
        var shared: CGImage?
        return try slice(state.rawValue, assets: assets, shared: &shared) { url, width, height in
            let image = try decode(url, width: width, height: height)
            // ImageIO crops can re-enter the HEIC decoder on each pixel read. Rasterize once before slicing.
            guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw SpriteSheetError.decodeFailed(url) }
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let pixels = bitmap.makeImage() else { throw SpriteSheetError.decodeFailed(url) }
            return pixels
        }
    }

    func verifyDeclaredAssets() throws {
        try Self.verifyDeclaredAssets(for: assets, shared: &sharedImage)
    }

    nonisolated static func verifyDeclaredAssets(for assets: ResolvedAssets) throws {
        var shared: CGImage?
        try verifyDeclaredAssets(for: assets, shared: &shared)
    }

    private nonisolated static func verifyDeclaredAssets(for assets: ResolvedAssets, shared: inout CGImage?) throws {
        // ImageIO can decode a PNG despite a truncated final chunk or a bad checksum.
        for url in Set(assets.declaredSheetURLs.values) {
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               CGImageSourceGetType(source) as String? == "public.png",
               !BadgePNG.hasValidChunks(try Data(contentsOf: url, options: .mappedIfSafe)) {
                throw SpriteSheetError.decodeFailed(url)
            }
        }
        for name in assets.manifest.states.keys.sorted() {
            _ = try slice(name, assets: assets, shared: &shared)
        }
    }

    func frame(for state: PetStateName, index: Int) -> CGImage? {
        guard !failedStates.contains(state) else { return nil }
        do {
            let frames = try loadFrames(for: state)
            return frames[min(max(index, 0), frames.count - 1)]
        } catch {
            failedStates.insert(state)
            NSLog("MikoPet: %@", error.localizedDescription)
            return nil
        }
    }

    func prewarm(states: [PetStateName]) {
        let candidates = states.map(manifest.resolvedStateName).filter { manifest.state(for: $0)?.sheet != nil }.prefix(cache.capacity - 1)
        guard !candidates.isEmpty else { return }
        Task(priority: .utility) {
            for state in candidates {
                guard cache.count < cache.capacity else { return }
                if cache.contains(state) { continue }
                let frames = await Task.detached(priority: .utility) { [assets] in
                    var shared: CGImage?
                    return try? Self.slice(state.rawValue, assets: assets, shared: &shared)
                }.value
                if let frames, cache.count < cache.capacity, !cache.contains(state) {
                    cache.insert(frames, for: state)
                }
            }
        }
    }
}
