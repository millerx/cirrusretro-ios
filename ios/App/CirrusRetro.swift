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

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                List {
                    if model.importing {
                        HStack {
                            ProgressView("Importing…")
                            Spacer()
                            Button("Cancel") { model.cancelImport() }
                        }
                    }
                    if let message = model.libraryMessage { Text(message) }
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        librarySections
                    } else {
                        searchResults
                    }
                }
                .navigationDestination(for: LibraryRoute.self) { route in
                    LibraryDestination(model: model, route: route) { tab = 1 }
                }
                .navigationTitle("Library")
                .searchable(text: $query, prompt: "Search music")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button { choosing = true } label: { Label("Import from Files", systemImage: "plus") }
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
                .badge(model.player.upcoming.count)
                .tag(1)
        }
    }

    @ViewBuilder
    private var librarySections: some View {
        NavigationLink(value: LibraryRoute.favorites) {
            Label("Favorites", systemImage: "heart")
        }
        if !model.catalog.collections.isEmpty {
            Section("Collections") {
                ForEach(model.catalog.collections) { collection in
                    NavigationLink(value: LibraryRoute.collection(collection.id)) {
                        LibraryTitle(title: model.catalog.collectionDisplayName(for: collection.id),
                                     subtitle: "Revision \(collection.manifest.revision)")
                    }
                }
            }
        }
        if !model.recordings.isEmpty {
            NavigationLink("Individual Imports", value: LibraryRoute.imports)
        }
        if model.recordings.isEmpty && model.catalog.collections.isEmpty && !model.busy {
            Text("Import a cirruspack, NSF, NSFe, SPC or VGM file to start your library.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        let results = model.catalog.search(query)
        if results.isEmpty {
            Text("No matching music").foregroundStyle(.secondary)
        }
        ForEach(results) { result in
            LibrarySearchRow(model: model, result: result) { tab = 1 }
        }
    }
}

private struct LibrarySearchRow: View {
    @ObservedObject var model: PlayerModel
    let result: LibrarySearchResult
    let showPlayback: () -> Void

    var body: some View {
        switch result.id {
        case .route(let route):
            NavigationLink(value: route) {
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
    let showPlayback: () -> Void
    @State private var pendingRemoval: Recording?

    var body: some View {
        switch route {
        case .collection(let id):
            if let package = model.catalog.packages[id] {
                CollectionView(model: model, package: package)
            } else {
                ContentUnavailableView("Collection unavailable", systemImage: "music.note.list")
            }
        case .game(let id, let gameID):
            if let package = model.catalog.packages[id] {
                switch package.gameDestination(gameID) {
                case .tracks(let soundtrack):
                    trackList(soundtrack, in: package.collection)
                case .soundtracks(let game):
                    List(game.soundtracks) { soundtrack in
                        NavigationLink(value: LibraryRoute.soundtrack(collection: id, id: soundtrack.id)) {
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
                trackList(soundtrack, in: package.collection)
            } else {
                ContentUnavailableView("Soundtrack unavailable", systemImage: "music.note.list")
            }
        case .imports:
            individualImports
        case .favorites:
            FavoritesView(model: model, showPlayback: showPlayback)
        case .recording(let id):
            RecordingView(model: model, id: id, showPlayback: showPlayback)
        }
    }

    private func trackList(_ soundtrack: CollectionCatalog.Soundtrack, in collection: InstalledCollection) -> some View {
        let native = collection.manifest.schema_version == 2
        return List {
            if native {
                let music = soundtrack.music
                Section("Default music") {
                    Button("Play music") { model.playMusic(music, in: collection.id) }
                        .disabled(music.isEmpty || model.busy)
                    ForEach(music.indices, id: \.self) { position in
                        PackageTrackRow(model: model, collection: collection, track: music[position],
                                        showPlayback: showPlayback)
                    }
                }
            }
            Section(native ? "All native tracks" : soundtrack.gameTitle) {
                ForEach(soundtrack.manifest.tracks) { track in
                    PackageTrackRow(model: model, collection: collection, track: track, showPlayback: showPlayback)
                }
            }
        }
        .navigationTitle(soundtrack.manifest.title)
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

private struct PackageTrackRow: View {
    @ObservedObject var model: PlayerModel
    let collection: InstalledCollection
    let track: PackManifest.Track
    var subtitle: String? = nil
    let showPlayback: () -> Void

    var body: some View {
        LibraryTrackRow(model: model, identity: .package(collection: collection.id, track: track.id),
                        recordingID: collection.recordingID(for: track), track: track.playerIndex,
                        generation: collection.generation, title: track.title,
                        subtitle: subtitle, showPlayback: showPlayback)
    }
}

private struct FavoritesView: View {
    @ObservedObject var model: PlayerModel
    let showPlayback: () -> Void

    var body: some View {
        List {
            if model.favoriteIDs.isEmpty {
                ContentUnavailableView("No favorites", systemImage: "heart")
            }
            ForEach(model.favoriteIDs, id: \.self) { identity in
                if let (recording, track) = model.resolveTrack(identity) {
                    LibraryTrackRow(model: model, identity: identity, recordingID: recording.id,
                                    track: track, generation: recording.generation, title: recording.title,
                                    subtitle: recording.packageAlbum ?? recording.metadata.trackName(track), showPlayback: showPlayback)
                } else {
                    HStack {
                        LibraryTitle(title: "Track unavailable", subtitle: unavailableDetails(for: identity))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        FavoriteButton(model: model, identity: identity, title: "unavailable track")
                    }
                }
            }
        }
        .navigationTitle("Favorites")
    }

    private func unavailableDetails(for identity: TrackIdentity) -> String {
        switch identity {
        case .package(let collection, let track): "\(model.catalog.collectionDisplayName(for: collection)) · \(track)"
        case .imported(_, let track): "Individual Imports · Track \(track + 1)"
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

private struct CollectionView: View {
    @ObservedObject var model: PlayerModel
    let package: CollectionCatalog
    @State private var confirmingRemoval = false
    @State private var query = ""

    var body: some View {
        let collection = package.collection
        let name = model.catalog.collectionDisplayName(for: collection.id)
        let filtering = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let games = package.games(matching: query)
        return List {
            if !filtering {
                LabeledContent("Revision", value: String(collection.manifest.revision))
            }
            Section("Games") {
                ForEach(games) { game in
                    NavigationLink(value: LibraryRoute.game(collection: collection.id, id: game.id)) {
                        LibraryTitle(title: game.title, subtitle: game.release_region)
                    }
                }
            }
            if !filtering {
                Button("Remove Collection", role: .destructive) { confirmingRemoval = true }
                    .disabled(model.busy)
            }
            if let message = model.libraryMessage { Text(message) }
        }
        .overlay {
            if filtering && games.isEmpty {
                ContentUnavailableView("No matching games", systemImage: "magnifyingglass")
            }
        }
        .navigationTitle(name)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search games")
        .confirmationDialog("Remove this collection and its offline music?", isPresented: $confirmingRemoval) {
            Button("Remove Collection", role: .destructive) { model.remove(collection) }
        } message: {
            Text(verbatim: name)
        }
    }
}

private struct FavoriteButton: View {
    @ObservedObject var model: PlayerModel
    let identity: TrackIdentity
    let title: String

    var body: some View {
        let isFavorite = model.favoriteIDs.contains(identity)
        Button {
            model.toggleFavorite(identity)
        } label: {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(isFavorite ? "Remove \(title) from Favorites" : "Add \(title) to Favorites")
        .accessibilityValue(isFavorite ? "Favorited" : "")
    }
}

private struct LibraryTrackRow: View {
    @ObservedObject var model: PlayerModel
    let identity: TrackIdentity
    let recordingID: Recording.ID
    let track: Int
    let generation: UUID?

    let title: String
    var subtitle: String? = nil
    let showPlayback: () -> Void

    private var transport: PlaybackState.Transport? {
        model.player.transport(recordingID: recordingID, track: track, generation: generation)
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
        HStack {
            Button {
                model.chooseTrack(identity, enqueue: false)
                showPlayback()
            } label: {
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

            Button {
                model.chooseTrack(identity, enqueue: true)
            } label: {
                Image(systemName: "text.badge.plus")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Add \(title) to queue")
            .accessibilityHint(subtitle ?? "")

            FavoriteButton(model: model, identity: identity, title: title)
        }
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
                            LibraryTrackRow(model: model, identity: .imported(recording: item.id, track: track),
                                            recordingID: item.id, track: track, generation: nil,
                                            title: metadata.trackName(track),
                                            subtitle: metadata.soundEffects?.contains(track) == true ? "Sound effect" : nil,
                                            showPlayback: showPlayback)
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
                    HStack {
                        Text(verbatim: recording.title)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        FavoriteButton(model: model, identity: TrackIdentity(recording: recording, track: playback.track),
                                       title: recording.collectionID == nil
                                       ? "\(recording.title), track \(playback.track + 1)" : recording.title)
                            .disabled(model.busy)
                    }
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
            Section("Up Next") {
                if snapshot.canAdvance {
                    Button("Play Next", action: model.next).disabled(model.busy)
                }
                if snapshot.canGoBack {
                    Button("Play Previous", action: model.previous).disabled(model.busy)
                }
                if snapshot.upcoming.isEmpty {
                    Text("Queue is empty").foregroundStyle(.secondary)
                } else {
                    ForEach(snapshot.upcoming) { item in
                        LibraryTitle(title: item.recording.title,
                                     subtitle: item.recording.packageAlbum ?? item.recording.metadata.trackName(item.track))
                        .swipeActions {
                            Button("Remove", role: .destructive) { model.dequeue(item.id) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Playback")
    }
}
