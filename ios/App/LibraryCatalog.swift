import Foundation

enum LibraryRoute: Hashable {
    case collection(String)
    case game(collection: String, id: String)
    case soundtrack(collection: String, id: String)
    case imports
    case recording(Recording.ID)
}

struct CollectionCatalog {
    enum GameDestination {
        case soundtracks(PackManifest.Game)
        case tracks(Soundtrack)
    }

    struct Soundtrack {
        let manifest: PackManifest.Soundtrack
        let gameID, gameTitle: String
        let music: [PackManifest.Track]

        func tracks(in section: SoundtrackSection) -> [PackManifest.Track] {
            section == .music ? music : manifest.tracks
        }
    }

    struct Track {
        let manifest: PackManifest.Track
        let soundtrack: Soundtrack
    }

    let collection: InstalledCollection
    let covers: [String: CoverRequest]
    let games: [String: PackManifest.Game]
    let soundtracks: [String: Soundtrack]
    let tracks: [String: Track]
    let inventory: [String: PackManifest.File]
    private let gameTitles: [String]

    init(_ collection: InstalledCollection) {
        self.collection = collection
        gameTitles = collection.manifest.games.map { LibrarySearchResult.gameKey($0.title) }
        inventory = Dictionary(collection.manifest.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var games: [String: PackManifest.Game] = [:]
        var soundtracks: [String: Soundtrack] = [:]
        var tracks: [String: Track] = [:]
        for game in collection.manifest.games {
            games[game.id] = game
            for manifest in game.soundtracks {
                let music = collection.manifest.usesNativeCatalog ? manifest.listeningOrder(metadata: collection.metadata) : []
                let soundtrack = Soundtrack(manifest: manifest, gameID: game.id, gameTitle: game.title, music: music)
                soundtracks[manifest.id] = soundtrack
                for track in manifest.tracks {
                    tracks[track.id] = Track(manifest: track, soundtrack: soundtrack)
                }
            }
        }
        covers = CoverRequest.catalog(for: collection)
        self.games = games
        self.soundtracks = soundtracks
        self.tracks = tracks
    }

    // A game leading to a disc picker is not a track-list opening.
    func trackRequest(for route: LibraryRoute) -> CoverRequest? {
        switch route {
        case .game(let id, let gameID) where id == collection.id:
            guard case .tracks = gameDestination(gameID) else { return nil }
            return covers[gameID]
        case .soundtrack(let id, let disc) where id == collection.id:
            guard let soundtrack = soundtracks[disc] else { return nil }
            return covers[soundtrack.gameID]
        default: return nil
        }
    }

    func games(matching query: String) -> [PackManifest.Game] {
        let all = collection.manifest.games
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return all }
        let needle = LibrarySearchResult.gameKey(query)
        guard !needle.isEmpty else { return [] }
        return zip(all, gameTitles).compactMap { game, title in
            title.contains(needle) ? game : nil
        }
    }

    func gameDestination(_ id: String) -> GameDestination? {
        guard let game = games[id] else { return nil }
        if game.soundtracks.count == 1, let soundtrack = soundtracks[game.soundtracks[0].id] {
            return .tracks(soundtrack)
        }
        return .soundtracks(game)
    }
}

struct LibrarySearchResult: Identifiable {
    enum Target: Hashable {
        case route(LibraryRoute)
        case track(collection: String, id: String)
    }

    let id: Target
    let title: String
    let context: String
    fileprivate let searchable: String

    fileprivate init(_ id: Target, title: String, context: String, keywords: [String] = []) {
        self.id = id
        self.title = title
        self.context = context
        searchable = Self.fold(([title] + keywords).joined(separator: "\n"))
    }

    fileprivate static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    fileprivate static func gameKey(_ text: String) -> String {
        // Treat apostrophes inside words as optional and other punctuation as separators.
        fold(text).filter { $0 != "'" && $0 != "’" }
            .split { $0.isWhitespace || $0.isPunctuation }
            .joined(separator: " ")
    }
}

struct LibraryCatalog {
    let collections: [InstalledCollection]
    let packages: [String: CollectionCatalog]
    private let collectionDisplayNames: [String: String]
    private let recordingsByID: [Recording.ID: Recording]
    private let entries: [LibrarySearchResult]

