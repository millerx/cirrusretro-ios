import SwiftUI
import UIKit
import XCTest
@testable import CirrusRetro

final class PresentationTests: XCTestCase {
    @MainActor
    func testLibraryAndSystemScreenshots() async throws {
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

        if !usingPrivatePacks {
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
    private func system(_ model: PlayerModel, _ package: CollectionCatalog) -> some View {
        NavigationStack {
            CollectionView(model: model, package: package, path: .constant(NavigationPath()))
        }
    }

    @MainActor
    private func capture<Content: View>(_ name: String, in window: UIWindow, size: DynamicTypeSize,
                                       @ViewBuilder content: () -> Content) async throws {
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
        let renderer = UIGraphicsImageRenderer(bounds: host.view.bounds)
        let image = renderer.image { _ in
            XCTAssertTrue(host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true))
        }
        let screenshot = XCTAttachment(image: image)
        screenshot.name = "\(name)-\(Int(viewport.width))x\(Int(viewport.height))pt"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
