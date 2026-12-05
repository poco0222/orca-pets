import AppKit
import ImageIO
@testable import MikoPet
import MikoPetCore
import Testing

let m10Assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Assets")

struct M10ManifestTests {
    private let fallbacks: [PetStateName: PetStateName] = [
        .notice: .idle, .workIntense: .running, .landing: .idle, .drowsySit: .sitting, .pouting: .sitting,
        .rainShelter: .failed, .cheerJump: .jumping, .tailGrooming: .sitting, .sneakSnack: .peeking,
        .edgePeekLeft: .peeking, .edgePeekRight: .peeking, .tiptoeLeft: .runningLeft, .tiptoeRight: .runningRight
    ]

    @Test(arguments: [(1, 9), (2, 18), (3, 18), (4, 23), (4, 31)])
    func packagingAndMenus(version: Int, count: Int) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let names = Array(PetStateName.allCases.prefix(count))
        let source: URL
        if let packs = ProcessInfo.processInfo.environment["MIKO_REGRESSION_PACKS"] {
            source = URL(fileURLWithPath: packs).appendingPathComponent("v\(version)-\(count)")
        } else if count == 31 {
            source = m10Assets
        } else {
            source = root
            let shared = version < 3, rows = shared ? count : 1
            let ctx = try #require(CGContext(data: nil, width: 1, height: rows, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let dest = try #require(CGImageDestinationCreateWithURL(root.appendingPathComponent("sheet.png") as CFURL,
                                                                     "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
            #expect(CGImageDestinationFinalize(dest))
            var states: [String: AnimationState] = [:]
            for (i, name) in names.enumerated() {
                states[name.rawValue] = .init(row: shared ? i : nil, sheet: shared ? nil : "sheet.png",
                    columns: 1, rows: 1, frames: 1, frameDurationsMs: [40], loop: false)
            }
            let manifest = AnimationManifest(version: version, spritesheet: shared ? "sheet.png" : nil,
                frameWidth: 1, frameHeight: 1, columns: 1, rows: rows, states: states)
            try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent(AnimationManifest.defaultFilename))
        }
        let output = root.appendingPathComponent("packaged")
        try AssetResolver.packageAssets(from: source, to: output)
        let assets = try AssetResolver.loadAssets(in: output)
        try SpriteSheet.verifyDeclaredAssets(for: assets)
        let m = assets.manifest
        #expect(m.version == version && m.declaredSupportedStates == names)
        #expect(Set(PetStateName.optionalV4Cases) == Set(fallbacks.keys))
        let sheet = try await MainActor.run { try SpriteSheet(assets: assets) }
        for (name, fallback) in fallbacks {
            let expected = names.contains(name) ? name : names.contains(fallback) ? fallback : .idle
            #expect(m.resolvedStateName(for: name) == expected)
            try await MainActor.run {
                let first = try sheet.loadFrames(for: name).first
                let expectedFirst = try sheet.loadFrames(for: expected).first
                #expect(first === expectedFirst)
            }
        }
        try await checkPreviewMenus(sheet: sheet, names: names, count: count)
    }

    @MainActor private func checkPreviewMenus(sheet: SpriteSheet, names: [PetStateName], count: Int) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        prefs.isOrcaSyncPaused = true
        let app = AppDelegate(preferences: prefs)
        app.setupPetPanel(sheet: sheet, panel: M10Panel(contentRect: CGRect(x: 0, y: 0, width: 128, height: 128)))
        defer { app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }
        let menu = NSMenu()
        app.menuNeedsUpdate(menu)
        let model = try #require(app.settingsController(on: nil)?.model)
        let strings = model.snapshot.strings
        #expect(menu.item(withTitle: strings[.openSettings])?.keyEquivalent == ",")
        #expect(menu.items.allSatisfy { $0.submenu == nil })
        let states = model.groups.flatMap(\.states)
        #expect(states.count == count && Set(states) == Set(names))
        for state in states {
            await Task.yield()
            model.send(.preview(state))
            #expect(model.snapshot.preview == state && model.snapshot.displayedState == state)
            app.menuNeedsUpdate(menu)
            #expect(menu.item(withTitle: strings[.endPreview]) != nil)
        }
        #expect(prefs.companionJournal == .init())
        print("Settings previews v\(sheet.manifest.version) count=\(states.count) \(states.map(\.rawValue).joined(separator: ","))")
    }

    @Test func loopAndSliceValidation() throws {
        let data = try Data(contentsOf: m10Assets.appendingPathComponent(AnimationManifest.defaultFilename))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let original = try #require(json["states"] as? [String: [String: Any]])
        func rejects(_ name: String, key: String, value: Any) throws {
            var states = original
            states[name]?[key] = value
            var pack = json
            pack["states"] = states
            let m = try AnimationManifest.decode(from: JSONSerialization.data(withJSONObject: pack))
            #expect(throws: AnimationManifest.ValidationError.self) { try m.validate() }
        }
        for (name, loopStart, total) in [("sleeping", 21, 42), ("sneak-snack", 9, 36)] {
            for first in [loopStart - 1, loopStart, total] {
                try rejects(name, key: "slices", value: ["tail": ["startFrame": first, "frames": max(1, total-first), "clip": "tail"]])
            }
        }
        for name in ["cheer-jump", "rain-shelter"] { try rejects(name, key: "loop", value: true) }
        try rejects("tiptoe-left", key: "strollTurnStartFrame", value: 30)
        try rejects("dragged", key: "dragPickupOffsets", value: ["tiptoe-right": ["AA=="]])
        let m = try AnimationManifest.load(fromAssetDirectory: m10Assets)
        #expect([PetStateName.sleeping, .sneakSnack, .idle].map { m.state(for: $0)?.primaryFrameCount } == [30, 28, 30])
        let grids = try #require(m.state(for: .dragged)?.dragPickupOffsets)
        #expect(grids.mapValues(\.count) == ["idle": 1, "running-left": 30, "running-right": 30, "tiptoe-left": 30, "tiptoe-right": 30])
        for name in [PetStateName.tiptoeLeft, .tiptoeRight] {
            #expect(m.state(for: name)?.strollTurnStartFrame == 24)
            for grid in try #require(grids[name.rawValue]) {
                #expect(grid.count == 2500)
                let offset = AnimationState.gripCompensation(in: grid, at: .init(x: 0.5, y: 0.5), size: .init(width: 128, height: 128))
                #expect(offset.x.isFinite && offset.y.isFinite && offset != .zero)
            }
        }
    }

    @Test(arguments: [PetStateName.sleeping, .sneakSnack])
    func tailSliceRequiresLoopStartAndStaysOutsidePlayback(state: PetStateName) throws {
        let data = try Data(contentsOf: m10Assets.appendingPathComponent(AnimationManifest.defaultFilename))
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var states = try #require(json["states"] as? [String: [String: Any]])
        states[state.rawValue]?["loopStartFrame"] = nil
        json["states"] = states
        let manifest = try AnimationManifest.decode(from: JSONSerialization.data(withJSONObject: json))
        #expect(throws: AnimationManifest.ValidationError.self) { try manifest.validate() }

        let mainEnd = state == .sleeping ? 30 : 28
        var player = SpriteAnimator(manifest: manifest, initialState: state)
        #expect(player.currentAnimation.primaryFrameCount == mainEnd)
        let entry = state == .sleeping ? Array(30..<42) : []
        let expected = entry + Array(0..<mainEnd) + Array(0..<mainEnd) + [0]
        let actual = expected.map { _ in
            let frame = player.displayedFrameIndex
            player.advanceFrame()
            return frame
        }
        #expect(actual == expected)

        states[state.rawValue]?["loop"] = false
        json["states"] = states
        let oneShot = try AnimationManifest.decode(from: JSONSerialization.data(withJSONObject: json))
        #expect(throws: AnimationManifest.ValidationError.self) { try oneShot.validate() }

        states[state.rawValue]?["slices"] = nil
        states[state.rawValue]?["loop"] = true
        json["states"] = states
        let legacy = try AnimationManifest.decode(from: JSONSerialization.data(withJSONObject: json))
        try legacy.validate()
        #expect(legacy.state(for: state)?.primaryFrameCount == player.currentAnimation.frames)
    }

    @MainActor private final class HeadProbe {
        let panel: M10Panel
        let view: PetContentView
        var hit = false

        init(manifest: AnimationManifest) {
            _ = NSApplication.shared
            let rect = CGRect(x: 0, y: 0, width: 384, height: 384)
            panel = M10Panel(contentRect: rect)
            view = PetContentView(frame: rect)
            panel.contentView = view
            view.manifest = manifest
            view.onHoverEnter = { [weak self] in self?.hit = true }
        }
    }

    @Test func renderedHeadProbesAcrossAll31States() async throws {
        let assets = try AssetResolver.loadAssets(in: m10Assets)
        let probe = await HeadProbe(manifest: assets.manifest)
        // Source-pixel probes on the delivered HEICs, with steady head/ear samples for the authored regions.
        let probes: [(PetStateName, ClosedRange<Int>, [(Int, Int)])] = [
            (.cheerJump, 29...29, [(183,144), (126,59), (226,55)]),
            (.dragged, 14...14, [(180,135), (121,58), (221,54)]),
            (.drinking, 9...9, [(174,158), (96,79), (204,69)]),
            (.drowsySit, 10...29, [(206,180), (152,109), (230,95)]),
            (.edgePeekLeft, 9...29, [(32,138), (5,59), (68,68)]),
            (.edgePeekRight, 9...29, [(349,137), (302,83), (373,53)]),
            (.failed, 0...0, [(181,168)]),
            (.idle, 0...29, [(184,143), (126,59), (227,56)]),
            (.jumping, 29...29, [(183,144)]),
            (.landing, 0...11, [(181,145), (123,80), (218,64)]),
            (.listening, 0...0, [(179,144)]),
            (.notice, 0...7, [(178,143), (119,61), (214,56)]),
            (.peeking, 10...10, [(198,138)]),
            (.petted, 7...7, [(192,147)]),
            (.pouting, 9...29, [(195,136), (145,53), (223,49)]),
            (.rainShelter, 16...29, [(211,171), (179,91), (253,94)]),
            (.review, 0...0, [(181,168)]),
            (.running, 0...0, [(174,169)]),
            (.runningLeft, 0...0, [(160,152), (149,60), (191,54)]),
            (.runningRight, 0...0, [(233,142), (227,55), (261,58)]),
            (.sitting, 13...13, [(179,165), (113,79), (217,73)]),
            (.sleeping, 21...21, [(158,226), (100,156), (179,134)]),
            (.sneakSnack, 9...27, [(177,145), (94,61), (212,50)]),
            (.startled, 0...0, [(158,226), (103,156), (179,135)]),
            (.stretching, 0...0, [(182,144)]),
            (.tailGrooming, 9...29, [(188,146), (133,63), (238,60)]),
            (.tiptoeLeft, 0...23, [(162,152), (151,61), (195,57)]),
            (.tiptoeRight, 0...23, [(213,138), (196,56), (231,54)]),
            (.waiting, 15...15, [(188,170)]),
            (.waving, 0...0, [(185,144)]),
            (.workIntense, 0...23, [(170,171), (116,89), (217,80)]),
        ]
        #expect(Set(probes.map { $0.0 }) == Set(PetStateName.allCases))
        for (name, indices, points) in probes {
            let frames = try SpriteSheet.decodeDeclaredFrames(for: name, assets: assets)
            try #require(indices.allSatisfy { frames.indices.contains($0) })
            for index in indices {
                try await MainActor.run {
                    probe.view.update(frameImage: frames[index], state: name, badge: nil)
                    for (x, y) in points {
                        let point = CGPoint(x: Double(x) + 0.5, y: 384 - Double(y) - 0.5)
                        let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                            timestamp: 0, windowNumber: probe.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
                        probe.hit = false
                        probe.view.mouseMoved(with: event)
                        #expect(probe.hit, "\(name) frame \(index), pixel \(x),\(y)")
                    }
                }
            }
        }
    }
}
