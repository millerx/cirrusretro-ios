import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct CirrusRetroApp: App {
    @StateObject private var model = PlayerModel()

    var body: some Scene {
        WindowGroup { PlayerView(model: model) }
    }
}

struct PlayerView: View {
    @ObservedObject var model: PlayerModel
    @State private var choosing = false
    @State private var query = ""
    @State private var tab = 0
    @State private var path = NavigationPath()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $path) {
                List {
                    if model.importing {
                        HStack {
                            ProgressView("Importing…")
                            Spacer()
                            Button("Cancel") { model.cancelImport() }
                        }
                        .libraryListRow()
                    }
                    if let message = model.libraryMessage {
                        Text(message).foregroundStyle(CirrusStyle.primaryText)
                            .libraryListRow()
                    }
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        LibraryBrand()
                            .libraryListRow(top: CirrusStyle.Spacing.large)
                        librarySections
                    } else {
                        searchResults
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(CirrusStyle.background.ignoresSafeArea())
                .environment(\.colorScheme, .dark)
                .tint(CirrusStyle.accent)
                .navigationDestination(for: LibraryRoute.self) { route in
                    LibraryDestination(model: model, route: route, path: $path, opening: nil) { tab = 1 }
                }
                .navigationDestination(for: TrackVisit.self) { visit in
                    LibraryDestination(model: model, route: visit.route, path: $path, opening: visit.opening) { tab = 1 }
                }
                .navigationTitle("Library")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $query, prompt: "Search music")
                .toolbarBackground(CirrusStyle.background, for: .navigationBar, .tabBar)
                .toolbarBackground(.visible, for: .navigationBar, .tabBar)
                .toolbarColorScheme(.dark, for: .navigationBar, .tabBar)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        NavigationLink {
                            ArtworkSettings(model: model)
                        } label: {
                            Label("Artwork settings", systemImage: "photo")
                                .foregroundStyle(CirrusStyle.accent)
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { choosing = true } label: { Label("Import from Files", systemImage: "plus") }
                            .tint(CirrusStyle.accent)
                            .disabled(model.busy)
                    }
                }
                .fileImporter(isPresented: $choosing, allowedContentTypes: [.data, UTType(importedAs: "org.cirrusretro.cirruspack")],
                              allowsMultipleSelection: true) { result in
                    switch result {
                    case .success(let urls): model.open(urls)
                    case .failure(let error):
                        if (error as NSError).code != NSUserCancelledError {
                            model.libraryMessage = error.localizedDescription
                        }
                    }
                }
            }
            .tabItem { Label("Library", systemImage: "music.note.list") }
            .tag(0)

            NavigationStack { NowPlayingView(model: model) }
                .tabItem { Label("Playback", systemImage: "play.circle") }
                .tag(1)
        }
        .onChange(of: phase) { _, phase in
            if phase == .active { Task { await model.artwork.purgeExpired() } }
        }
    }

    @ViewBuilder
    private var librarySections: some View {
        ForEach(model.catalog.collections) { collection in
            Button {
                path.append(LibraryRoute.collection(collection.id))
            } label: {
                LibraryTile(title: model.catalog.collectionDisplayName(for: collection.id)) {
                    ConsoleArtwork(model: model, collection: collection)
                }
            }
            .buttonStyle(CirrusGlassButtonStyle())
            .libraryListRow()
        }
        if !model.recordings.isEmpty {
            Button {
                path.append(LibraryRoute.imports)
            } label: {
                LibraryTile(title: "Individual Imports") {
                    Image(systemName: "music.note.list")
                        .font(CirrusStyle.rowTitle)
                        .foregroundStyle(CirrusStyle.accent)
                        .frame(width: 34)
                        .padding(.leading, CirrusStyle.Spacing.medium)
                }
            }
            .buttonStyle(CirrusGlassButtonStyle())
            .libraryListRow()
        }
        if model.recordings.isEmpty && model.catalog.collections.isEmpty && !model.busy {
            Text("Import a cirruspack, NSF, NSFe, SPC or VGM file to start your library.")
                .foregroundStyle(CirrusStyle.secondaryText)
                .libraryListRow()
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        let results = model.catalog.search(query)
        if results.isEmpty {
            Text("No matching music")
                .foregroundStyle(CirrusStyle.secondaryText)
                .libraryListRow()
        }
        ForEach(results) { result in
            LibrarySearchRow(model: model, result: result, path: $path) { tab = 1 }
                .listRowBackground(CirrusStyle.background)
        }
    }
}

