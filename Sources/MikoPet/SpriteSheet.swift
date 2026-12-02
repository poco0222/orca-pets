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

final class SpriteSheet {
    let manifest: AnimationManifest
    private let framesByState: [PetStateName: [CGImage]]

    init(assets: ResolvedAssets) throws {
        self.manifest = assets.manifest

        guard let source = CGImageSourceCreateWithURL(assets.spritesheetURL as CFURL, nil),
              let fullImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw SpriteSheetError.decodeFailed(assets.spritesheetURL)
        }

        let expectedWidth = manifest.expectedSheetWidth
        let expectedHeight = manifest.expectedSheetHeight
        guard fullImage.width == expectedWidth, fullImage.height == expectedHeight else {
            throw SpriteSheetError.dimensionMismatch(
                expectedWidth: expectedWidth,
                expectedHeight: expectedHeight,
                actualWidth: fullImage.width,
                actualHeight: fullImage.height
            )
        }

        var sliced: [PetStateName: [CGImage]] = [:]
        for stateName in PetStateName.allCases {
            guard let state = manifest.state(for: stateName) else { continue }
            var stateFrames: [CGImage] = []
            stateFrames.reserveCapacity(state.frames)

            for col in 0..<state.frames {
                let rect = CGRect(
                    x: col * manifest.frameWidth,
                    y: state.row * manifest.frameHeight,
                    width: manifest.frameWidth,
                    height: manifest.frameHeight
                )
                guard let cropped = fullImage.cropping(to: rect) else {
                    throw SpriteSheetError.cropFailed(state: stateName, frameIndex: col)
                }
                stateFrames.append(cropped)
            }
            sliced[stateName] = stateFrames
        }

        self.framesByState = sliced
    }

    func frame(for state: PetStateName, index: Int) -> CGImage? {
        guard let frames = framesByState[state], !frames.isEmpty else {
            return nil
        }
        let safeIndex = min(max(index, 0), frames.count - 1)
        return frames[safeIndex]
    }
}
