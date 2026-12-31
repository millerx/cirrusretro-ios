import Foundation

enum RepeatMode: String, CaseIterable {
    case off, all, one

    var title: String {
        switch self {
        case .off: "Off"
        case .all: "All"
        case .one: "One"
        }
    }
}

enum TrackIdentity: Hashable {
    case package(collection: String, track: String)
    case imported(recording: Recording.ID, track: Int)

    init(recording: Recording, track: Int) {
        if let collection = recording.collectionID, let trackID = recording.packageTrackID {
            self = .package(collection: collection, track: trackID)
        } else {
            self = .imported(recording: recording.id, track: track)
        }
    }
}

struct ListeningPreferences {
    let defaults: UserDefaults

    var shuffle: Bool {
        get { defaults.bool(forKey: "listening.shuffle") }
        nonmutating set { defaults.set(newValue, forKey: "listening.shuffle") }
    }

    var repeatMode: RepeatMode {
        get { defaults.string(forKey: "listening.repeat").flatMap(RepeatMode.init(rawValue:)) ?? .off }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "listening.repeat") }
    }
}

enum SoundtrackSection: String, CaseIterable {
    case music = "Music"
    case everything = "Everything"
}

struct SoundtrackSectionID: Equatable {
    let collection: String
    let soundtrack: String
    let section: SoundtrackSection
}

struct SoundtrackPosition: Equatable {
    let section: SoundtrackSectionID
    let index: Int
}

struct PlaybackTrack {
    let recording: Recording
    let track: Int

    var identity: TrackIdentity { TrackIdentity(recording: recording, track: track) }
}

struct PlaybackSequence {
    enum Direction: Int {
        case next = 1
        case previous = -1
    }

    let section: SoundtrackSectionID?
    private(set) var sourceGeneration: UUID?
    // Keep authored indices stable when a collection revision removes entries.
    private var entries: [PlaybackTrack?]
    private var order: [Int]
    private var cursor: Int
    var count: Int { order.count }
    var position: Int { order[cursor] }
    var current: PlaybackTrack { entries[position]! }

    init?(_ entries: [PlaybackTrack?], startingAt position: Int, section: SoundtrackSectionID? = nil) {
        self.section = section
        self.entries = entries
        order = entries.indices.filter { entries[$0] != nil }
        guard let cursor = order.firstIndex(of: position) else { return nil }
        self.cursor = cursor
        sourceGeneration = entries[position]?.recording.generation
    }

    func canMove(_ direction: Direction, wrapping: Bool) -> Bool {
        wrapping || order.indices.contains(cursor + direction.rawValue)
    }

    mutating func move(_ direction: Direction, wrapping: Bool) -> Bool {
        guard canMove(direction, wrapping: wrapping) else { return false }
        cursor = (cursor + direction.rawValue + count) % count
        return true
    }

    mutating func setShuffle(_ enabled: Bool, randomIndex: (Range<Int>) -> Int) {
        let selected = position
        let authored = entries.indices.filter { entries[$0] != nil }
        if enabled {
            var shuffled = authored.filter { $0 != selected }
            for end in shuffled.indices.dropFirst().reversed() {
                shuffled.swapAt(end, randomIndex(0..<(end + 1)))
            }
            // Give each native track a turn before playing its next authored
            // occurrence. Every playlist position still plays once per cycle.
            var nextRound = [current.identity: 1]
            var rounds: [[Int]] = [[selected]]
            for index in shuffled {
                let identity = entries[index]!.identity
                let round = nextRound[identity, default: 0]
                if round == rounds.count { rounds.append([]) }
                rounds[round].append(index)
                nextRound[identity] = round + 1
            }
            for round in rounds.indices.dropFirst() {
                let prior = entries[rounds[round - 1].last!]!.identity
                if let different = rounds[round].firstIndex(where: { entries[$0]!.identity != prior }) {
                    rounds[round].swapAt(0, different)
                }
            }
            order = rounds.flatMap { $0 }
            cursor = 0
        } else {
            order = authored
            cursor = order.firstIndex(of: selected)!
        }
    }

    // Only carry a row highlight into a new generation when every original
    // occurrence, including repetitions, still has the same position.
    mutating func confirmOrder(_ tracks: [PackManifest.Track]) {
        if tracks.count == entries.count && zip(tracks, entries).allSatisfy({ $0.id == $1?.recording.packageTrackID }) {
            sourceGeneration = current.recording.generation
        }
    }

    // Returns false when the selected track is gone and playback must stop.
    mutating func rebind(_ transform: (PlaybackTrack) -> PlaybackTrack?) -> Bool {
        let selected = position
        let rebound = entries.map { $0.flatMap(transform) }
        guard rebound[selected] != nil else { return false }
        entries = rebound
        order.removeAll { entries[$0] == nil }
        cursor = order.firstIndex(of: selected)!
        return true
    }
}
