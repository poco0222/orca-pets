import Foundation
import MikoVideoCore
import Testing

func videoTestManifest() -> VideoPackManifest {
    var manifest = VideoPackManifest(name: "Miko")
    manifest.slots.loops["idle"] = ["idle.mov"]
    manifest.slots.relays["working"] = [.init(start: "work-start.mov", loop: "work-loop.mov", end: "work-end.mov")]
    manifest.slots.oneShots["clickWave"] = ["wave.mov"]
    return manifest
}

struct VideoPackManifestTests {
    @Test func friendlyDefaultsAndMissingDeclaredFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("manifest.json")
        try Data(#"{"version":1,"name":"Miko","slots":{"loops":{"idle":["idle.mov"]}}}"#.utf8).write(to: path)
        #expect(throws: VideoError.self) { try VideoPackManifest.load(in: root) }
        try Data().write(to: root.appendingPathComponent("idle.mov"))
        let manifest = try VideoPackManifest.load(in: root)
        #expect(manifest.playbackRates == nil)
        #expect(manifest.clipTimePhases == nil && manifest.allowedPhases(for: "idle.mov") == nil)
        #expect(manifest.canvasWidth == 512 && manifest.canvasHeight == 512)
        #expect(manifest.standingHeightRatio == 0.74 && manifest.footBaselineY == 0.9)
        #expect(manifest.paths == ["idle.mov"] && manifest.referenceAnchor == nil)
        for invalid in [0.0, -0.1, 1.01, .nan, .infinity] {
            var bad = manifest
            bad.referenceAnchor = .init(centerX: 0.5, footY: 1, subjectHeight: invalid)
            #expect(throws: VideoError.self) { try bad.validate() }
        }
        let link = root.appendingPathComponent("outside.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        var modified = manifest
        modified.slots.oneShots["cheer"] = ["outside.mov"]
        try JSONEncoder().encode(modified).write(to: path)
        #expect(throws: VideoError.self) { try VideoPackManifest.load(in: root) }
    }

    @Test func playbackRatesRoundTripAndDefaultEmptyPools() throws {
        var manifest = videoTestManifest()
        manifest.playbackRates = .init(transitions: 4, slots: ["sleeping": 0.25], clips: ["wave.mov": 1.8])
        let decoded = try JSONDecoder().decode(VideoPackManifest.self, from: JSONEncoder().encode(manifest))
        try decoded.validate()
        #expect(decoded.playbackRates == manifest.playbackRates)
        let partial = try JSONDecoder().decode(VideoPlaybackRates.self, from: Data(#"{"transitions":1.2}"#.utf8))
        #expect(partial == .init(transitions: 1.2))
    }

    @Test func clipTimePhasesRoundTripAndRejectInvalidEntries() throws {
        var manifest = videoTestManifest()
        manifest.clipTimePhases = ["wave.mov": ["morning", "lateNight"]]
        let decoded = try JSONDecoder().decode(VideoPackManifest.self, from: JSONEncoder().encode(manifest))
        try decoded.validate()
        #expect(decoded.allowedPhases(for: "wave.mov") == [.morning, .lateNight])
        #expect(decoded.allowedPhases(for: "idle.mov") == nil)
        for invalid in [["missing.mov": ["morning"]], ["wave.mov": []], ["wave.mov": ["daytime", "dawn"]]] {
            manifest.clipTimePhases = invalid
            #expect(throws: VideoError.self) { try manifest.validate() }
        }
    }

    @Test func rejectsInvalidPlaybackRateValuesAndKeys() {
        var manifest = videoTestManifest()
        for rate in [0.0, -0.5, 0.24, 4.01, .nan, .infinity] {
            for rates in [VideoPlaybackRates(transitions: rate), .init(slots: ["idle": rate]), .init(clips: ["idle.mov": rate])] {
                manifest.playbackRates = rates
                #expect(throws: VideoError.self) { try manifest.validate() }
            }
        }
        for rates in [VideoPlaybackRates(slots: ["missing": 1]), .init(clips: ["missing.mov": 1])] {
            manifest.playbackRates = rates
            #expect(throws: VideoError.self) { try manifest.validate() }
        }
    }

    @Test(arguments: ["", "..", "../a.mov", "/a.mov", "clips/../a.mov", "clips//a.mov", "C:\\a.mov", "a.mp4"])
    func unsafePath(_ path: String) {
        var manifest = videoTestManifest()
        manifest.slots.oneShots["cheer"] = [path]
        #expect(throws: VideoError.self) { try manifest.validate() }
    }
}