enum CirrusStyle {
    static let background = Color.black
    static let accent = Color(red: 0, green: 229.0 / 255, blue: 1)
    static let violet = Color(red: 148.0 / 255, green: 112.0 / 255, blue: 1)
    static let primaryText = Color(white: 0.96)
    static let secondaryText = Color(white: 0.72)
    static let brandTitle = Font.largeTitle.weight(.bold)
    static let compactBrandTitle = Font.title2.weight(.bold)
    static let rowTitle = Font.headline.weight(.semibold)
    static let minimumTarget: CGFloat = 44
    static let cornerRadius: CGFloat = 18

    enum Spacing {
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let standard: CGFloat = 16
        static let large: CGFloat = 24
    }
}

struct CirrusGlassSurface: ViewModifier {
    var isSelected = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let outline = RoundedRectangle(cornerRadius: CirrusStyle.cornerRadius)
        return content
            .background {
                if reduceTransparency {
                    outline.fill(isSelected ? Color(red: 0.04, green: 0.18, blue: 0.20) : Color(white: 0.10))
                } else {
                    outline.fill(LinearGradient(
                        colors: [
                            isSelected ? CirrusStyle.accent.opacity(0.18) : Color(white: 0.18).opacity(0.62),
                            Color(white: 0.06).opacity(0.82)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                }
            }
            .clipShape(outline)
            .overlay {
                outline.strokeBorder(isSelected ? CirrusStyle.accent : .white.opacity(contrast == .increased ? 0.46 : 0.19))
                    .allowsHitTesting(false)
            }
            .contentShape(outline)
    }
}

struct CirrusGlassButtonStyle: ButtonStyle {
    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minHeight: CirrusStyle.minimumTarget)
            .modifier(CirrusGlassSurface(isSelected: isSelected || configuration.isPressed))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private extension View {
    func libraryListRow(top: CGFloat = 0) -> some View {
        listRowInsets(EdgeInsets(top: top, leading: CirrusStyle.Spacing.standard,
                                bottom: CirrusStyle.Spacing.medium, trailing: CirrusStyle.Spacing.standard))
            .listRowSeparator(.hidden)
            .listRowBackground(CirrusStyle.background)
    }
}

private struct LibraryTile<Artwork: View>: View {
    let title: String
    @ViewBuilder let artwork: () -> Artwork
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 0) {
                artwork().accessibilityHidden(true)
                titleAndChevron
            }
            .padding(CirrusStyle.Spacing.standard)
        } else {
            HStack(spacing: CirrusStyle.Spacing.small) {
                artwork().accessibilityHidden(true)
                titleAndChevron
                    .padding(.trailing, CirrusStyle.Spacing.standard)
            }
        }
    }

    private var titleAndChevron: some View {
        HStack(spacing: CirrusStyle.Spacing.small) {
            Text(verbatim: title)
                .font(CirrusStyle.rowTitle)
                .foregroundStyle(CirrusStyle.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, CirrusStyle.Spacing.medium)
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(CirrusStyle.accent)
                .accessibilityHidden(true)
        }
    }
}

private struct LibraryBrand: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var wordmark: some View {
        Text("\(Text(verbatim: "Cirrus").foregroundColor(CirrusStyle.primaryText))\(Text(verbatim: "Retro").foregroundColor(CirrusStyle.accent))")
            .lineLimit(1)
    }

    private var mark: some View {
        PulseMark()
            .fill(CirrusStyle.accent)
            .frame(width: 50, height: 22.36)
            .shadow(color: CirrusStyle.accent.opacity(reduceTransparency ? 0 : 0.28), radius: 7)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: CirrusStyle.Spacing.medium) {
                mark
                wordmark.font(CirrusStyle.brandTitle).fixedSize(horizontal: true, vertical: false)
            }
            VStack(spacing: CirrusStyle.Spacing.small) {
                mark
                wordmark.font(CirrusStyle.compactBrandTitle).minimumScaleFactor(0.75)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, CirrusStyle.Spacing.medium)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CirrusRetro")
        .accessibilityAddTraits(.isHeader)
    }
}

