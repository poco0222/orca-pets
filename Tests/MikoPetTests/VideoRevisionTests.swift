import AppKit
@preconcurrency import AVFoundation
import ImageIO
@testable import MikoPet
import MikoPetCore
@testable import MikoVideo
import MikoVideoCore
import Testing

@Test func concurrentReadsExceedingCoreCountDoNotStarveCooperativePool() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
    defer { try? FileManager.default.removeItem(at: url) }
    try await MikoVideoFixture.write(url, key: .alpha, side: 128, frames: 3)

    try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 0..<(ProcessInfo.processInfo.activeProcessorCount + 4) {
            group.addTask {
                let reader = try await VideoReader(url)
                var count = 0
                while let sample = try await reader.next() {
                    let frame = sample.pixels
                    try #require(frame.width == 128 && frame.height == 128)
                    #expect(frame.bytes[3] == 0)
                    #expect(frame.bytes[(64 * frame.width + 64) * 4 + 3] == 255)
                    count += 1
                }
                #expect(count == 3)
            }
        }
        try await group.waitForAll()
    }
}

@MainActor
@Suite(.serialized)
struct VideoRevisionTests {
    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    private func pack(in root: URL, frames: Int = 12) async throws -> VideoPackManifest {
        let first = root.appendingPathComponent("idle-a.mov")
        try await MikoVideoFixture.write(first, key: .alpha, side: 128, frames: frames)
        var manifest = VideoPackManifest(name: "Playback")
        manifest.canvasWidth = 128
        manifest.canvasHeight = 128
        manifest.slots.loops["idle"] = ["idle-a.mov", "idle-b.mov"]
        manifest.slots.oneShots["clickWave"] = ["wave.mov"]
        manifest.slots.loops["dragged"] = ["drag.mov"]
        manifest.slots.relays["working"] = [.init(loop: "work.mov")]
        for path in manifest.paths where path != first.lastPathComponent {
            try FileManager.default.linkItem(at: first, to: root.appendingPathComponent(path))
        }
        try VideoChromaIngestor.json(manifest).write(to: root.appendingPathComponent("manifest.json"))
        return manifest
    }

    private func layers(_ view: VideoPetView) -> [AVPlayerLayer] {
        view.layer?.sublayers?.first?.sublayers?.compactMap { $0 as? AVPlayerLayer } ?? []
    }

    private func clip(_ layer: AVPlayerLayer) -> URL? {
        (layer.player?.currentItem?.asset as? AVURLAsset)?.url
    }

