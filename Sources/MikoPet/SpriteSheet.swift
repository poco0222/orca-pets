import CoreGraphics
import Foundation
import ImageIO
import MikoPetCore

enum SpriteSheetError: Error, LocalizedError {
    case decodeFailed(URL)
    case dimensionMismatch(expectedWidth: Int, expectedHeight: Int, actualWidth: Int, actualHeight: Int)
    case cropFailed(state: PetStateName, frameIndex: Int)

    var errorDescription: String? {
        switch self {
        case let .decodeFailed(url):
            return "Failed to decode spritesheet image at '\(url.path)'."
        case let .dimensionMismatch(expectedWidth, expectedHeight, actualWidth, actualHeight):
            return "Spritesheet size \(actualWidth)×\(actualHeight) does not match manifest \(expectedWidth)×\(expectedHeight)."
        case let .cropFailed(state, frameIndex):
            return "Failed to crop frame \(frameIndex) for state '\(state.rawValue)'."
        }
    }
}

@MainActor
final class SpriteSheet {
    let manifest: AnimationManifest
    private let assets: ResolvedAssets
    private var cache: StateFrameCache<[CGImage]>
    private var sharedImage: CGImage?
    private var failedStates: Set<PetStateName> = []

    init(assets: ResolvedAssets, maxCachedStates: Int = 4) throws {
        self.assets = assets
        manifest = assets.manifest
        cache = StateFrameCache(capacity: maxCachedStates)
        _ = try loadFrames(for: .idle)
    }

    private nonisolated static func decode(_ url: URL, width: Int, height: Int) throws -> CGImage {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            throw SpriteSheetError.decodeFailed(url)
        }
        guard image.width == width, image.height == height else {
            throw SpriteSheetError.dimensionMismatch(expectedWidth: width, expectedHeight: height,
                                                     actualWidth: image.width, actualHeight: image.height)
        }
        return image
    }

    private nonisolated static func slice(_ name: PetStateName, assets: ResolvedAssets, shared: CGImage?) throws -> [CGImage] {
        let manifest = assets.manifest
        guard let state = manifest.state(for: name) else { throw SpriteSheetError.cropFailed(state: name, frameIndex: 0) }
        let width = manifest.resolvedFrameWidth(for: name)
        let height = manifest.resolvedFrameHeight(for: name)
        let image: CGImage
        let columns: Int
        let firstRow: Int
        let strideX: Int
        let strideY: Int
        if let shared, let row = state.row {
            image = shared
            columns = state.frames
            firstRow = row
            strideX = manifest.frameWidth
            strideY = manifest.frameHeight
        } else if let cols = state.columns, let rows = state.rows, let url = assets.stateSheetURLs[name] {
            image = try decode(url, width: width * cols, height: height * rows)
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
        if let frames = cache.frames(for: state) { return frames }
        let isShared = manifest.state(for: state)?.sheet == nil
        if isShared, sharedImage == nil, let url = assets.spritesheetURL {
            sharedImage = try Self.decode(url, width: manifest.expectedSheetWidth, height: manifest.expectedSheetHeight)
        }
        let frames = try Self.slice(state, assets: assets, shared: isShared ? sharedImage : nil)
        cache.insert(frames, for: state)
        return frames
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
        let candidates = states.filter { manifest.state(for: $0)?.sheet != nil }.prefix(cache.capacity - 1)
        guard !candidates.isEmpty else { return }
        Task(priority: .utility) {
            for state in candidates {
                guard cache.count < cache.capacity else { return }
                if cache.contains(state) { continue }
                let frames = await Task.detached(priority: .utility) { [assets] in
                    try? Self.slice(state, assets: assets, shared: nil)
                }.value
                if let frames, cache.count < cache.capacity, !cache.contains(state) {
                    cache.insert(frames, for: state)
                }
            }
        }
    }
}