private struct PulseMark: Shape {
    func path(in rect: CGRect) -> Path {
        // Waveform outline from Pulse.png, translated to its 720 × 322 foreground bounds.
        let outline: [CGPoint] = [
            .init(x: 0, y: 270), .init(x: 116, y: 270), .init(x: 116, y: 0),
            .init(x: 361, y: 0), .init(x: 361, y: 270), .init(x: 504, y: 270),
            .init(x: 504, y: 0), .init(x: 720, y: 0), .init(x: 720, y: 52),
            .init(x: 556, y: 52), .init(x: 556, y: 322), .init(x: 309, y: 322),
            .init(x: 309, y: 52), .init(x: 168, y: 52), .init(x: 168, y: 322),
            .init(x: 0, y: 322)
        ]
        var path = Path()
        path.addLines(outline.map {
            CGPoint(x: rect.minX + $0.x * rect.width / 720, y: rect.minY + $0.y * rect.height / 322)
        })
        path.closeSubpath()
        return path
    }
}

// Non-restorable visit. Only an explicit activation can create an opening.
private struct TrackVisit: Hashable {
    let route: LibraryRoute
    let opening: TrackOpening

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.opening === rhs.opening }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(opening)) }
}

private struct LibraryLink<Label: View>: View {
    @ObservedObject var model: PlayerModel
    @Binding var path: NavigationPath
    let route: LibraryRoute
    @ViewBuilder let label: () -> Label
    @Environment(\.scenePhase) private var phase

    private var trackRequest: CoverRequest? {
        switch route {
        case .game(let id, _), .soundtrack(let id, _):
            return model.catalog.packages[id]?.trackRequest(for: route)
        default: return nil
        }
    }

    private func canOpen(_ request: CoverRequest) -> Bool {
        guard !request.synthetic else { return false }
        switch request.provider {
        case .libretro: return model.remoteArtwork
        case .zophar:
            guard let owner = request.ownerGeneration else { return false }
            return owner == model.zopharGeneration
        }
    }

    var body: some View {
        if let request = trackRequest, canOpen(request) {
            Button {
                if phase == .active, !model.busy, let version = model.artworkVersion {
                    path.append(TrackVisit(route: route, opening: TrackOpening(request, version: version)))
                } else {
                    path.append(route)
                }
            } label: {
                HStack {
                    label()
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: route, label: label)
        }
    }
}

private struct LibrarySearchRow: View {
    @ObservedObject var model: PlayerModel
    let result: LibrarySearchResult
    @Binding var path: NavigationPath
    let showPlayback: () -> Void

    var body: some View {
        switch result.id {
        case .route(let route):
            LibraryLink(model: model, path: $path, route: route) {
                LibraryTitle(title: result.title, subtitle: result.context)
            }
        case .track(let id, let track):
            if let package = model.catalog.packages[id], let item = package.tracks[track] {
                PackageTrackRow(model: model, collection: package.collection, track: item.manifest,
                                subtitle: result.context, showPlayback: showPlayback)
            }
        }
    }
}

private struct LibraryDestination: View {
    @ObservedObject var model: PlayerModel
    let route: LibraryRoute
    @Binding var path: NavigationPath
    let opening: TrackOpening?
    let showPlayback: () -> Void
    @State private var pendingRemoval: Recording?

    var body: some View {
        switch route {
        case .collection(let id):
            if let package = model.catalog.packages[id] {
                CollectionView(model: model, package: package, path: $path)
            } else {
                ContentUnavailableView("Collection unavailable", systemImage: "music.note.list")
            }
        case .game(let id, let gameID):
            if let package = model.catalog.packages[id] {
                switch package.gameDestination(gameID) {
                case .tracks(let soundtrack):
                    SoundtrackView(model: model, package: package, soundtrack: soundtrack, opening: opening, showPlayback: showPlayback)
                case .soundtracks(let game):
                    List(game.soundtracks) { soundtrack in
                        LibraryLink(model: model, path: $path, route: .soundtrack(collection: id, id: soundtrack.id)) {
                            Text(verbatim: soundtrack.title)
                        }
                    }
                    .navigationTitle(game.title)
                case nil:
                    ContentUnavailableView("Game unavailable", systemImage: "music.note.list")
                }
            } else {
                ContentUnavailableView("Game unavailable", systemImage: "music.note.list")
            }
        case .soundtrack(let id, let soundtrackID):
            if let package = model.catalog.packages[id], let soundtrack = package.soundtracks[soundtrackID] {
                SoundtrackView(model: model, package: package, soundtrack: soundtrack, opening: opening, showPlayback: showPlayback)
            } else {
                ContentUnavailableView("Soundtrack unavailable", systemImage: "music.note.list")
            }
        case .imports:
            individualImports
        case .recording(let id):
            RecordingView(model: model, id: id, showPlayback: showPlayback)
        }
    }