    private func eventually(_ message: @autoclosure () -> String, _ condition: () -> Bool) async throws {
        let until = CACurrentMediaTime() + 10
        repeat {
            CATransaction.flush()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(4))
        } while CACurrentMediaTime() < until
        try #require(condition(), Comment(rawValue: message()))
    }

    @Test(arguments: [false, true])
    func playbackSpeedMenuChangesLoopRateAndHiddenResume(_ useClipOverride: Bool) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var manifest = try await pack(in: root)
        manifest.slots.loops["idle"] = ["idle-a.mov"]
        if useClipOverride { manifest.playbackRates = .init(clips: ["idle-a.mov": 1.8]) }
        let lively = useClipOverride ? 1.8 : 1.15
        let brisk = useClipOverride ? 2.12 : 1.3
        let scene = try M10Desktop()
        defer { scene.close() }
        #expect(scene.prefs.videoPlaybackTempo == .lively)
        scene.app.installVideo(root, manifest: manifest, persist: false)
        let view = try #require(scene.view.video)
        try await eventually("Idle starts playing") { view.isPlaybackActive }
        let layer = try #require(layers(view).last)
        let player = try #require(layer.player as? AVQueuePlayer)
        #expect(player.rate == Float(lively) && player.defaultRate == Float(lively))
        var callbacks: [VideoPlaybackCommand] = []
        let onLoop = view.onLoopCompleted
        view.onLoopCompleted = { command in
            callbacks.append(command)
            onLoop?(command)
        }
        try await eventually("Lively rate survives two loop boundaries") { view.loopCount >= 2 && callbacks.count >= 2 }
        #expect(player.rate == Float(lively) && callbacks.last == view.activeCommand)

        for language in [AppLanguage.zhHans, .en] {
            scene.prefs.language = language
            let menu = NSMenu()
            scene.app.menuNeedsUpdate(menu)
            let chinese = language == .zhHans
            let speed = try #require(menu.item(withTitle: chinese ? "动作速度" : "Playback speed")?.submenu)
            #expect(speed.items.map(\.title) == (chinese ? ["原速 (1.0×)", "灵动（推荐）", "轻快"] : ["Original (1.0×)", "Lively (Recommended)", "Brisk"]))
            #expect(speed.items.map { $0.representedObject as? String } == VideoPlaybackTempo.allCases.map(\.rawValue))
            #expect(speed.items.map(\.state) == [.off, .on, .off])
            if !chinese { speed.performActionForItem(at: 2) }
        }
        #expect(PetPreferences(defaults: scene.defaults).videoPlaybackTempo == .brisk)
        #expect(layers(view).last === layer && layer.player === player && player.rate == Float(brisk) && player.defaultRate == Float(brisk))
        let loops = view.loopCount
        callbacks.removeAll()
        try await eventually("Brisk rate survives two more boundaries") { view.loopCount >= loops + 2 && callbacks.count >= 2 }
        #expect(player.rate == Float(brisk) && callbacks.allSatisfy { $0 == view.activeCommand && $0.playbackRate == brisk })

        view.setVisible(false)
        scene.app.setVideoPlaybackTempo(.lively)
        #expect(player.rate == 0 && player.defaultRate == Float(lively) && !view.isPlaybackActive)
        view.setVisible(true)
        #expect(layers(view).last === layer && player.rate == Float(lively))
    }

    @Test func tempoChangeRetiresHoverAndFollowsPendingClipWhileHidden() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var manifest = try await pack(in: root)
        manifest.slots.loops["idle"] = ["idle-a.mov"]
        let scene = try M10Desktop()
        defer { scene.close() }
        scene.prefs.videoPlaybackTempo = .brisk
        scene.app.installVideo(root, manifest: manifest, persist: false)
        let view = try #require(scene.view.video)
        try await eventually("Idle starts at the saved speed") { self.layers(view).last?.player?.rate == 1.3 }
        let idle = try #require(layers(view).last)
        scene.view.onVideoZoneHover?(.head)
        try await eventually("Hover is ready") { self.layers(view).contains { $0 !== idle && $0.isReadyForDisplay } }
        let hover = try #require(layers(view).first { $0 !== idle })
        scene.app.setVideoPlaybackTempo(.original)
        #expect(hover.superlayer == nil && idle.player?.rate == 1)
        scene.view.onVideoClick?(.head)
        scene.app.setVideoPlaybackTempo(.lively)
        let pending = try #require(layers(view).last)
        #expect(pending !== idle && pending.player?.defaultRate == 1.45 && pending.player?.rate == 0 && idle.player?.rate == 1)
        view.setVisible(false)
        scene.app.setVideoPlaybackTempo(.brisk)
        #expect(!view.isPlaybackActive && idle.player?.rate == 0)
        view.setVisible(true)
        try await eventually("Deferred click plays at the latest speed") {
            view.activeCommand?.clipPath == "wave.mov" && self.layers(view).last?.player?.rate == 1.7
        }
    }

    @Test func oldLayerSurvivesCrossfadeMidpoint() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try await pack(in: root, frames: 60)
        let scene = try M10Desktop()
        defer { scene.close() }
        scene.app.installVideo(root, manifest: manifest, persist: false)
        let view = try #require(scene.view.video)
        try await eventually("Idle playing") { view.isPlaybackActive }
        let old = try #require(layers(view).last)
        try #require(old.opacity == 1 && clip(old)?.lastPathComponent == view.activeCommand?.clipPath)
        var activeDescription: String {
            view.activeCommand.map { "\($0.reason.rawValue)/\($0.clipPath)" } ?? "nil"
        }
        var trajectory = [activeDescription]
        var polls = 0, nilWaveOpacities = 0
        var sawClickWave = false, sawWaveTransition = false
        var waveOpacityRange: ClosedRange<Float>?
        var maxPollGap = 0.0
        func midpointFailureMessage() -> String {
            let layers = self.layers(view)
            let details = layers.map { layer in
                let presentationOpacity = layer.presentation().map { String($0.opacity) } ?? "nil"
                return "clip=\(clip(layer)?.lastPathComponent ?? "nil") modelOpacity=\(layer.opacity) presentationOpacity=\(presentationOpacity) ready=\(layer.isReadyForDisplay)"
            }
            let range = waveOpacityRange.map { "\($0.lowerBound)...\($0.upperBound)" } ?? "none"
            return "Wave opacity reaches midpoint: polls=\(polls) maxPollGapMs=\(Int(maxPollGap * 1000))"
                + " sawClickWave=\(sawClickWave) sawWaveTransition=\(sawWaveTransition) waveOpacityRange=\(range) nilWaveOpacities=\(nilWaveOpacities)"
                + " active=\(trajectory.joined(separator: " -> ")) layers.count=\(layers.count) [\(details.joined(separator: ", "))]"
        }
        view.layer?.speed = 0.05
        CATransaction.flush()
        var lastPoll = CACurrentMediaTime()
        scene.view.onVideoClick?(.head)
        try await eventually(midpointFailureMessage()) {
            let now = CACurrentMediaTime()
            polls += 1
            maxPollGap = max(maxPollGap, now - lastPoll)
            lastPoll = now
            let active = activeDescription
            if trajectory.last != active { trajectory.append(active) }
            let playingWave = view.activeCommand?.reason == .clickWave
            if playingWave { sawClickWave = true }
            guard let top = self.layers(view).last, self.clip(top)?.lastPathComponent == "wave.mov" else { return false }
            if top.animation(forKey: "transition") != nil { sawWaveTransition = true }
            guard let alpha = top.presentation()?.opacity else { nilWaveOpacities += 1; return false }
            waveOpacityRange = min(waveOpacityRange?.lowerBound ?? alpha, alpha)...max(waveOpacityRange?.upperBound ?? alpha, alpha)
            return playingWave && (0.10...0.90).contains(alpha)
        }
        let incoming = try #require(layers(view).last)
        let oldAlpha = old.presentation()?.opacity ?? 0
        let newAlpha = incoming.presentation()?.opacity ?? 0
        print("Fade midpoint: outgoing=\(oldAlpha), incoming=\(newAlpha), attached layers=\(layers(view).count)")
        #expect(old.superlayer === incoming.superlayer && old.superlayer != nil && oldAlpha == 1 && old.opacity == 1)
        try await eventually("Outgoing layer removed after fade") { old.superlayer == nil }
        #expect((incoming.presentation()?.opacity ?? 0) >= 0.95)
    }

    @Test(arguments: [VideoSlot.idle, .working])
    func oneShotPreloadsAndCommitsOnlyArbitratedReturn(_ base: VideoSlot) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try await pack(in: root, frames: 36)
        let scene = try M10Desktop()
        defer { scene.close() }
        scene.app.installVideo(root, manifest: manifest, persist: false)
        let view = try #require(scene.view.video)
        try await eventually("Idle playing") { view.activeCommand?.reason == .idle }
        let initial = try #require(view.activeCommand?.clipPath)
        if base == .working {
            for rows in [[], [["worktreeId": "fixture", "sidebarStatus": "working"]]] as [[[String:String]]] {
                let data = try JSONSerialization.data(withJSONObject: ["ok": true, "result": ["truncated": false, "worktrees": rows]])
                scene.app.handlePollEvent(.snapshot(try OrcaWorktreePSParser.decode(data)))
            }
        }
        try await eventually("Base settled") {
            view.activeCommand?.reason == base && self.layers(view).filter { $0.opacity == 1 }.count == 1
        }
        let expected = base == .working ? "work.mov" : try #require(manifest.slots.loops["idle"]?.first { $0 != initial })
        let outgoing = try #require(layers(view).last)
        var finished: [VideoPlaybackCommand?] = []
        let finish = view.onFinished
        view.onFinished = { command in
            #expect(command == view.activeCommand && command.playbackRate == 1.7)
            finish?(command)
            finished.append(view.activeCommand)
        }
        scene.view.onVideoClick?(.head)
        try await eventually("Arbitrated return was preloaded") {
            view.activeCommand?.reason == .clickWave && self.layers(view).contains {
                $0 !== outgoing && self.clip($0)?.lastPathComponent == expected && $0.opacity == 0 && $0.isReadyForDisplay
            }
        }
        let prepared = try #require(layers(view).first { $0 !== outgoing && clip($0)?.lastPathComponent == expected && $0.opacity == 0 })
        let wave = try #require(layers(view).first { $0 !== prepared && clip($0)?.lastPathComponent == "wave.mov" })
        #expect(wave.player?.rate == 1.45)
        let successorPlayer = try #require(prepared.player)
        #expect(successorPlayer.defaultRate == (base == .working ? 1.3 : 1.15))
        scene.app.setVideoPlaybackTempo(.brisk)
        let returnRate: Float = base == .working ? 1.5 : 1.3
        #expect(layers(view).last === wave && wave.player?.rate == 1.7 && view.activeCommand?.clipPath == "wave.mov")
        #expect(prepared.player === successorPlayer && successorPlayer.defaultRate == returnRate && successorPlayer.rate == 0)
        try await eventually("One-shot finished") { finished.count == 1 }
        #expect(finished[0]?.clipPath == expected && finished[0]?.reason == base,
                "base=\(base.rawValue) expected=\(expected) finished=\(finished[0]?.clipPath ?? "nil") active=\(view.activeCommand?.clipPath ?? "nil") preparedReady=\(prepared.isReadyForDisplay) outputs=\(prepared.player?.currentItem?.outputs.count ?? -1) slots=\(view.slotCount)")
        try await eventually("One-shot player retired") { wave.superlayer == nil }
        // A one-loop idle variant can already have its own paused successor by this point.
        #expect(layers(view).filter { ($0.player?.rate ?? 0) > 0 }.count == 1)
        if let spare = layers(view).first(where: { $0 !== prepared }) {
            try await eventually("Next loop successor is ready") { spare.isReadyForDisplay }
            #expect(spare.opacity == 0 && clip(spare)?.lastPathComponent == view.successor?()?.clipPath)
        }
        #expect(layers(view).last === prepared && view.activeCommand == finished[0])
        #expect(successorPlayer.rate == returnRate)
        print("Return from clickWave, base=\(base.rawValue), preloaded=\(expected), committed=\(finished[0]?.clipPath ?? "nil"), completions=\(finished.count)")
    }

    @Test(arguments: [CGVector(dx: 24, dy: 0), CGVector(dx: 0, dy: 24)])
    func heldDragStopsDecoderUntilMoveOrRelease(_ delta: CGVector) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try await pack(in: root)
        let scene = try M10Desktop()
        defer { scene.close() }
        scene.app.installVideo(root, manifest: manifest, persist: false)
        let view = try #require(scene.view.video)
        try await eventually("Playing before pickup") { view.isPlaybackActive }
        var origin = scene.panel.frame.origin
        func move() {
            origin.x += delta.dx
            origin.y += delta.dy
            scene.view.onDragMoved?(origin, delta.dx, origin.x + 30)
        }
        scene.view.onDragBegan?(delta.dx, .init(x: 0.5, y: 0.5), origin.x + 30)
        move()
        try await eventually("Held drag settled") { view.activeCommand?.reason == .dragged && !view.isSwayActive && view.slotCount == 1 }
        let player = try #require(layers(view).first?.player)
        let count = view.loopCount
        scene.app.setVideoPlaybackTempo(.brisk)
        #expect(player.defaultRate == 1.5)
        #expect(player.rate == 0 && !view.isPlaybackActive && scene.app.frameTimer == nil)
        try await Task.sleep(for: .milliseconds(1200))
        #expect(view.loopCount == count && player.rate == 0)
        print("Settled drag (\(delta.dx),\(delta.dy)): player rate=\(player.rate), additional loops=\(view.loopCount - count)")
        move()
        #expect(player.rate == 1.5 && view.isPlaybackActive && view.isSwayActive)
        try await eventually("Held drag settled again") { !view.isSwayActive && player.rate == 0 }
        scene.app.handleDragEnded(finalOrigin: origin, precomputedDockResolution: (.notRunning, scene.screens, .notRunning))
        try await eventually("Release resumes animation") { view.activeCommand?.reason != .dragged && view.isPlaybackActive }
        #expect(layers(view).last?.player?.rate == 1.3)
    }

    @Test(arguments: [true, false])
    func classicVideoRoundTripKeepsSessionPack(_ hasStoredPack: Bool) async throws {
        let b = try temporaryDirectory(), a = try temporaryDirectory()
        defer { for root in [a,b] { try? FileManager.default.removeItem(at: root) } }
        let manifest = try await pack(in: b)
        if hasStoredPack { _ = try await pack(in: a) }
        let scene = try M10Desktop()
        defer { scene.close() }
        scene.prefs.videoPackPath = hasStoredPack ? a.path : nil
        scene.app.launchVideoPack = b
        scene.app.installVideo(b, manifest: manifest, persist: false)
        func actual() -> URL? {
            guard let view = scene.view.video, view.isPlaybackActive, let layer = layers(view).last else { return nil }
            return clip(layer)?.deletingLastPathComponent().standardizedFileURL
        }
        try await eventually("Temporary launch pack loaded") { actual() == b.standardizedFileURL }
        scene.app.useClassicRenderer()
        #expect(scene.view.video == nil && scene.prefs.rendererBackend == .sprite2D)
        _ = scene.app.perform(NSSelectorFromString("useVideoRenderer"))
        try await eventually("Menu restores launch pack") { actual() == b.standardizedFileURL }
        #expect(scene.prefs.videoPackPath == (hasStoredPack ? a.path : nil) && scene.prefs.rendererBackend == .videoAlpha)
    }

    @Test func softwareHEVCPreservesAlpha() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("software.mov")
        let writer = try await MovieWriter(url: url, width: 128, height: 128, fps: 12, enableHardwareAcceleration: false)
        var frame = ChromaFrame(width: 128, height: 128)
        try frame.draw {
            $0.setFillColor(gray: 1, alpha: 1)
            $0.fill(CGRect(x: 32, y: 32, width: 64, height: 64))
        }
        for i in 0..<3 { try await writer.append(frame, at: CMTime(value: Int64(i), timescale: 12)) }
        try await writer.finish(at: CMTime(value: 3, timescale: 12))

        let inspection = try await MovieInspection.inspect(url, width: 128, height: 128)
        #expect(inspection.hasAlpha && inspection.frames == 3)
        let reader = try await VideoReader(url)
        let decoded = try #require(try await reader.next()?.pixels)
        #expect(decoded.bytes[3] == 0)
        #expect(decoded.bytes[(64 * decoded.width + 64) * 4 + 3] == 255)
    }

    @Test func countsFullyOffCanvasFramesButSkipsEmptySourceFrames() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("moving.mov")
        let writer = try await MovieWriter(url: source, width: 256, height: 128, fps: 12, codec: .proRes4444)
        let positions: [Int?] = [20, 196, nil, 196, 20]
        for (i, x) in positions.enumerated() {
            var frame = ChromaFrame(width: 256, height: 128)
            if let x { try frame.draw { $0.setFillColor(gray: 1, alpha: 1); $0.fill(CGRect(x: x, y: 32, width: 24, height: 40)) } }
            try await writer.append(frame, at: CMTime(value: Int64(i), timescale: 12))
        }
        try await writer.finish(at: CMTime(value: 5, timescale: 12))
        let dst = root.appendingPathComponent("normalized.mov")
        var options = VideoIngestOptions()
        options.width = 128; options.height = 128
        let report = try await VideoChromaIngestor.ingest(source, to: dst, options: options)
        #expect(report.frames == 5 && report.clippedFrameCount == 2)
        var visible = [Bool]()
        let reader = try await VideoReader(dst)
        while let sample = try await reader.next() {
            let pixels = sample.pixels.bytes
            visible.append(stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] >= 128 })
        }
        #expect(visible == [true, false, false, false, true])
        print("Fully off-canvas=\(report.clippedFrameCount), empty source=1, visible output=\(visible)")
    }

    @Test func rejectsLinkedPreviousReportBeforeUpdatingPack() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appendingPathComponent("pack"), input = dir.appendingPathComponent("source")
        let fm = FileManager.default
        try fm.createDirectory(at: input, withIntermediateDirectories: false)
        let idle = input.appendingPathComponent("idle.mov")
        try await MikoVideoFixture.write(idle, key: .alpha, side: 128, frames: 3)
        var options = VideoIngestOptions()
        options.width = 128; options.height = 128
        _ = try await VideoPackLibrary.batch(input, to: root, options: options)
        let external = dir.appendingPathComponent("previous.json"), report = root.appendingPathComponent("ingest-report.json")
        try fm.moveItem(at: report, to: external)
        let original = try Data(contentsOf: external)
        try fm.createSymbolicLink(at: report, withDestinationURL: external)
        let manifest = root.appendingPathComponent("manifest.json")
        let before = try Data(contentsOf: manifest)
        let cheer = input.appendingPathComponent("cheer.mov")
        try fm.linkItem(at: idle, to: cheer)
        await #expect(throws: VideoError.self) { try await VideoPackLibrary.importClip(cheer, to: root) }
        #expect(try Data(contentsOf: manifest) == before && Data(contentsOf: external) == original)
        #expect(try fm.destinationOfSymbolicLink(atPath: report.path) == external.path)
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("clips/cheer.mov").path))
    }

    @Test func incrementalImportPreservesPlaybackRates() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appendingPathComponent("pack")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        var manifest = try await pack(in: root, frames: 3)
        let rates = VideoPlaybackRates(transitions: 1.7, slots: ["clickWave": 1.4], clips: ["idle-a.mov": 1.16])
        manifest.playbackRates = rates
        try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent("manifest.json"))
        let source = dir.appendingPathComponent("cheer.mov")
        try FileManager.default.linkItem(at: root.appendingPathComponent("wave.mov"), to: source)
        try await VideoPackLibrary.importClip(source, to: root)
        let updated = try VideoPackManifest.load(in: root)
        #expect(updated.playbackRates == rates && updated.slots.oneShots["cheer"] == ["clips/cheer.mov"])
    }
}

