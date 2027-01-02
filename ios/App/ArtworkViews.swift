import SwiftUI

struct ArtworkSettings: View {
    @ObservedObject var model: PlayerModel

    var body: some View {
        Form {
            Section {
                if let item = model.verifiedNES {
                    Text("Verified NES collection · Revision \(item.manifest.revision)")
                    Text("For private US identification on this iPhone only. Opening a game’s tracks can request one image. Zophar’s Domain sees the image filename and your IP address. No background downloads or automatic retries.")
                    Toggle("Show Zophar box art", isOn: Binding(get: { model.zopharGeneration == item.generation },
                                                                 set: { model.setZopharArtwork($0) }))
                        .disabled(model.busy)
                } else {
                    Text("Import the verified owner NES package to enable Zophar box art.")
                }
            } header: {
                Text("Zophar’s Domain")
            } footer: {
                Text("Turning this off removes Zophar thumbnails. A replacement collection needs separate approval.")
            }
            Section {
                Text("For private, noncommercial identification in the United States only. Box art loads only when you open a game’s tracks. Each request tells Libretro the image name and your device’s IP address. Music works offline.")
                Toggle("Show Libretro box art", isOn: Binding(get: { model.remoteArtwork }, set: {
                    model.setRemoteArtwork($0)
                }))
            } header: {
                Text("Libretro Thumbnails")
            } footer: {
                Text("Turning this off removes Libretro thumbnails. Console photos come from your collections.")
            }
            Section {
                Button("Clear artwork cache", role: .destructive) {
                    model.refreshArtwork(clear: true)
                }
                if let message = model.artworkMessage { Text(message) }
            }
        }
        .navigationTitle("Artwork")
    }
}

struct CirrusArtworkFade: ViewModifier {
    let startPoint: UnitPoint
    let endPoint: UnitPoint

    func body(content: Content) -> some View {
        content.mask {
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: 0.65),
                .init(color: .clear, location: 1)
            ], startPoint: startPoint, endPoint: endPoint)
        }
    }
}

struct ConsoleArtwork: View {
    enum Layout {
        case library, system
    }

    let model: PlayerModel
    let collection: InstalledCollection
    var layout: Layout = .library
    @State private var image: CGImage?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            switch layout {
            case .library: libraryArtwork
            case .system: systemArtwork
            }
        }
        .accessibilityHidden(true)
        .task(id: collection.generation) {
            image = nil
            guard let photo = collection.manifest.console_image else { return }
            let result = await model.artwork.console(model.consoleURL(collection), image: photo, generation: collection.generation)
            if !Task.isCancelled { image = result }
        }
    }

    private var libraryArtwork: some View {
        let compact = typeSize.isAccessibilitySize
        return Color.clear
            .frame(width: compact ? 96 : 130, height: compact ? 46 : 108, alignment: .leading)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, compact ? 0 : CirrusStyle.Spacing.small)
                        .modifier(CirrusArtworkFade(startPoint: .leading, endPoint: .trailing))
                } else {
                    fallback(size: compact ? 20 : 28)
                }
            }
    }

    private var systemArtwork: some View {
        Color.clear
            .frame(height: collection.manifest.console_image == nil ? 56 : 176)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .modifier(CirrusArtworkFade(startPoint: .top, endPoint: .bottom))
                } else {
                    fallback(size: 36)
                }
            }
    }

    private func fallback(size: CGFloat) -> some View {
        Image(systemName: "gamecontroller")
            .font(.system(size: size, weight: .light))
            .foregroundStyle(CirrusStyle.violet)
    }
}

struct GameCoverHeader: View {
    let image: CGImage?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Color.clear
            .frame(height: 176)
            .overlay {
                ZStack {
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    } else {
                        if !reduceTransparency {
                            LinearGradient(colors: [Color(red: 0.10, green: 0.09, blue: 0.23), .black],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        }
                        Image(systemName: "gamecontroller")
                            .font(.system(size: 38, weight: .light))
                            .foregroundStyle(CirrusStyle.violet)
                    }
                }
                .clipped()
                .modifier(CirrusArtworkFade(startPoint: .top, endPoint: .bottom))
            }
            .accessibilityHidden(true)
    }
}

struct SoundtrackCoverDetails: View {
    let provider: CoverProvider?
    let result: CoverResult?
    let manifest: PackManifest
    private var hostName: String { provider == .zophar ? "Zophar’s Domain" : "Libretro" }

    private func reason(_ issue: CoverResult.Issue) -> String {
        switch issue {
        case .denied: return "The provider denied access. Requests have stopped."
        case .reopen: return "Open the tracks again to check for a cover."
        case .unavailable: return "Box art unavailable."
        case .unmapped: return "No cover listed for this game."
        case .localOnly: return "This collection uses offline references."
        case .offline: return "Offline. No usable cached cover."
        case .connection: return "Couldn’t reach \(hostName)."
        case .verification: return "Couldn’t verify a safe connection to \(hostName)."
        case .response: return "Unexpected response from \(hostName)."
        case .mediaType: return "Unexpected image type from \(hostName)."
        case .tooLarge: return "The cover exceeds the 4 MiB download limit."
        case .image: return "Failed image validation."
        case .noTransform: return "\(hostName) doesn’t allow resizing this image."
        case .http(404): return "Cover not found at \(hostName) (404)."
        case .http(let status): return "\(hostName) returned HTTP \(status)."
        case .throttled: return "\(hostName) rate limit reached (429)."
        case .providerPaused: return "\(hostName) temporarily unavailable (503)."
        case .retryPaused: return "HTTP request failed. Waiting to retry."
        }
    }

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: CirrusStyle.Spacing.small) {
                if let result {
                    if case .missing(let issue, let retry) = result {
                        Text(verbatim: reason(issue)).font(.subheadline)
                        if case .image(let rejection) = issue {
                            Text(verbatim: rejection.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        if let retry {
                            let minute = Date(timeIntervalSince1970: ceil(retry.timeIntervalSince1970 / 60) * 60)
                            let format: Date.FormatStyle.DateStyle = Calendar.current.isDateInToday(minute) ? .omitted : .abbreviated
                            Text("Retry available after \(minute.formatted(date: format, time: .shortened)).")
                                .font(.footnote)
                        }
                    }
                } else {
                    Text("Loading cover…").font(.subheadline)
                }
                if let provider {
                    Text("\(provider.rawValue) · Private US identification only").font(.caption)
                }
                NavigationLink("Artwork credits") { ArtworkCredits(manifest: manifest) }
                    .frame(minHeight: CirrusStyle.minimumTarget, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Artwork details")
                .frame(minHeight: CirrusStyle.minimumTarget, alignment: .leading)
        }
        .font(.subheadline)
        .foregroundStyle(CirrusStyle.secondaryText)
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
                    } else if art.access == "track-open" {
                        Text("Zophar’s Domain hosts the images. Owner-supplied NES mapping for private US identification only. Artwork belongs to its respective rights holders. No redistribution or endorsement.")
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