    private var individualImports: some View {
        List(model.recordings) { item in
            NavigationLink(value: LibraryRoute.recording(item.id)) {
                LibraryTitle(title: item.title, subtitle: item.available
                             ? [item.metadata.artist, item.metadata.format.rawValue]
                                .filter { !$0.isEmpty }.joined(separator: " · ")
                             : "File missing")
            }
            .swipeActions(allowsFullSwipe: false) {
                Button("Remove", role: .destructive) { pendingRemoval = item }
                    .disabled(model.busy)
            }
        }
        .navigationTitle("Individual Imports")
        .confirmationDialog("Remove from Library?", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { item in
            Button("Remove", role: .destructive) { model.remove(item) }
        } message: { item in
            Text(item.title)
        }
    }

}

private struct SoundtrackView: View {
    @ObservedObject var model: PlayerModel
    let package: CollectionCatalog
    let soundtrack: CollectionCatalog.Soundtrack
    let opening: TrackOpening?
    let showPlayback: () -> Void
    @State private var section = SoundtrackSection.music
    @Environment(\.scenePhase) private var phase
    @State private var cover: (demand: CoverDemand, result: CoverResult)?

    private struct CoverDemand: Equatable {
        let request: CoverRequest
        let version: UInt64
    }

    private var coverDemand: CoverDemand? {
        guard phase == .active, !model.busy, model.showsArtwork(package.collection), let version = model.artworkVersion,
              let request = package.covers[soundtrack.gameID], !request.synthetic else { return nil }
        return CoverDemand(request: request, version: version)
    }

    private func coverResult(for demand: CoverDemand?) -> CoverResult? {
        guard let request = package.covers[soundtrack.gameID] else {
            return .missing(package.games[soundtrack.gameID]?.cover == nil ? .unmapped : .localOnly)
        }
        guard !request.synthetic else { return .missing(.localOnly) }
        guard let demand else { return .missing(.unavailable) }
        return cover?.demand == demand ? cover?.result : nil
    }

    var body: some View {
        let collection = package.collection
        let demand = coverDemand
        let artworkEnabled = model.showsArtwork(collection)
        let result = artworkEnabled ? coverResult(for: demand) : nil
        GameTrackList(package: package, soundtrack: soundtrack, section: $section,
                      player: model.player, busy: model.busy, cover: result?.image,
                      artworkDetails: artworkEnabled ? SoundtrackCoverDetails(
                        provider: package.covers[soundtrack.gameID]?.provider,
                        result: result, manifest: collection.manifest
                      ) : nil) { position in
            model.chooseTrack(at: position)
            showPlayback()
        }
        // Only an opened track page owns a request. Scrolling and changing
        // sections must not trigger new cache reads or network requests.
        .task(id: demand) {
            cover = nil
            guard let demand else { opening?.invalidate(); return }
            let result = await model.artwork.cover(demand.request, version: demand.version, opening: opening)
            guard !Task.isCancelled else { return }
            cover = (demand, result)
        }
        .task(id: coverDeadline) {
            guard let deadline = coverDeadline else { return }
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
            guard !Task.isCancelled, let demand, coverDeadline == deadline else { return }
            cover = (demand, .missing(.reopen))
        }
        .onDisappear { opening?.invalidate(); cover = nil }
    }