extension VideoRevisionTests {
    @Test(arguments: [90, 180, 270])
    func rotatedPackHitTestsAndPreviewMatchSystemDisplay(_ degrees: Int) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let rawURL = root.appendingPathComponent("raw.mov"), rotatedURL = root.appendingPathComponent("rotated.mov")
        let writer = try await MovieWriter(url: rawURL, width: 128, height: 96, fps: 12)
        var frame = ChromaFrame(width: 128, height: 96)
        try frame.draw {
            $0.setFillColor(red: 1, green: 0.7, blue: 0.2, alpha: 1)
            $0.fill(CGRect(x: 24, y: 49, width: 63, height: 27))
        }
        for i in 0..<12 { try await writer.append(frame, at: CMTime(value: Int64(i), timescale: 12)) }
        try await writer.finish(at: CMTime(value: 12, timescale: 12))

        let asset = AVURLAsset(url: rawURL)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let edit = AVMutableComposition()
        let dst = try #require(edit.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        try dst.insertTimeRange(try await track.load(.timeRange), of: track, at: .zero)
        switch degrees {
        case 90: dst.preferredTransform = .init(a: 0, b: 1, c: -1, d: 0, tx: 96, ty: 0)
        case 180: dst.preferredTransform = .init(a: -1, b: 0, c: 0, d: -1, tx: 128, ty: 96)
        default: dst.preferredTransform = .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 128)
        }
        let export = try #require(AVAssetExportSession(asset: edit, presetName: AVAssetExportPresetPassthrough))
        if #available(macOS 15, *) { try await export.export(to: rotatedURL, as: .mov) }
        else {
            export.outputFileType = .mov
            export.outputURL = rotatedURL
            await export.export()
            guard export.status == .completed else { throw export.error ?? VideoError("Passthrough failed") }
        }

        let system = AVAssetImageGenerator(asset: AVURLAsset(url: rotatedURL))
        system.appliesPreferredTrackTransform = true
        let image = try await system.image(at: .zero).image
        var manifest = VideoPackManifest(name: "Rotated")
        manifest.canvasWidth = degrees == 180 ? 128 : 96
        manifest.canvasHeight = degrees == 180 ? 96 : 128
        manifest.slots.loops["idle"] = ["rotated.mov"]
        try VideoChromaIngestor.json(manifest).write(to: root.appendingPathComponent("manifest.json"))
        let inspected = try #require(try await VideoPackLibrary.verify(root)["rotated.mov"])
        #expect(inspected.width == image.width && inspected.height == image.height)
        let preview = root.appendingPathComponent("preview.png")
        try await VideoPackLibrary.renderPreview(root, to: preview)
        let src = try #require(CGImageSourceCreateWithURL(preview as CFURL, nil))
        let png = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let tile = try #require(png.cropping(to: CGRect(x: 0, y: 0, width: 128, height: 128)))
        let bounds = CGRect(x: 0, y: 0, width: 128, height: 128)
        let fit = AVMakeRect(aspectRatio: CGSize(width: image.width, height: image.height), insideRect: bounds)
        var expected = ChromaFrame(width: 128, height: 128), actual = expected
        try expected.draw {
            $0.setFillColor(red: 38.0/255, green: 42.0/255, blue: 48.0/255, alpha: 1)
            $0.fill(bounds)
            $0.draw(image, in: fit)
        }
        try actual.draw { $0.draw(tile, in: bounds) }
        let error = expected.mae(to: actual)
        #expect(error < 2)

        let scene = try M10Desktop()
        defer { scene.close() }
        scene.app.installVideo(root, manifest: manifest, persist: false)
        let view = try #require(scene.view.video)
        let rect = AVMakeRect(aspectRatio: fit.size, insideRect: view.bounds)
        var displayed = ChromaFrame(width: image.width, height: image.height)
        try displayed.draw { $0.draw(image, in: .init(x: 0, y: 0, width: image.width, height: image.height)) }
        var probes: [(CGPoint, VideoTouchZone)] = []
        var opaque = 0, clear = 0
        for row in 1..<24 {
            for col in 1..<24 {
                let x = Double(col) / 24, y = Double(row) / 24
                func alpha(_ f: ChromaFrame) -> UInt8 { f.bytes[(Int(y * Double(f.height)) * f.width + Int(x * Double(f.width))) * 4 + 3] }
                let target = manifest.hitZones.zone(x: x, y: y, alpha: alpha(displayed))
                let unrotated = manifest.hitZones.zone(x: x, y: y, alpha: alpha(frame))
                guard target != unrotated, alpha(displayed) <= 3 || alpha(displayed) >= 252 else { continue }
                if target == .transparent { clear += 1 } else { opaque += 1 }
                probes.append((CGPoint(x: rect.minX + x * rect.width, y: rect.maxY - y * rect.height), target))
            }
        }
        #expect(opaque > 10 && clear > 10)
        let solid = try #require(probes.first { $0.1 != .transparent })
        try await eventually("Displaying rotated alpha") { view.zone(at: solid.0) == solid.1 }
        let mismatches = probes.filter { view.zone(at: $0.0) != $0.1 }
        print("Rotation \(degrees): visible=\(opaque), transparent=\(clear), wrong hits=\(mismatches.count), preview MAE vs system=\(error)")
        #expect(mismatches.isEmpty)
        #expect(view.zone(at: .init(x: 1, y: 1)) == .transparent)
    }
}

