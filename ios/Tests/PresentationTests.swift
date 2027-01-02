import SwiftUI
import UIKit
import XCTest
@testable import CirrusRetro

final class PresentationTests: XCTestCase {
    @MainActor
    func testLibrarySystemAndGameScreenshots() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaultsName = "CirrusRetro.Presentation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer {
            defaults.removePersistentDomain(forName: defaultsName)
            try? FileManager.default.removeItem(at: root)
        }

        let input = URL.cachesDirectory.appendingPathComponent("LibraryCapturePacks", isDirectory: true)
        let usingPrivatePacks = FileManager.default.fileExists(atPath: input.path)
        let packs: [URL]
        if usingPrivatePacks {
            packs = try FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "cirruspack" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            XCTAssertFalse(packs.isEmpty, "No .cirruspack files were staged")
        } else {
            packs = try ["nes-v3", "single-vgm", "hierarchy-r1"].map { name in
                try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "cirruspack",
                                                           subdirectory: "Packages"))
            }
        }

        let store = CollectionStore(applicationSupport: root)
        for pack in packs { XCTAssertTrue(try store.install(from: pack)) }
        let model = PlayerModel(applicationSupport: root, defaults: defaults)
        let deadline = ContinuousClock.now + .seconds(10)
        while model.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.catalog.collections.count, packs.count)
        for collection in model.catalog.collections {
            guard let photo = collection.manifest.console_image else { continue }
            let image = await model.artwork.console(model.consoleURL(collection), image: photo, generation: collection.generation)
            XCTAssertNotNil(image, "Could not decode local console photo for \(collection.id)")
        }

        let originalWindow = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .compactMap(\.keyWindow).first)
        let scene = try XCTUnwrap(originalWindow.windowScene)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            originalWindow.makeKey()
        }
        for (name, size) in [("Default", DynamicTypeSize.large), ("Accessibility-5", .accessibility5)] {
            try await capture("Library-\(name)", in: window, size: size) {
                PlayerView(model: model)
            }
            for collection in model.catalog.collections {
                let package = try XCTUnwrap(model.catalog.packages[collection.id])
                try await capture("System-\(collection.id)-\(name)", in: window, size: size) {
                    system(model, package)
                }
            }
        }

        if usingPrivatePacks {
            for collection in model.catalog.collections {
                let package = try XCTUnwrap(model.catalog.packages[collection.id])
                guard let disc = collection.manifest.games.first?.soundtracks.first,
                      let soundtrack = package.soundtracks[disc.id] else { continue }
                try await capture("Game-\(collection.id)-Local", in: window, size: .large) {
                    gameTracks(package, soundtrack, cover: nil)
                }
            }
        } else {
            try await captureSyntheticGame(model, store: store, root: root, window: window)
            let source = try XCTUnwrap(model.catalog.packages["single-vgm"]?.collection)
            let game = try XCTUnwrap(source.manifest.games.first)
            let longGame = PackManifest.Game(
                id: game.id,
                title: "Signals from the Observatory Beyond the Northern Mountains",
                release_region: game.release_region,
                soundtracks: game.soundtracks
            )
            for (name, games) in [("Empty", [PackManifest.Game]()), ("Long-name", [longGame])] {
                // Exercise the view's defensive empty state without installing an invalid pack.
                let manifest = PackManifest(schema_version: source.manifest.schema_version, revision: source.manifest.revision,
                                            collection_id: source.id, games: games, files: source.manifest.files)
                let package = CollectionCatalog(InstalledCollection(manifest: manifest, generation: source.generation,
                                                                    retired: [], metadata: source.metadata))
                try await capture("System-\(name)", in: window, size: .accessibility5) {
                    system(model, package)
                }
            }
        }
    }

    @MainActor
    private func captureSyntheticGame(_ model: PlayerModel, store: CollectionStore, root: URL, window: UIWindow) async throws {
        let package = try XCTUnwrap(model.catalog.packages["multi-nsf"])
        let soundtrack = try XCTUnwrap(package.soundtracks["disc-base"])
        let scope = SoundtrackSectionID(collection: package.collection.id, soundtrack: soundtrack.manifest.id, section: .music)
        let position = SoundtrackPosition(section: scope, index: 1)
        let sequence = try XCTUnwrap(model.catalog.playbackSequence(at: position, collections: store))
        let player = PlayerSnapshot(playback: PlaybackState(track: sequence.current.track, transport: .playing),
                                    recording: sequence.current.recording, soundtrackPosition: position)
        XCTAssertEqual(player.soundtrackPosition, position)

        let study = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "comment-study", withExtension: "jpg",
                                                            subdirectory: "Packages"))
        let transport = GameCoverStudyTransport(bytes: try Data(contentsOf: study))
        let service = ArtworkService(root: root.appendingPathComponent("GameCoverCapture"), transport: transport)
        let profile = PackManifest.BoxArt(base_url: "https://fi.zophar.net/soundcovers/nintendo-nes-nsf/",
                                       provider: CoverProvider.zophar.rawValue, rights: "Synthetic capture fixture",
                                       access: "track-open", index: nil)
        let available = try XCTUnwrap(CoverRequest(profile, name: "nes_cirrus_synthetic_study.jpg", console: "nes"))
        let missing = try XCTUnwrap(CoverRequest(profile, name: "nes_cirrus_missing_study.jpg", console: "nes"))
        let version: UInt64 = 1
        await service.configure(version, keys: [available.key, missing.key])
        let opening = TrackOpening(available, version: version)
        let loaded = await service.cover(available, version: version, opening: opening)
        let image = try XCTUnwrap(loaded.image)
        XCTAssertGreaterThan(image.height, image.width)
        let unavailable = await service.cover(missing, version: version, opening: TrackOpening(missing, version: version))
        guard case .missing(.http(404), _) = unavailable else {
            return XCTFail("Expected a synthetic 404")
        }

        try await capture("Game-Artwork-Music-Playing", in: window, size: .large) {
            gameTracks(package, soundtrack, cover: loaded, player: player)
        }
        try await capture("Game-Artwork-Everything", in: window, size: .large) {
            gameTracks(package, soundtrack, cover: loaded, section: .everything)
        }
        try await capture("Game-Unavailable", in: window, size: .large) {
            gameTracks(package, soundtrack, cover: unavailable)
        }
        try await capture("Game-Loading", in: window, size: .large) {
            gameTracks(package, soundtrack, cover: nil, artworkEnabled: true)
        }
        let longTitle = CollectionCatalog.Soundtrack(manifest: soundtrack.manifest, gameID: soundtrack.gameID,
                                                     gameTitle: "Signals from the Observatory Beyond the Northern Mountains",
                                                     music: soundtrack.music)
        try await capture("Game-Disabled-Long-Title-Accessibility-5", in: window, size: .accessibility5) {
            gameTracks(package, longTitle, cover: nil)
        }
        var music = soundtrack.music
        let activeTrack = try XCTUnwrap(music.dropFirst(position.index).first)
        music[position.index] = PackManifest.Track(
            id: activeTrack.id, title: "Return to the Observatory at Dawn", file: activeTrack.file,
            index: activeTrack.index, composer: activeTrack.composer,
            duration_ms: activeTrack.duration_ms, fade_ms: activeTrack.fade_ms, sound_effect: activeTrack.sound_effect
        )
        let longTrackTitle = CollectionCatalog.Soundtrack(manifest: soundtrack.manifest, gameID: soundtrack.gameID,
                                                          gameTitle: soundtrack.gameTitle, music: music)
        try await capture("Game-Long-Track-Playing-Accessibility-5", in: window, size: .accessibility5, scrollToEnd: true) {
            gameTracks(package, longTrackTitle, cover: loaded, player: player)
        }

        let reused = await service.cover(available, version: version, opening: opening)
        XCTAssertNotNil(reused.image)
        let paths = await transport.paths
        XCTAssertEqual(paths, [available.path, missing.path])
    }

    @MainActor
    func testGameTrackMetadataUsesKnownFieldsOnly() throws {
        var track = PackManifest.Track(id: "track", title: "Track", file: "track.nsf", index: 1)
        func metadata(native: PackageNES? = nil) -> String? {
            GameTrackRow(track: track, number: 1, native: native, transport: nil) {}.metadata
        }
        XCTAssertNil(metadata())
        track.duration_ms = -1
        track.fade_ms = 5000
        XCTAssertNil(metadata())
        track.composer = "Fixture composer"
        XCTAssertEqual(metadata(), "Fixture composer")
        track.duration_ms = 73_000
        let duration = Duration.seconds(73).formatted(.time(pattern: .minuteSecond))
        XCTAssertEqual(metadata(), "Fixture composer · \(duration)")
        track.composer = nil
        XCTAssertEqual(metadata(), duration)

        var native = try JSONDecoder().decode(PackageNES.self, from: Data(#"{"authors":[],"bodies":[73000],"fades":[]}"#.utf8))
        track.duration_ms = nil
        XCTAssertEqual(metadata(native: native), duration)
        native.bodies = [-1]
        XCTAssertNil(metadata(native: native))
        native.bodies = []
        XCTAssertNil(metadata(native: native))
    }

    @MainActor
    private func gameTracks(_ package: CollectionCatalog, _ soundtrack: CollectionCatalog.Soundtrack, cover: CoverResult?,
                            player: PlayerSnapshot = PlayerSnapshot(), section: SoundtrackSection = .music,
                            artworkEnabled: Bool = false) -> some View {
        NavigationStack {
            GameTrackList(package: package, soundtrack: soundtrack, section: .constant(section),
                          player: player, busy: false, cover: cover?.image,
                          artworkDetails: artworkEnabled || cover != nil ? SoundtrackCoverDetails(
                            provider: .zophar, result: cover, manifest: package.collection.manifest
                          ) : nil) { _ in }
        }
    }

    @MainActor
    private func system(_ model: PlayerModel, _ package: CollectionCatalog) -> some View {
        NavigationStack {
            CollectionView(model: model, package: package, path: .constant(NavigationPath()))
        }
    }

    @MainActor
    private func capture<Content: View>(_ name: String, in window: UIWindow, size: DynamicTypeSize,
                                       scrollToEnd: Bool = false, @ViewBuilder content: () -> Content) async throws {
        let viewport = CGSize(width: min(window.bounds.width, 375), height: min(window.bounds.height, 667))
        let container = UIViewController()
        container.view.backgroundColor = .black
        container.traitOverrides.horizontalSizeClass = .compact
        container.traitOverrides.preferredContentSizeCategory = size.isAccessibilitySize ? .accessibilityExtraExtraExtraLarge : .large
        let host = UIHostingController(rootView: content().dynamicTypeSize(size))
        container.addChild(host)
        container.view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.centerXAnchor.constraint(equalTo: container.view.centerXAnchor),
            host.view.topAnchor.constraint(equalTo: container.view.topAnchor),
            host.view.widthAnchor.constraint(equalToConstant: viewport.width),
            host.view.heightAnchor.constraint(equalToConstant: viewport.height)
        ])
        host.didMove(toParent: container)
        window.rootViewController = container
        window.makeKeyAndVisible()
        // Let visible rows display their predecoded photos.
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(host.view.bounds.size, viewport)
        if scrollToEnd {
            let scroll = try XCTUnwrap(scrollView(in: host.view))
            let end = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            XCTAssertGreaterThan(end, 0)
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: end), animated: false)
            try await Task.sleep(for: .milliseconds(300))
        }
        let renderer = UIGraphicsImageRenderer(bounds: host.view.bounds)
        let image = renderer.image { _ in
            XCTAssertTrue(host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true))
        }
        let screenshot = XCTAttachment(image: image)
        screenshot.name = "\(name)-\(Int(viewport.width))x\(Int(viewport.height))pt"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    private func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }
}

private actor GameCoverStudyTransport: ArtworkTransport {
    let bytes: Data
    var paths: [String] = []

    init(bytes: Data) { self.bytes = bytes }

    func fetch(_ request: CoverRequest, conditions: ArtworkHeaders) async throws -> ArtworkResponse {
        paths.append(request.path)
        if request.path.hasSuffix("nes_cirrus_missing_study.jpg") {
            return ArtworkResponse(status: 404, headers: ["cache-control": "max-age=3600"])
        }
        return ArtworkResponse(status: 200, headers: ["content-type": "image/jpeg", "cache-control": "max-age=3600"], bytes: bytes)
    }
}