    init(collections: [InstalledCollection] = [], recordings: [Recording] = []) {
        self.collections = collections
        recordingsByID = Dictionary(uniqueKeysWithValues: recordings.map { ($0.id, $0) })
        packages = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, CollectionCatalog($0)) })
        let baseNames = collections.map { collection in
            switch collection.manifest.console {
            case "nes": "Nintendo Entertainment System"
            case "snes": "Super Nintendo Entertainment System"
            case "genesis": "Sega Genesis"
            default: collection.id
            }
        }
        let nameCounts = Dictionary(baseNames.map { ($0, 1) }, uniquingKeysWith: +)
        let names = Dictionary(uniqueKeysWithValues: zip(collections, baseNames).map { collection, name in
            (collection.id, nameCounts[name, default: 0] > 1 ? "\(name) · \(collection.id)" : name)
        })
        collectionDisplayNames = names
        var entries: [LibrarySearchResult] = []
        for collection in collections {
            let id = collection.id
            let name = names[id, default: id]
            entries.append(.init(.route(.collection(id)), title: name,
                                 context: "Collection · r\(collection.manifest.revision)", keywords: [id]))
            for game in collection.manifest.games {
                entries.append(.init(.route(.game(collection: id, id: game.id)), title: game.title, context: name))
                for soundtrack in game.soundtracks {
                    entries.append(.init(.route(.soundtrack(collection: id, id: soundtrack.id)),
                                         title: soundtrack.title, context: "\(name) › \(game.title)"))
                    let context = "\(name) › \(game.title) › \(soundtrack.title)"
                    for track in soundtrack.tracks {
                        entries.append(.init(.track(collection: id, id: track.id), title: track.title,
                                             context: context))
                    }
                }
            }
        }
        for item in recordings {
            entries.append(.init(.route(.recording(item.id)), title: item.title, context: "Individual Imports",
                                 keywords: [item.metadata.artist, item.metadata.copyright,
                                            item.fileName, item.metadata.format.rawValue]))
        }
        self.entries = entries
    }

    func collectionDisplayName(for id: String) -> String {
        collectionDisplayNames[id, default: id]
    }

    func playbackSequence(at selection: SoundtrackPosition, collections: CollectionStore) -> PlaybackSequence? {
        let section = selection.section
        guard let package = packages[section.collection],
              let soundtrack = package.soundtracks[section.soundtrack] else { return nil }
        let entries = soundtrack.tracks(in: section.section).map { track -> PlaybackTrack? in
            guard let item = collections.recording(track, in: package.collection, inventory: package.inventory,
                                                   album: soundtrack.manifest.title,
                                                   attribution: soundtrack.manifest.attribution) else { return nil }
            return PlaybackTrack(recording: item, track: track.playerIndex)
        }
        return PlaybackSequence(entries, startingAt: selection.index, section: section)
    }

    func nativePosition(collection: String, track id: String) -> SoundtrackPosition? {
        guard let track = packages[collection]?.tracks[id],
              let index = track.soundtrack.manifest.tracks.firstIndex(where: { $0.id == id }) else { return nil }
        return SoundtrackPosition(section: SoundtrackSectionID(collection: collection,
                                                              soundtrack: track.soundtrack.manifest.id,
                                                              section: .everything),
                                  index: index)
    }

    func resolveTrack(_ id: TrackIdentity, collections: CollectionStore) -> (recording: Recording, track: Int)? {
        switch id {
        case .package(let collection, let trackID):
            guard let package = packages[collection], let track = package.tracks[trackID],
                  let item = collections.recording(track.manifest, in: package.collection,
                                                   inventory: package.inventory,
                                                   album: track.soundtrack.manifest.title,
                                                   attribution: track.soundtrack.manifest.attribution) else { return nil }
            return (item, track.manifest.playerIndex)
        case .imported(let id, let track):
            guard let item = recordingsByID[id], item.available,
                  (0..<item.metadata.trackCount).contains(track) else { return nil }
            return (item, track)
        }
    }

    func search(_ query: String) -> [LibrarySearchResult] {
        let needle = LibrarySearchResult.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return [] }
        return entries.filter { $0.searchable.contains(needle) }
    }
}