extension VideoRevisionTests {
    @Test(arguments: [true, false])
    func premultipliedHEVC709RoundTrip(_ hardware: Bool) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("bright.mov")
        let writer = try await MovieWriter(url: url, width: 128, height: 128, fps: 12, enableHardwareAcceleration: hardware)
        var f = ChromaFrame(width: 128, height: 128)
        for y in 24..<104 {
            for x in 24..<104 {
                let i = (y*128+x)*4
                f.bytes[i] = 120; f.bytes[i+1] = 120; f.bytes[i+2] = 120; f.bytes[i+3] = 128
            }
        }
        try await writer.append(f, at: .zero)
        try await writer.finish(at: CMTime(value: 1, timescale: 12))
        let reader = try await VideoReader(url)
        let format = try #require(try await reader.track.load(.formatDescriptions).first)
        let tags = try #require(CMFormatDescriptionGetExtensions(format)) as NSDictionary
        #expect(tags[kCMFormatDescriptionExtension_ColorPrimaries] as? String == AVVideoColorPrimaries_ITU_R_709_2)
        #expect(tags[kCMFormatDescriptionExtension_TransferFunction] as? String == AVVideoTransferFunction_ITU_R_709_2)
        #expect(tags[kCMFormatDescriptionExtension_YCbCrMatrix] as? String == AVVideoYCbCrMatrix_ITU_R_709_2)
        #expect(tags[kCMFormatDescriptionExtension_AlphaChannelMode] as? String == kCMFormatDescriptionAlphaChannelMode_PremultipliedAlpha as String)
        let pixels = try #require(try await reader.next()?.pixels)
        let i = (64*128+64)*4
        print("HEVC hardware enabled=\(hardware), center BGRA=\(Array(pixels.bytes[i...i+3])), tags=\(tags)")
        for channel in 0..<3 { #expect(abs(Int(pixels.bytes[i+channel])-120) <= 5) }
        #expect(abs(Int(pixels.bytes[i+3])-128) <= 2)
    }
}

