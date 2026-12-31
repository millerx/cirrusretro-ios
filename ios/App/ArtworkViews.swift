import SwiftUI

struct ArtworkSettings: View {
    @ObservedObject var model: PlayerModel
    @State private var cleared = false

    var body: some View {
        Form {
            Section {
                Text("For private, noncommercial identification in the United States only. When a game is visible, Libretro receives the requested image name and your device’s IP address. Music works offline.")
                Toggle("Show Libretro box art", isOn: Binding(get: { model.remoteArtwork }, set: {
                    cleared = false
                    model.setRemoteArtwork($0)
                }))
            } header: {
                Text("Optional downloads")
            } footer: {
                Text("Turning this off removes downloaded artwork. Console photos come from your collections.")
            }
            Section {
                Button("Clear artwork cache", role: .destructive) {
                    model.refreshArtwork(clear: true)
                    cleared = true
                }
                if cleared { Text("Cache cleared. Visible games may download artwork again if enabled.") }
            }
        }
        .navigationTitle("Artwork")
    }
}

private struct Thumbnail: View {
    let image: CGImage?
    let label: String
    let symbol: String
    var body: some View {
        if let image {
            Image(decorative: image, scale: 1)
                .resizable().scaledToFit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: label))
        } else {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

struct ConsoleThumbnail: View {
    let model: PlayerModel
    let collection: InstalledCollection
    @State private var image: CGImage?

    var body: some View {
        let credit = collection.manifest.console_image?.credit
        Thumbnail(image: image, label: credit?.title ?? "Console", symbol: "gamecontroller")
            .frame(width: 96, height: 60)
            .task(id: collection.generation) {
                image = nil
                guard let photo = collection.manifest.console_image else { return }
                let result = await model.artwork.console(model.consoleURL(collection), image: photo, generation: collection.generation)
                if !Task.isCancelled { image = result }
            }
    }
}

struct GameThumbnail: View {
    @ObservedObject var model: PlayerModel
    let request: CoverRequest?
    let name: String
    @Environment(\.scenePhase) private var phase
    @State private var visible = false
    @State private var image: CGImage?
    @State private var displayed: UInt64?

    var body: some View {
        let demand = visible && phase == .active && !model.busy && request != nil ? model.artworkVersion : nil
        Thumbnail(image: displayed == demand && demand != nil ? image : nil,
                  label: "Box art for \(name) from Libretro Thumbnails", symbol: "gamecontroller")
            .frame(width: 48, height: 60)
            .onScrollVisibilityChange(threshold: 0.25) { visible = $0 }
            .onDisappear { image = nil; displayed = nil }
            .task(id: demand) {
                image = nil
                displayed = nil
                guard let request, let demand else { return }
                // Don't send requests for games merely passing through a scroll.
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                let result = await model.artwork.cover(request, version: demand)
                guard !Task.isCancelled else { return }
                image = result
                displayed = demand
            }
    }
}

struct ArtworkCredits: View {
    let manifest: PackManifest

    private func notice(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: label).font(.headline)
            Text(verbatim: value).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        List {
            if let credit = manifest.console_image?.credit {
                Section("Console photograph") {
                    notice("Title", credit.title)
                    notice("Author", credit.author)
                    notice("Source", credit.source)
                    notice("License", credit.license)
                    if let uri = credit.license_url { notice("License URI", uri) }
                    notice("Modifications", credit.changes)
                    Text("The photograph is scaled for display. No endorsement is implied.")
                }
            }
            if let art = manifest.box_art {
                Section("Game box art") {
                    notice("Provider", art.provider)
                    notice("Source", art.base_url)
                    notice("Rights", art.rights)
                    if let index = art.index {
                        notice("Index date", index.as_of)
                        notice("Index SHA-256", index.sha256)
                        notice("Release evidence where used", "No-Intro · https://datomatic.no-intro.org/terms.html")
                        Text("Artwork belongs to its respective rights holders. Libretro Thumbnails hosts the images. For private US identification only. No redistribution or endorsement.")
                    } else {
                        Text("Offline reference only. No images are requested.")
                    }
                }
                Section("Image references") {
                    ForEach(manifest.games) { game in
                        if let cover = game.cover { notice(game.title, cover) }
                    }
                }
            }
        }
        .textSelection(.enabled)
        .navigationTitle("Artwork credits")
    }
}