    private var coverDeadline: Date? {
        guard case .loaded(_, let deadline) = cover?.result else { return nil }
        return deadline
    }
}

struct GameTrackList: View {
    let package: CollectionCatalog
    let soundtrack: CollectionCatalog.Soundtrack
    @Binding var section: SoundtrackSection
    let player: PlayerSnapshot
    let busy: Bool
    let cover: CGImage?
    let artworkDetails: SoundtrackCoverDetails?
    let play: (SoundtrackPosition) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let collection = package.collection
        let hasMusicSection = collection.manifest.usesNativeCatalog
        let shownSection = hasMusicSection ? section : .everything
        let scope = SoundtrackSectionID(collection: collection.id, soundtrack: soundtrack.manifest.id,
                                        section: shownSection)
        let tracks = soundtrack.tracks(in: shownSection)
        ScrollView {
            GameCoverHeader(image: cover)
            VStack(alignment: .leading, spacing: CirrusStyle.Spacing.medium) {
                title
                if hasMusicSection {
                    sectionSelector
                }
                if shownSection == .music {
                    if tracks.isEmpty {
                        Text("No tracks in Music")
                            .foregroundStyle(CirrusStyle.secondaryText)
                    } else {
                        Button {
                            play(SoundtrackPosition(section: scope, index: 0))
                        } label: {
                            Label("Play music", systemImage: "play.fill")
                                .font(CirrusStyle.rowTitle)
                                .foregroundStyle(CirrusStyle.background)
                                .padding(CirrusStyle.Spacing.small)
                                .frame(maxWidth: .infinity, minHeight: CirrusStyle.minimumTarget)
                                .background(CirrusStyle.accent, in: RoundedRectangle(cornerRadius: CirrusStyle.cornerRadius))
                                .contentShape(RoundedRectangle(cornerRadius: CirrusStyle.cornerRadius))
                        }
                        .buttonStyle(.plain)
                        .opacity(busy ? 0.5 : 1)
                        .disabled(busy)
                    }
                }
                artworkDetails
                LazyVStack(spacing: 0) {
                    ForEach(tracks.indices, id: \.self) { index in
                        let track = tracks[index]
                        let position = SoundtrackPosition(section: scope, index: index)
                        let transport = player.transport(recordingID: collection.recordingID(for: track),
                                                         track: track.playerIndex, generation: collection.generation,
                                                         position: position)
                        GameTrackRow(track: track, number: index + 1,
                                     native: collection.metadata[track.file]?.packageNES,
                                     transport: transport) { play(position) }
                            .disabled(busy)
                        if index + 1 < tracks.count {
                            Rectangle()
                                .fill(.white.opacity(contrast == .increased ? 0.32 : 0.18))
                                .frame(height: 1)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            .padding(.horizontal, CirrusStyle.Spacing.standard)
            .padding(.bottom, CirrusStyle.Spacing.large)
        }
        .background(CirrusStyle.background.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .tint(CirrusStyle.accent)
        .navigationTitle("Tracks")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(CirrusStyle.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: CirrusStyle.Spacing.small) {
            Text(verbatim: soundtrack.gameTitle)
                .font(CirrusStyle.brandTitle)
                .foregroundStyle(CirrusStyle.primaryText)
                .accessibilityAddTraits(.isHeader)
            if (package.games[soundtrack.gameID]?.soundtracks.count ?? 0) > 1 {
                Text(verbatim: soundtrack.manifest.title)
                    .font(.subheadline)
                    .foregroundStyle(CirrusStyle.secondaryText)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sectionSelector: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: CirrusStyle.Spacing.small))
            : AnyLayout(HStackLayout(spacing: CirrusStyle.Spacing.small))
        return layout {
            ForEach(SoundtrackSection.allCases, id: \.self) { candidate in
                Button {
                    section = candidate
                } label: {
                    Text(candidate.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(section == candidate ? CirrusStyle.accent : CirrusStyle.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(CirrusStyle.Spacing.small)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(CirrusGlassButtonStyle(isSelected: section == candidate))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Soundtrack section")
    }

}

struct GameTrackRow: View {
    let track: PackManifest.Track
    let number: Int
    let native: PackageNES?
    let transport: PlaybackState.Transport?
    let play: () -> Void

    var metadata: String? {
        let index = track.playerIndex
        let nativeDuration = native.flatMap { $0.bodies.indices.contains(index) ? $0.bodies[index] : nil }
        let duration = (nativeDuration ?? track.duration_ms).flatMap { milliseconds in
            milliseconds >= 0
                ? Duration.milliseconds(milliseconds).formatted(.time(pattern: .minuteSecond))
                : nil
        }
        let fields = [track.composer, duration].compactMap { $0 }.filter { !$0.isEmpty }
        return fields.isEmpty ? nil : fields.joined(separator: " · ")
    }

    var body: some View {
        let current = transport != nil
        let subtitle = metadata
        Button(action: play) {
            HStack(alignment: .firstTextBaseline, spacing: CirrusStyle.Spacing.medium) {
                Group {
                    switch transport {
                    case .playing: Image(systemName: "waveform")
                    case .paused: Image(systemName: "pause.fill")
                    default: Text(number, format: .number.grouping(.never)).monospacedDigit()
                    }
                }
                .font(.subheadline)
                .foregroundStyle(current ? CirrusStyle.accent : CirrusStyle.secondaryText)
                .frame(minWidth: 24, alignment: .leading)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: track.title)
                        .font(CirrusStyle.rowTitle)
                        .foregroundStyle(current ? CirrusStyle.accent : CirrusStyle.primaryText)
                    if let subtitle {
                        Text(verbatim: subtitle)
                            .font(.subheadline)
                            .foregroundStyle(CirrusStyle.secondaryText)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, CirrusStyle.Spacing.small)
            .padding(.horizontal, CirrusStyle.Spacing.medium)
            .frame(minHeight: CirrusStyle.minimumTarget)
            .modifier(GameTrackSurface(isCurrent: current))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Track \(number), \(track.title)"))
        .accessibilityValue(Text(verbatim: [subtitle, transport?.rawValue].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

private struct GameTrackSurface: ViewModifier {
    let isCurrent: Bool

    func body(content: Content) -> some View {
        if isCurrent {
            content.modifier(CirrusGlassSurface(isSelected: true))
        } else {
            content.contentShape(Rectangle())
        }
    }
}

private struct PackageTrackRow: View {
    @ObservedObject var model: PlayerModel
    let collection: InstalledCollection
    let track: PackManifest.Track
    var subtitle: String? = nil
    var position: SoundtrackPosition? = nil
    let showPlayback: () -> Void

    var body: some View {
        LibraryTrackRow(model: model, recordingID: collection.recordingID(for: track), track: track.playerIndex,
                        generation: collection.generation, position: position, title: track.title, subtitle: subtitle) {
            if let position {
                model.chooseTrack(at: position)
            } else {
                model.chooseTrack(.package(collection: collection.id, track: track.id))
            }
            showPlayback()
        }
    }
}

private struct LibraryTitle: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading) {
            Text(verbatim: title)
            if let subtitle {
                Text(verbatim: subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct CollectionView: View {
    @ObservedObject var model: PlayerModel
    let package: CollectionCatalog
    @Binding var path: NavigationPath
    @State private var confirmingRemoval = false
    @State private var query = ""
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let collection = package.collection
        let name = model.catalog.collectionDisplayName(for: collection.id)
        let filtering = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let games = package.games(matching: query)
        return List {
            if !filtering {
                VStack(alignment: .leading, spacing: CirrusStyle.Spacing.small) {
                    ConsoleArtwork(model: model, collection: collection, layout: .system)
                    Text(verbatim: name)
                        .font(CirrusStyle.brandTitle)
                        .foregroundStyle(CirrusStyle.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                .libraryListRow(top: CirrusStyle.Spacing.small)
            }
            if games.isEmpty {
                Text(filtering ? "No matching games" : "No games in this collection")
                    .foregroundStyle(CirrusStyle.secondaryText)
                    .libraryListRow(top: CirrusStyle.Spacing.small)
            }
            ForEach(games) { game in
                LibraryLink(model: model, path: $path, route: .game(collection: collection.id, id: game.id)) {
                    Text(verbatim: game.title)
                        .font(.body)
                        .foregroundStyle(CirrusStyle.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, CirrusStyle.Spacing.small)
                        .frame(maxWidth: .infinity, minHeight: CirrusStyle.minimumTarget, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .listRowInsets(EdgeInsets(top: 0, leading: CirrusStyle.Spacing.standard,
                                        bottom: 0, trailing: CirrusStyle.Spacing.standard))
                .listRowSeparator(.hidden, edges: .top)
                .listRowSeparator(game.id == games.last?.id ? .hidden : .visible, edges: .bottom)
                .listRowSeparatorTint(.white.opacity(contrast == .increased ? 0.32 : 0.18))
                .listRowBackground(CirrusStyle.background)
            }
            if !filtering {
                VStack(alignment: .leading, spacing: CirrusStyle.Spacing.small) {
                    Text("Revision \(collection.manifest.revision)")
                        .font(.subheadline)
                        .foregroundStyle(CirrusStyle.secondaryText)
                    Button(role: .destructive) {
                        confirmingRemoval = true
                    } label: {
                        Text("Remove Collection")
                            .frame(minHeight: CirrusStyle.minimumTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.busy)
                }
                .libraryListRow(top: CirrusStyle.Spacing.medium)
            }
            if let message = model.libraryMessage {
                Text(message)
                    .foregroundStyle(CirrusStyle.primaryText)
                    .libraryListRow()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(CirrusStyle.background.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .tint(CirrusStyle.accent)
        .navigationTitle("Games")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(CirrusStyle.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            if collection.manifest.console_image != nil || collection.manifest.box_art != nil {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink("Artwork credits") { ArtworkCredits(manifest: collection.manifest) }
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search games")
        .confirmationDialog("Remove this collection and its offline music?", isPresented: $confirmingRemoval) {
            Button("Remove Collection", role: .destructive) { model.remove(collection) }
        } message: {
            Text(verbatim: name)
        }
    }
}

private struct LibraryTrackRow: View {
    @ObservedObject var model: PlayerModel
    let recordingID: Recording.ID
    let track: Int
    let generation: UUID?
    var position: SoundtrackPosition? = nil

    let title: String
    var subtitle: String? = nil
    let play: () -> Void

    private var transport: PlaybackState.Transport? {
        model.player.transport(recordingID: recordingID, track: track, generation: generation, position: position)
    }

    private var symbol: String {
        switch transport {
        case .playing: "speaker.wave.2"
        case .paused: "pause.circle"
        case .stopped, nil: "play"
        }
    }

    private var playLabel: String {
        switch transport {
        case .playing: "Show playback for \(title)"
        case .paused: "Resume \(title)"
        default: "Play \(title)"
        }
    }

    var body: some View {
        Button(action: play) {
            Label {
                LibraryTitle(title: title, subtitle: subtitle)
            } icon: {
                Image(systemName: symbol)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(playLabel)
        .accessibilityHint(subtitle ?? "")
        .accessibilityValue(transport?.rawValue ?? "")
        .disabled(model.busy)
    }
}

private struct RecordingView: View {
    @ObservedObject var model: PlayerModel
    let id: Recording.ID
    let showPlayback: () -> Void

    var body: some View {
        if let item = model.recordings.first(where: { $0.id == id }) {
            let metadata = item.metadata
            List {
                Section("Recording") {
                    LabeledContent("File", value: item.fileName)
                    LabeledContent("Format", value: metadata.format.rawValue)
                    if let ripper = metadata.ripper, !ripper.isEmpty { LabeledContent("Ripper", value: ripper) }
                    if !metadata.artist.isEmpty { LabeledContent("Artist", value: metadata.artist) }
                    if !metadata.copyright.isEmpty { LabeledContent("Copyright", value: metadata.copyright) }
                }
                if let message = model.player.message { Text(message) }
                if item.available {
                    Section("Tracks") {
                        ForEach(metadata.displayOrder, id: \.self) { track in
                            LibraryTrackRow(model: model, recordingID: item.id, track: track, generation: nil,
                                            title: metadata.trackName(track),
                                            subtitle: metadata.soundEffects?.contains(track) == true ? "Sound effect" : nil) {
                                model.chooseTrack(.imported(recording: item.id, track: track))
                                showPlayback()
                            }
                        }
                    }
                    .disabled(model.busy)
                } else {
                    Text("File missing. Import it again to restore playback.")
                }
            }
            .navigationTitle(item.title)
        } else {
            Text("Recording unavailable")
        }
    }
}

private struct PlaybackScrubber: View {
    let playback: PlaybackState
    let duration: Double
    let commit: (Double, UUID) -> Void
    @State private var draft: Double?

    var body: some View {
        Slider(value: Binding(get: { draft ?? min(playback.elapsed, duration) },
                              set: { draft = $0 }),
               in: 0...duration, onEditingChanged: { editing in
                   if !editing, let draft {
                       commit(draft, playback.playbackID)
                       self.draft = nil
                   }
               }) { Text("Playback position") }
            .accessibilityValue(Duration.seconds(Int(draft ?? playback.elapsed)).formatted(.time(pattern: .minuteSecond)))
            .accessibilityAdjustableAction { direction in
                let delta: Double
                switch direction {
                case .increment: delta = 5
                case .decrement: delta = -5
                @unknown default: return
                }
                commit(playback.elapsed + delta, playback.playbackID)
            }
            .disabled(playback.transport == .stopped)
    }
}

private struct NowPlayingView: View {
    @ObservedObject var model: PlayerModel

    private func evidence(_ native: [Int], _ package: Int?, _ index: Int) -> String {
        let embedded = native.indices.contains(index)
        guard let ms = embedded ? native[index] : package else { return "Unspecified" }
        let value = ms < 0 ? "Default" : "\(ms) ms"
        return value + (embedded ? " · embedded" : " · package")
    }

    var body: some View {
        let snapshot = model.player
        let playback = snapshot.playback
        List {
            if let recording = snapshot.recording {
                Section("Now Playing") {
                    Text(verbatim: recording.title)
                    if recording.collectionID == nil {
                        Picker("Track", selection: Binding(get: { playback.track }, set: model.select)) {
                            ForEach(recording.metadata.displayOrder, id: \.self) { track in
                                Text(recording.metadata.trackLabel(track) ?? "\(track + 1) of \(playback.count)").tag(track)
                            }
                        }
                    } else {
                        if let album = recording.packageAlbum { LabeledContent("Soundtrack", value: album) }
                        DisclosureGroup("Credits and source") {
                            if let composer = recording.packageComposer { LabeledContent("Composer", value: composer) }
                            if let author = recording.packageAuthor, !author.isEmpty { LabeledContent("Track author", value: author) }
                            if let credit = recording.packageAttribution, !credit.isEmpty { LabeledContent("Attribution", value: credit) }
                            let info = recording.metadata
                            if !info.artist.isEmpty { LabeledContent("Album artist", value: info.artist) }
                            if !info.title.isEmpty { LabeledContent("Embedded title", value: info.title) }
                            if !info.copyright.isEmpty { LabeledContent("Copyright", value: info.copyright) }
                            if let ripper = info.ripper, !ripper.isEmpty { LabeledContent("Ripper", value: ripper) }
                            if let file = recording.provenance {
                                LabeledContent("Source", value: file.source)
                                LabeledContent("Source region", value: file.source_region)
                                LabeledContent("Usage", value: file.rights)
                            }
                        }
                        if let nes = recording.metadata.packageNES, let track = recording.packageTrack {
                            DisclosureGroup("Track timing") {
                                LabeledContent("Body", value: evidence(nes.bodies, track.duration_ms, track.playerIndex))
                                LabeledContent("Fade", value: evidence(nes.fades, track.fade_ms, track.playerIndex))
                            }
                        }
                        LabeledContent("Subsong", value: String(playback.track + 1))
                    }
                    LabeledContent("Status", value: playback.transport.rawValue)
                        .contextMenu {
                            Button("Copy Playback Report") {
                                UIPasteboard.general.setItems(
                                    [[UTType.utf8PlainText.identifier: model.media.playbackReport()]],
                                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
                            }
                        }
                        .accessibilityIdentifier("playback-status")
                    if let duration = playback.duration {
                        if duration > 0 {
                            PlaybackScrubber(playback: playback, duration: duration, commit: model.seek)
                                .id(playback.playbackID)
                        }
                        LabeledContent("Elapsed / Total") {
                            Text("\(Duration.seconds(Int(playback.elapsed)).formatted(.time(pattern: .minuteSecond))) / \(Duration.seconds(Int(duration)).formatted(.time(pattern: .minuteSecond)))")
                                .monospacedDigit()
                        }
                    }
                    if playback.transport == .playing {
                        Button("Pause", action: model.pause)
                    } else {
                        Button("Play", action: model.play)
                    }
                    Button("Stop", action: model.stop).disabled(playback.transport == .stopped)
                    HStack {
                        Button(action: model.previous) {
                            Label("Previous Track", systemImage: "backward.end.fill").labelStyle(.iconOnly)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .disabled(model.busy || !snapshot.canGoBack)
                        Button(action: model.next) {
                            Label("Next Track", systemImage: "forward.end.fill").labelStyle(.iconOnly)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .disabled(model.busy || !snapshot.canAdvance)
                    }
                    .buttonStyle(.borderless)
                }
            }
            if let message = snapshot.message { Text(message) }
            Section("Listening Controls") {
                Toggle("Shuffle", isOn: Binding(get: { model.player.shuffle }, set: model.setShuffle))
                Picker("Repeat", selection: Binding(get: { model.player.repeatMode }, set: model.setRepeatMode)) {
                    ForEach(RepeatMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }
        }
        .navigationTitle("Playback")
    }
}