extension VideoRevisionTests {
    @Test func realLoopBoundaryReusesPreparedPlayerWithoutFadeOrNewBubble() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try await pack(in: root, frames: 8)
        let scene = try M10Desktop()
        defer { scene.close() }
        scene.prefs.showsSpeechBubble = true
        scene.app.installVideo(root, manifest: manifest, persist: false)
        let view = try #require(scene.view.video)
        let bubble = try #require(view.layer?.sublayers?.last as? CATextLayer)
        try await eventually("Idle with a prepared loop successor") {
            view.activeCommand?.reason == .idle && self.layers(view).contains { $0.opacity == 0 && $0.isReadyForDisplay }
        }
        let old = try #require(layers(view).first { $0.opacity == 1 })
        let prepared = try #require(layers(view).first { $0.opacity == 0 })
        let initial = bubble.string as? String
        try await eventually("Loop boundary committed the prepared player") { prepared.opacity == 1 }
        #expect(old.superlayer == nil && prepared.animation(forKey: "transition") == nil)
        #expect(view.activeCommand?.crossfadeMs == 0 && bubble.string as? String == initial)
        #expect(scene.app.frameTimer == nil && scene.app.videoDebounceTimer == nil)
        try await eventually("Bubble disappears while loops continue") { bubble.animation(forKey: "speech") == nil }
        #expect(bubble.opacity == 0 && view.isPlaybackActive)
    }

    @Test func hoverPreloadGripAndReleaseAtScreenEdge() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var manifest = try await pack(in: root)
        manifest.slots.loops["idle"] = ["idle-a.mov"]
        manifest.slots.oneShots["pokeBody"] = ["wave.mov"]
        let scene = try M10Desktop()
        defer { scene.close() }
        scene.app.installVideo(root, manifest: manifest, persist: false)
        let view = try #require(scene.view.video)
        let canvas = try #require(view.layer?.sublayers?.first)
        let bubble = try #require(view.layer?.sublayers?.last as? CATextLayer)
        try await eventually("Idle playing") { view.isPlaybackActive }
        view.showsSpeechBubble = true
        let speech = try #require(bubble.animation(forKey: "speech") as? CAKeyframeAnimation)
        #expect(speech.duration == 2.8 && bubble.opacity == 0 && bubble.frame.width <= view.bounds.width)
        view.showsSpeechBubble = false
        #expect(bubble.isHidden && bubble.animationKeys() == nil)
        scene.view.onVideoZoneHover?(.body)
        try await eventually("Hover warmed the body clip") {
            self.layers(view).contains { self.clip($0)?.lastPathComponent == "wave.mov" && $0.isReadyForDisplay && $0.opacity == 0 }
        }
        let warm = try #require(layers(view).first { $0.opacity == 0 })
        scene.view.onVideoClick?(.body)
        try await eventually("Pressed body used the warm layer") { warm.opacity == 1 }
        #expect(layers(view).last === warm)
        try await eventually("Back to idle") { view.activeCommand?.reason == .idle }
        view.playClickSquash()
        #expect(canvas.animation(forKey: "click")?.duration == 0.12)
        scene.view.onHoverEnter?()
        #expect(canvas.animation(forKey: "pet")?.duration == 0.40)
        let grip = CGPoint(x: 0.25, y: 0.2)
        scene.view.onDragBegan?(5, grip, scene.panel.frame.midX)
        #expect(canvas.anchorPoint == CGPoint(x: 0.25, y: 0.8))
        #expect(canvas.position == CGPoint(x: view.bounds.width*0.25, y: view.bounds.height*0.8))
        try await eventually("Held motion settled") { !view.isSwayActive }
        #expect(canvas.anchorPoint == CGPoint(x: 0.5, y: 0.5) && canvas.affineTransform() == .identity)
        let point = CGPoint(x: 206, y: 300)
        scene.app.handleDragEnded(finalOrigin: point, precomputedDockResolution: (.notRunning, scene.screens, .notRunning))
        #expect(scene.panel.frame.origin == point && scene.app.strollTimer == nil)
        #expect(canvas.animation(forKey: "landing")?.duration == 0.28)
        scene.app.performSettingsCommand(.showMiko(false))
        #expect(canvas.animationKeys() == nil && bubble.animationKeys() == nil && !view.isPlaybackActive)
    }

    @Test func videoSuppressesAnAlreadyScheduledStroll() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try await pack(in: root)
        var walking: IdleCompanionEngine?
        for seed in UInt64(0)..<200 {
            var engine = IdleCompanionEngine(activityGapRange: 1...1, seed: seed)
            engine.advance(now: -2, displayMode: .alwaysOnDesktop)
            if engine.advance(now: 0, displayMode: .alwaysOnDesktop)?.isHorizontalMove == true { walking = engine; break }
        }
        let scene = try M10Desktop(engine: #require(walking))
        defer { scene.close() }
        scene.app.syncIdleCompanion(advanceNow: true)
        for _ in 0..<16 where scene.app.strollTimer == nil { scene.app.frameTimer?.fire() }
        #expect(scene.app.strollTimer != nil)
        let initial = scene.panel.frame.origin
        scene.app.installVideo(root, manifest: manifest, persist: false)
        scene.app.syncIdleCompanion(advanceNow: true)
        try await Task.sleep(for: .milliseconds(160))
        #expect(scene.app.strollTimer == nil && scene.app.frameTimer == nil && scene.panel.frame.origin == initial)
    }

    @Test func appCancelsPendingTypingExitOnTapDragAndHide() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try await pack(in: root)
        let scene = try M10Desktop()
        defer { scene.close() }
        scene.app.installVideo(root, manifest: manifest, persist: false)
        let view = try #require(scene.view.video)
        for event in ["tap","drag","hide"] {
            scene.app.handleKeyboardTap()
            try await eventually("Typing plays the working loop") { view.activeCommand?.reason == .working }
            scene.clock.now += 2
            try await eventually("A single typing exit timer is pending") { scene.app.videoDebounceTimer != nil }
            let timer = try #require(scene.app.videoDebounceTimer)
            switch event {
            case "tap": scene.app.handleKeyboardTap()
            case "drag":
                scene.view.onDragBegan?(8, .init(x: 0.5,y: 0.5), scene.panel.frame.midX)
                #expect(scene.app.videoDebounceTimer == nil && !timer.isValid)
                scene.app.handleDragEnded(finalOrigin: scene.panel.frame.origin, precomputedDockResolution: (.notRunning, scene.screens, .notRunning))
            default: scene.app.performSettingsCommand(.showMiko(false))
            }
            #expect(!timer.isValid && scene.app.videoDebounceTimer == nil)
        }
    }
}

