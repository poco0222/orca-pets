import AppKit
import Combine
import MikoPetCore
import MikoVideoCore
@testable import MikoVideo
@testable import MikoPet
import Testing

@Suite(.serialized)
struct VideoPackTransactionTests: Sendable {
    private var fm: FileManager { .default }

    private func baseline(at root: URL) async throws -> VideoPackManifest {
        try fm.createDirectory(at: root.appendingPathComponent("clips"), withIntermediateDirectories: true)
        var manifest = VideoPackManifest(name: "Baseline")
        manifest.canvasWidth = 128
        manifest.canvasHeight = 128
        manifest.slots.loops["idle"] = ["clips/idle.mov"]
        manifest.slots.oneShots["idleVignette"] = ["clips/drinking-tea.mov"]
        manifest.drinkingFirstSipSeconds = 0.1
        let clip = root.appendingPathComponent(manifest.paths[0])
        try await MikoVideoFixture.write(clip, key: .alpha, side: 128, frames: 3)
        try fm.linkItem(at: clip, to: root.appendingPathComponent(manifest.paths[1]))
        try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent("manifest.json"))
        return manifest
    }

    @MainActor private func desktop(_ prefs: PetPreferences, resolver: VideoPackResolver, user: URL,
                                    panel: VideoTestPanel = .init(contentRect: NSRect(x: 0, y: 0, width: 128, height: 128))) -> AppDelegate {
        _ = NSApplication.shared
        prefs.isOrcaSyncPaused = true
        let app = AppDelegate(preferences: prefs, orcaTracker: VideoTestTracker(), resolver: resolver)
        app.userPackDirectory = user
        app.setupPetPanel(panel: panel)
        return app
    }

    @MainActor @Test(arguments: ["saved", "bundled", "unavailable"])
    func invalidSelectionDuringStartupRestoresCandidatesAndKeepsDiagnostic(_ candidate: String) async throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let rejected = dir.appendingPathComponent("no-manifest", isDirectory: true)
        try fm.createDirectory(at: rejected, withIntermediateDirectories: true)
        let bundled = candidate == "unavailable" ? dir.appendingPathComponent("missing-bundle") : VideoTestDesktop.packRoot
        let saved = dir.appendingPathComponent("saved-pack")
        if candidate == "saved" { try await MikoVideoFixture.writeShortPack(at: saved) }
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        prefs.videoPackPath = candidate == "bundled" ? nil : saved.path
        let originalPreference = prefs.videoPackPath
        let panel = VideoTestPanel(contentRect: NSRect(x: 0, y: 0, width: 128, height: 128))
        let app = desktop(prefs, resolver: .init(bundled: bundled, packaged: true, searchFrom: []),
                          user: dir.appendingPathComponent("user"), panel: panel)
        defer { app.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification)) }
        let settings = try #require(app.settingsController(on: nil)), view = try #require(panel.contentView as? PetContentView)
        app.resolveVideo()
        #expect(app.installedPack == nil)
        view.onDrop?(rejected)
        try await waitForVideo { settings.model.snapshot.packError != nil }
        if candidate == "unavailable" {
            try await waitForVideo { settings.model.snapshot.packError?.contains(bundled.path) == true }
            #expect(settings.model.snapshot.packError?.contains(saved.path) == true)
            #expect(app.installedPack == nil && settings.model.snapshot.catalog == nil)
        } else {
            try await waitForVideo { view.video?.isPlaybackActive == true }
            let pack = try #require(app.installedPack)
            #expect(pack.root.path == (candidate == "saved" ? saved : bundled).path)
            #expect(pack.source == (candidate == "saved" ? .customExternal : .bundled))
            #expect(pack.manifest.paths.count == 26 && settings.model.snapshot.catalog?.items.count == 18)
        }
        let error = try #require(settings.model.snapshot.packError)
        #expect(error.contains(rejected.path) && error.contains("manifest.json"))
        #expect(prefs.videoPackPath == originalPreference)
    }

    @MainActor @Test(arguments: [false, true])
    func queuedImportCreatesUserPackAfterAllStartupCandidatesFail(_ submitSecondClip: Bool) async throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let user = dir.appendingPathComponent("user"), missing = dir.appendingPathComponent("missing-bundle")
        let clip = dir.appendingPathComponent("cheer.mov"), second = dir.appendingPathComponent("poke-body.mov")
        try await MikoVideoFixture.write(clip, key: .alpha, side: 128, frames: 3)
        if submitSecondClip { try fm.copyItem(at: clip, to: second) }
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        prefs.videoPackPath = dir.appendingPathComponent("missing-saved").path
        let app = desktop(prefs, resolver: .init(bundled: missing, packaged: true, searchFrom: []), user: user)
        defer { app.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification)) }
        let settings = try #require(app.settingsController(on: nil))
        var errors: [String] = []
        let observer = settings.model.$snapshot.sink { if let message = $0.packError { errors.append(message) } }
        defer { observer.cancel() }
        app.resolveVideo()
        app.importVideo(clip)
        if submitSecondClip { app.importVideo(second) }
        #expect(app.installedPack == nil && !fm.fileExists(atPath: user.path))
        try await waitForVideo { app.installedPack?.root.path == user.path }
        #expect(errors.contains { $0.contains(missing.path) })
        #expect(errors.contains { $0.contains(user.path) } == submitSecondClip)
        #expect(try VideoPackManifest.load(in: user).paths == ["clips/cheer.mov"])
        #expect(prefs.videoPackPath == user.path && app.installedPack?.source == .customExternal)
        #expect(settings.model.snapshot.catalog?.items.contains { $0.slot == .cheer && $0.path == "clips/cheer.mov" } == true)
    }

    @MainActor @Test(arguments: ["saved", "CLI", "both", "no fallback"])
    func coldStartSkipsCorruptExternalMedia(_ corrupt: String) async throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let cli = dir.appendingPathComponent("cli"), saved = dir.appendingPathComponent("saved")
        let builtin = dir.appendingPathComponent("Miko.app/Contents/Resources/VideoPack")
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        prefs.videoPackPath = saved.path
        let resolver = VideoPackResolver(bundled: builtin, packaged: true, searchFrom: [MikoVideoFixture.repo])
        let panel = VideoTestPanel(contentRect: NSRect(x: 0, y: 0, width: 128, height: 128))
        let app = desktop(prefs, resolver: resolver, user: dir.appendingPathComponent("user"), panel: panel)
        defer { app.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification)) }
        var bad = [URL]()
        if corrupt != "no fallback" { _ = try await baseline(at: builtin) }
        _ = try await baseline(at: saved)
        if corrupt != "saved" { app.launchVideoPack = cli; _ = try await baseline(at: cli); bad.append(cli) }
        if corrupt != "CLI" { bad.append(saved) }
        for pack in bad {
            try Data([1, 2, 3]).write(to: pack.appendingPathComponent("clips/idle.mov"), options: .atomic)
            #expect(try VideoPackManifest.load(in: pack).paths.count == 2)
        }
        let settings = try #require(app.settingsController(on: nil))
        app.resolveVideo()
        try await waitForVideo { settings.model.snapshot.packError != nil }
        let error = try #require(settings.model.snapshot.packError)
        for root in bad { #expect(error.contains(root.path) && error.contains("clips/idle.mov")) }
        if corrupt == "no fallback" {
            #expect(app.installedPack == nil && settings.model.snapshot.catalog == nil && error.contains(builtin.path))
        } else {
            let pack = try #require(app.installedPack)
            #expect(pack.root.path == (corrupt == "CLI" ? saved : builtin).path)
            #expect(pack.source == (corrupt == "CLI" ? .customExternal : .bundled))
            let diagnostics = try #require(pack.diagnostic)
            #expect(bad.allSatisfy { diagnostics.contains($0.path) })
            if bad.count == 2 { #expect(diagnostics.hasPrefix(cli.path)) }
            #expect(settings.model.snapshot.catalog != nil)
            try await waitForVideo { (panel.contentView as? PetContentView)?.video?.isPlaybackActive == true }
        }
        #expect(prefs.videoPackPath == saved.path)
    }

    @MainActor @Test(arguments: [false, true], [false, true])
    func cliReadOnlyImportRestartsWithOriginalPreference(_ savedPreference: Bool, _ alias: Bool) async throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        let saved = dir.appendingPathComponent("saved")
        if savedPreference { _ = try await baseline(at: saved); prefs.videoPackPath = saved.path }
        for packaged in [true, false] {
            let home = dir.appendingPathComponent(packaged ? "bundle" : "dev")
            let root = home.appendingPathComponent(packaged ? "Miko.app/Contents/Resources/VideoPack" : "Assets/VideoPack")
            let manifest = try await baseline(at: root), link = home.appendingPathComponent("alias")
            try fm.createSymbolicLink(at: link, withDestinationURL: root)
            let resolver = VideoPackResolver(bundled: packaged ? root : nil, packaged: packaged, searchFrom: [home])
            let user = home.appendingPathComponent("User/VideoPack")
            let app = desktop(prefs, resolver: resolver, user: user)
            app.launchVideoPack = alias ? link : root
            let clip = home.appendingPathComponent("cheer.mov")
            try fm.copyItem(at: root.appendingPathComponent(manifest.paths[0]), to: clip)
            app.resolveVideo()
            if !alias { try await waitForVideo { app.installedPack?.source == .cliOverride } }
            app.importVideo(clip)
            try await waitForVideo { app.installedPack?.root.path == user.path }
            #expect(app.launchVideoPack == user && app.installedPack?.source == .cliOverride)
            #expect(app.installedPack?.manifest.paths.contains("clips/cheer.mov") == true)
            #expect(try VideoPackManifest.load(in: root).paths == manifest.paths)
            #expect(try VideoPackManifest.load(in: user).paths.count == manifest.paths.count + 1)
            #expect(prefs.videoPackPath == (savedPreference ? saved.path : nil))
            app.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification))
            let restarted = desktop(PetPreferences(defaults: defaults), resolver: resolver, user: user)
            restarted.resolveVideo()
            try await waitForVideo { restarted.installedPack != nil }
            #expect(restarted.installedPack?.root.path == (savedPreference ? saved : root).path)
            restarted.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification))
        }
    }

    @MainActor @Test(arguments: ["finish", "restore", "choose"])
    func duplicateFirstImportPreservesPublicationAndExplicitSelection(_ selection: String) async throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let bundle = dir.appendingPathComponent("Miko.app/Contents/Resources/VideoPack")
        let manifest = try await baseline(at: bundle)
        let first = dir.appendingPathComponent("cheer.mov"), second = dir.appendingPathComponent("poke-body.mov")
        for dest in [first, second] { try fm.copyItem(at: bundle.appendingPathComponent(manifest.paths[0]), to: dest) }
        let user = dir.appendingPathComponent("User/VideoPack"), parentAlias = dir.appendingPathComponent("alias")
        try fm.createDirectory(at: user.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: parentAlias, withDestinationURL: user.deletingLastPathComponent())
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        let resolver = VideoPackResolver(bundled: bundle, packaged: true, searchFrom: [])
        let panel = VideoTestPanel(contentRect: NSRect(x: 0, y: 0, width: 128, height: 128))
        let app = desktop(prefs, resolver: resolver, user: user, panel: panel)
        let other = dir.appendingPathComponent("custom", isDirectory: true)
        if selection == "choose" { _ = try await baseline(at: other) }
        defer { app.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification)) }
        app.resolveVideo()
        try await waitForVideo { app.installedPack?.source == .bundled }
        let settings = try #require(app.settingsController(on: nil))
        app.importVideo(first)
        app.userPackDirectory = parentAlias.appendingPathComponent("VideoPack")
        app.importVideo(second)
        #expect(settings.model.snapshot.packError?.contains(user.path) == true)
        if selection == "restore" { app.performSettingsCommand(.restorePack) }
        if selection == "choose" { (panel.contentView as? PetContentView)?.onDrop?(other) }
        try await waitForVideo { (try? VideoPackManifest.load(in: user))?.paths.contains("clips/cheer.mov") == true }
        #expect(try !VideoPackManifest.load(in: user).paths.contains("clips/poke-body.mov"))
        if selection == "choose" {
            try await waitForVideo { app.installedPack?.root.path == other.path }
            #expect(prefs.videoPackPath == other.path)
        } else if selection == "restore" {
            try await waitForVideo { settings.model.snapshot.packError == nil }
            #expect(app.installedPack?.root.path == bundle.path && prefs.videoPackPath == nil)
        } else {
            try await waitForVideo { app.installedPack?.root.path == user.path }
            #expect(prefs.videoPackPath == user.path && settings.model.snapshot.packError == nil)
            #expect(settings.model.snapshot.catalog?.items.contains { $0.path == "clips/cheer.mov" } == true)
            app.importVideo(dir.appendingPathComponent("missing.mov"))
            try await waitForVideo { settings.model.snapshot.packError != nil }
            app.importVideo(second)
            try await waitForVideo { app.installedPack?.manifest.paths.contains("clips/poke-body.mov") == true }
        }
    }

    @Test func offlineOutputsPreserveSignedResourcesAndRepositoryAssets() async throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let external = dir.appendingPathComponent("source")
        _ = try await baseline(at: external)
        let app = dir.appendingPathComponent("Copy.app")
        let resources = app.appendingPathComponent("Contents/Resources")
        let media = external.appendingPathComponent("clips")
        let executable = app.appendingPathComponent("Contents/MacOS/MikoPet")

        func run(_ tool: URL, _ arguments: [String]) throws -> (status: Int32, error: String) {
            let child = Process(), pipe = Pipe()
            child.executableURL = tool
            child.arguments = arguments
            child.standardError = pipe
            child.standardOutput = FileHandle.nullDevice
            try child.run()
            let stderr = pipe.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            return (child.terminationStatus, String(decoding: stderr, as: UTF8.self))
        }

        let signing = URL(fileURLWithPath: "/usr/bin/codesign")
        if let release = ProcessInfo.processInfo.environment["MIKO_SIGNED_APP_FIXTURE"] {
            try fm.copyItem(at: URL(fileURLWithPath: release), to: app)
        } else {
            try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: MikoVideoFixture.repo.appendingPathComponent(".build/debug/MikoPet"), to: executable)
            try fm.createDirectory(at: resources, withIntermediateDirectories: true)
            try fm.copyItem(at: external, to: resources.appendingPathComponent("VideoPack"))
            let info = ["CFBundleIdentifier": "test.mikopet.output", "CFBundleExecutable": "MikoPet", "CFBundlePackageType": "APPL"]
            try PropertyListEncoder().encode(info).write(to: app.appendingPathComponent("Contents/Info.plist"))
            try #require(run(signing, ["--force", "--sign", "-", app.path]).status == 0)
        }
        let verify = ["--verify", "--deep", "--strict", app.path]
        try #require(run(signing, verify).status == 0)
        func inventory() throws -> [String] {
            try #require(fm.enumerator(atPath: app.path)?.allObjects as? [String]).sorted()
        }
        let mixedPath = URL(fileURLWithPath: dir.path + "/resource-link/../new/subdir/output")
        try fm.createSymbolicLink(at: dir.appendingPathComponent("resource-link"), withDestinationURL: resources.appendingPathComponent("VideoPack"))
        #expect(VideoPackResolver.resolvedDirectory(mixedPath).path == resources.appendingPathComponent("new/subdir/output").standardizedFileURL.path)
        #expect(throws: VideoError.self) { try VideoPackResolver.requireWritableOutput(mixedPath) }
        let before = try inventory()
        let alias = dir.appendingPathComponent("resource-alias"), repo = dir.appendingPathComponent("repo")
        try fm.createSymbolicLink(at: alias, withDestinationURL: resources)
        try fm.createDirectory(at: repo.appendingPathComponent("Sources/MikoPet"), withIntermediateDirectories: true)
        let dev = repo.appendingPathComponent("Assets/VideoPack")
        try fm.createDirectory(at: dev, withIntermediateDirectories: true)
        let devAlias = dir.appendingPathComponent("dev-alias")
        try fm.createSymbolicLink(at: devAlias, withDestinationURL: dev)
        let clip = media.appendingPathComponent("idle.mov")
        for root in [resources, resources.appendingPathComponent("VideoPack"), alias.appendingPathComponent("VideoPack"), devAlias] {
            let png = root.appendingPathComponent("preview.png").path
            let pack = root.appendingPathComponent("nested/pack").path
            let movie = root.appendingPathComponent("fresh.mov").path
            let outside = dir.appendingPathComponent("output.mov").path
            for args in [["--render-video-preview", external.path, png], ["--package-video-pack", external.path, pack],
                         ["--ingest-video", clip.path, movie], ["--ingest-batch", media.path, pack],
                         ["--ingest-video", clip.path, outside, "--preview", png]] {
                let result = try run(executable, args)
                #expect(result.status != 0 && result.error.contains("Read-only video pack"), "Unexpected result for \(args[0])")
            }
        }
        let report = dir.appendingPathComponent("output.json")
        try fm.createSymbolicLink(at: report, withDestinationURL: resources.appendingPathComponent("VideoPack/manifest.json"))
        let result = try run(executable, ["--ingest-video", clip.path, dir.appendingPathComponent("output.mov").path])
        #expect(result.status != 0 && result.error.contains("Read-only video pack"))
        #expect(try inventory() == before)
        #expect(try fm.contentsOfDirectory(atPath: dev.path).isEmpty)
        #expect(try run(signing, verify).status == 0)
        print("21 offline output requests rejected; signed app inventory unchanged (\(before.count) entries); strict signature valid")
    }

    @Test func unsupportedLaunchArgumentsExitWithUsage() async throws {
        let executable = MikoVideoFixture.repo.appendingPathComponent(".build/debug/MikoPet")
        for args in [["--verify-assets", "."], ["--package-assets", ".", "."], ["--renderer", "classic"],
                     ["--bogus"], ["--video-pack"], ["--video-pack", ""], ["--package-video-pack"]] {
            let process = Process(), stderr = Pipe()
            process.executableURL = executable
            process.arguments = args
            process.standardError = stderr
            try process.run()
            let deadline = ContinuousClock.now + .seconds(5)
            while process.isRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            if process.isRunning { process.terminate(); Issue.record("Unexpected GUI launch for \(args)"); return }
            #expect(process.terminationStatus != 0)
            #expect(String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("Usage: MikoPet"))
        }
    }

    @MainActor @Test func brokenBundleCanBeRepairedFromSettingsAndFirstImportPublishesAfterVerification() async throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let bundle = dir.appendingPathComponent("Miko.app/Contents/Resources/VideoPack")
        let external = dir.appendingPathComponent("External", isDirectory: true)
        let manifest = try await baseline(at: external)
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        prefs.displayMode = .alwaysOnDesktop
        prefs.isOrcaSyncPaused = true
        let resolver = VideoPackResolver(bundled: bundle, packaged: true, searchFrom: [MikoVideoFixture.repo])
        let app = AppDelegate(preferences: prefs, orcaTracker: VideoTestTracker(), resolver: resolver)
        _ = NSApplication.shared
        let panel = VideoTestPanel(contentRect: NSRect(x: 0, y: 0, width: 128, height: 128))
        app.setupPetPanel(panel: panel)
        defer { app.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification)) }
        app.resolveVideo()
        let settings = try #require(app.settingsController(on: nil))
        let view = try #require(panel.contentView as? PetContentView)
        try await waitForVideo { settings.model.snapshot.packError != nil }
        #expect(view.video == nil && settings.model.snapshot.catalog == nil)
        let menu = try #require(view.onRequestContextMenu?())
        #expect(menu.items.contains { $0.keyEquivalent == "," && $0.action != nil })
        view.onDrop?(external)
        try await waitForVideo { app.installedPack?.source == .customExternal }
        #expect(prefs.videoPackPath == external.path)
        try fm.createDirectory(at: bundle.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: external, to: bundle)
        app.performSettingsCommand(.restorePack)
        try await waitForVideo { app.installedPack?.source == .bundled }
        let user = dir.appendingPathComponent("User/VideoPack")
        app.userPackDirectory = user
        let before = try #require(view.video)
        #expect(prefs.videoPackPath == nil && app.installedPack?.source == .bundled)
        let input = dir.appendingPathComponent("cheer.mov")
        try fm.copyItem(at: external.appendingPathComponent(manifest.paths[0]), to: input)
        view.onDrop?(input)
        #expect(prefs.videoPackPath == nil && view.video === before)
        try await waitForVideo { prefs.videoPackPath == user.path }
        #expect(try Set(VideoPackManifest.load(in: user).paths) == Set(manifest.paths + ["clips/cheer.mov"]))
        #expect(try VideoPackManifest.load(in: bundle).paths == manifest.paths)
        await #expect(throws: VideoError.self) { try await VideoPackLibrary.importClip(input, to: bundle) }
        let fresh = bundle.appendingPathComponent("clips/fresh.mov")
        await #expect(throws: VideoError.self) { try await VideoChromaIngestor.ingest(input, to: fresh) }
        #expect(!fm.fileExists(atPath: fresh.path))
        let missing = dir.appendingPathComponent("Missing", isDirectory: true)
        view.onDrop?(missing)
        try await waitForVideo { view.onRequestContextMenu?().items.contains { $0.title.localizedCaseInsensitiveContains("manifest") } == true }
        #expect(app.installedPack?.root.path == user.path && prefs.videoPackPath == user.path)
        view.onDrop?(external)
        app.performSettingsCommand(.restorePack)
        try await waitForVideo { app.installedPack?.source == .bundled }
        try await Task.sleep(for: .milliseconds(250))
        #expect(prefs.videoPackPath == nil && app.installedPack?.source == .bundled)
        #expect(try VideoPackManifest.load(in: user).paths.contains("clips/cheer.mov"))
    }

    @Test func packagesOnlyDeclaredRegularDataAndPreservesExistingDestination() async throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let src = dir.appendingPathComponent("source"), dst = dir.appendingPathComponent("output")
        var manifest = try await baseline(at: src)
        let alias = src.appendingPathComponent("nested/link.mov")
        try fm.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: alias, withDestinationURL: src.appendingPathComponent("clips/idle.mov"))
        manifest.slots.loops["idle"] = ["nested/link.mov"]
        let json = src.appendingPathComponent("manifest.json")
        try JSONEncoder().encode(manifest).write(to: json)
        try Data([42]).write(to: src.appendingPathComponent("report.json"))
        try fm.createDirectory(at: dst, withIntermediateDirectories: false)
        try await VideoCommands.run(["--package-video-pack", src.path, dst.path])
        let regular = dst.appendingPathComponent("nested/link.mov")
        #expect(try regular.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false)
        #expect(try Data(contentsOf: regular) == Data(contentsOf: alias))
        #expect(!fm.fileExists(atPath: dst.appendingPathComponent("report.json").path))
        let original = try Data(contentsOf: dst.appendingPathComponent("manifest.json"))
        let sourceAlias = dir.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: sourceAlias, withDestinationURL: src)
        for target in [src, sourceAlias, src.appendingPathComponent("inside"), sourceAlias.appendingPathComponent("nested/out"), dir, dst] {
            await #expect(throws: (any Error).self) { try await VideoPackLibrary.package(src, to: target) }
        }
        #expect(try Data(contentsOf: dst.appendingPathComponent("manifest.json")) == original)
        let empty = dir.appendingPathComponent("empty")
        try fm.createDirectory(at: empty, withIntermediateDirectories: false)
        manifest.drinkingFirstSipSeconds = 100
        try JSONEncoder().encode(manifest).write(to: json)
        await #expect(throws: VideoError.self) { try await VideoPackLibrary.package(src, to: empty) }
        #expect(try fm.contentsOfDirectory(atPath: empty.path).isEmpty)
        try fm.removeItem(at: alias)
        try fm.createSymbolicLink(at: alias, withDestinationURL: regular)
        await #expect(throws: VideoError.self) { try await VideoPackLibrary.package(src, to: empty) }
        #expect(try fm.contentsOfDirectory(atPath: empty.path).isEmpty)
    }

    @Test func atomicImportSeedsAnEmptyPackAndPreservesCustomFiles() async throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let builtin = dir.appendingPathComponent("Bundle/VideoPack"), user = dir.appendingPathComponent("User/VideoPack")
        let manifest = try await baseline(at: builtin)
        let resolver = VideoPackResolver(bundled: builtin, packaged: true, searchFrom: [])
        let fromCustomWorkingDirectory = VideoPackResolver(bundled: builtin, packaged: false, searchFrom: [user])
        #expect(!fromCustomWorkingDirectory.isReadOnly(user))
        let original = try Data(contentsOf: builtin.appendingPathComponent("manifest.json"))
        let imported = dir.appendingPathComponent("cheer.mov")
        try fm.copyItem(at: builtin.appendingPathComponent("clips/idle.mov"), to: imported)
        let link = dir.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: link, withDestinationURL: builtin)
        await #expect(throws: VideoError.self) { try await VideoPackLibrary.importClip(imported, to: link, protectedBy: resolver) }
        await #expect(throws: (any Error).self) {
            try await VideoPackLibrary.importClip(dir.appendingPathComponent("missing.mov"), to: user, baseline: builtin, protectedBy: resolver)
        }
        #expect(!fm.fileExists(atPath: user.path))
        try fm.createDirectory(at: user, withIntermediateDirectories: true)
        try await VideoPackLibrary.importClip(imported, to: user, baseline: builtin, protectedBy: resolver)
        let first = try VideoPackManifest.load(in: user)
        #expect(Set(first.paths) == Set(manifest.paths + ["clips/cheer.mov"]) && first.drinkingFirstSipSeconds == 0.1)
        let custom = user.appendingPathComponent("custom.txt")
        try Data([77]).write(to: custom)
        let replacement = dir.appendingPathComponent("drinking-tea.mov")
        try fm.copyItem(at: imported, to: replacement)
        try await VideoPackLibrary.importClip(replacement, to: user, baseline: builtin, protectedBy: resolver)
        let second = try VideoPackManifest.load(in: user)
        #expect(second.paths == first.paths && second.drinkingFirstSipSeconds == nil && second.referenceAnchor == first.referenceAnchor)
        #expect(try Data(contentsOf: custom) == Data([77]))
        let corrupt = user.appendingPathComponent("manifest.json")
        try Data([0]).write(to: corrupt)
        await #expect(throws: (any Error).self) {
            try await VideoPackLibrary.importClip(imported, to: user, baseline: builtin, protectedBy: resolver)
        }
        #expect(try Data(contentsOf: corrupt) == Data([0]) && Data(contentsOf: custom) == Data([77]))
        #expect(try Data(contentsOf: builtin.appendingPathComponent("manifest.json")) == original)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: user.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: user.path) }
        await #expect(throws: VideoError.self) { try await VideoPackLibrary.importClip(imported, to: user, protectedBy: resolver) }
    }
}