extension VideoRevisionTests {
    @Test func clickingDuringSleepIntroFinishesExactlyOneWakeClip() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var m = try await pack(in: root, frames: 9)
        m.slots.loops["idle"] = ["idle-a.mov"]
        m.slots.relays["sleeping"] = [.init(start: "wave.mov", loop: "work.mov", end: "drag.mov")]
        let scene = try M10Desktop(engine: IdleCompanionEngine(sleepAfterIdle: 5, seed: 1))
        defer { scene.close() }
        scene.app.installVideo(root, manifest: m, persist: false)
        let view = try #require(scene.view.video)
        scene.clock.now = 6
        scene.app.syncIdleCompanion(advanceNow: true)
        try await eventually("Sleep intro displayed") { view.activeCommand?.clipPath == "wave.mov" }
        var completed: [String] = []
        let finish = view.onFinished
        view.onFinished = { command in completed.append(command.clipPath); finish?(command) }
        scene.view.onVideoClick?(.body)
        #expect(view.activeCommand?.clipPath == "wave.mov")
        try await eventually("Sleep end consumed as the wake animation") { view.activeCommand?.clipPath == "drag.mov" }
        #expect(view.activeCommand?.shouldLoop == false && view.activeCommand?.crossfadeMs == 0)
        try await eventually("Back to idle after one wake") { view.activeCommand?.reason == .idle }
        #expect(completed == ["wave.mov","drag.mov"])
    }

    @Test func panelReplaysDifferentActivitiesInTheSameVideoSlot() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var m = try await pack(in: root, frames: 24)
        m.slots.oneShots["idleVignette"] = ["drinking-tea.mov","sneak-snack.mov"]
        m.slots.loops["idle"] = ["idle-a.mov","idle-ear-play.mov"]
        for name in ["drinking-tea.mov","sneak-snack.mov","idle-ear-play.mov"] {
            try FileManager.default.linkItem(at: root.appendingPathComponent("idle-a.mov"), to: root.appendingPathComponent(name))
        }
        let scene = try M10Desktop()
        defer { scene.close() }
        scene.app.installVideo(root, manifest: m, persist: false)
        let view = try #require(scene.view.video)
        for (state, path) in [(PetStateName.drinking, "drinking-tea.mov"), (.sneakSnack, "sneak-snack.mov"), (.peeking, "idle-ear-play.mov")] {
            scene.app.performSettingsCommand(.preview(state))
            try await eventually("Mapped activity displays its requested clip") { view.activeCommand?.clipPath == path }
        }
        scene.app.performSettingsCommand(.preview(.stretching))
        try await eventually("Stretch is a single ear-play clip") { view.activeCommand?.clipPath == "idle-ear-play.mov" && view.activeCommand?.shouldLoop == false }
        try await eventually("Stretch completion returns to an idle loop") { view.activeCommand?.reason == .idle && view.activeCommand?.shouldLoop == true }
    }
}
