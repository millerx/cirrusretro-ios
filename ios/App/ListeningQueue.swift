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

enum TrackIdentity: Codable, Hashable {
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

    var favorites: [TrackIdentity] {
        get {
            guard let data = defaults.data(forKey: "listening.favorites"),
                  let ids = try? JSONDecoder().decode([TrackIdentity].self, from: data) else { return [] }
            var seen = Set<TrackIdentity>()
            return ids.filter { seen.insert($0).inserted }
        }
        nonmutating set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: "listening.favorites")
            }
        }
    }
}

struct QueuedTrack: Identifiable {
    var id = UUID()
    let recording: Recording
    let track: Int

    var identity: TrackIdentity { TrackIdentity(recording: recording, track: track) }
}

struct ListeningQueue {
    private let randomIndex: (Range<Int>) -> Int
    private(set) var isShuffled = false
    private(set) var cycle: [QueuedTrack] = []
    private var pending: [QueuedTrack] = []
    private var shuffled: [QueuedTrack] = []
    private var played = Set<TrackIdentity>()

    init(randomIndex: @escaping (Range<Int>) -> Int = { Int.random(in: $0) }) {
        self.randomIndex = randomIndex
    }

    var upcoming: [QueuedTrack] {
        guard isShuffled else { return pending }
        // Explicit duplicates remain queued, but each distinct track gets a turn
        // before its next copy. The canonical pending order is independent.
        var rounds: [[QueuedTrack]] = []
        var nextRound: [TrackIdentity: Int] = [:]
        for entry in shuffled {
            let identity = entry.identity
            let round = nextRound[identity] ?? (played.contains(identity) ? 1 : 0)
            while rounds.count <= round { rounds.append([]) }
            rounds[round].append(entry)
            nextRound[identity] = round + 1
        }
        return rounds.flatMap { $0 }
    }

    // Prepare both orders on the library worker, before replacing the live
    // queue. Playback adopts the shuffle preference current at handoff.
    struct Authored {
        let first: QueuedTrack
        let cycle, pending, shuffled: [QueuedTrack]

        init?(_ entries: [QueuedTrack]) {
            guard let first = entries.first else { return nil }
            self.first = first
            cycle = entries
            pending = Array(entries.dropFirst())
            shuffled = pending.shuffled()
        }
    }

    mutating func replace(with authored: Authored) {
        cycle = authored.cycle
        pending = authored.pending
        shuffled = isShuffled ? authored.shuffled : []
        played = [authored.first.identity]
    }

    mutating func rebind(_ transform: (QueuedTrack) -> QueuedTrack?) {
        cycle = cycle.compactMap(transform)
        pending = pending.compactMap(transform)
        shuffled = shuffled.compactMap(transform)
        played.formIntersection(cycle.map(\.identity))
    }

    mutating func setShuffle(_ enabled: Bool) {
        guard isShuffled != enabled else { return }
        isShuffled = enabled
        shuffled = enabled ? permutation(of: pending) : []
    }

    private func permutation(of entries: [QueuedTrack]) -> [QueuedTrack] {
        var result = entries
        for end in result.indices.dropFirst().reversed() {
            result.swapAt(end, randomIndex(0..<(end + 1)))
        }
        return result
    }

    mutating func append(_ entry: QueuedTrack) {
        cycle.append(entry)
        pending.append(entry)
        if isShuffled {
            shuffled.insert(entry, at: randomIndex(0..<(shuffled.count + 1)))
        }
    }

    mutating func begin(with selection: QueuedTrack) {
        cycle = [selection] + pending
        played = [selection.identity]
    }

    mutating func register(_ selection: QueuedTrack) {
        if !cycle.contains(where: { $0.id == selection.id }) {
            cycle.insert(selection, at: 0)
        }
        played.insert(selection.identity)
    }

    mutating func takeNext() -> QueuedTrack? {
        let next = isShuffled ? shuffled.first { !played.contains($0.identity) } ?? shuffled.first : pending.first
        guard let entry = next else { return nil }
        removePending { $0.id == entry.id }
        return entry
    }

    mutating func didPlay(_ entry: QueuedTrack) {
        if isShuffled && played.contains(entry.identity) { played.removeAll() }
        played.insert(entry.identity)
    }

    mutating func restart(after selection: QueuedTrack?) {
        pending = cycle
        played.removeAll()
        guard isShuffled else { return }
        shuffled = permutation(of: pending)
        if let selection, shuffled.first?.identity == selection.identity,
           let other = shuffled.firstIndex(where: { $0.identity != selection.identity }) {
            shuffled.swapAt(0, other)
        }
    }

    mutating func goBack(from current: QueuedTrack?, to previous: QueuedTrack) {
        removePending { $0.id == current?.id || $0.id == previous.id }
        if let current {
            if !cycle.contains(where: { $0.id == current.id }) { cycle.insert(current, at: 0) }
            if isShuffled {
                let successors = Set(cycle.drop(while: { $0.id != current.id }).dropFirst().map(\.id))
                let index = pending.firstIndex { successors.contains($0.id) } ?? pending.endIndex
                pending.insert(current, at: index)
                shuffled.insert(current, at: 0)
            } else {
                pending.insert(current, at: 0)
            }
        }
        register(previous)
        if let current { played.remove(current.identity) }
    }

    mutating func removeUpcoming(_ id: QueuedTrack.ID) {
        guard pending.contains(where: { $0.id == id }) else { return }
        remove { $0.id == id }
    }

    mutating func remove(where predicate: (QueuedTrack) -> Bool) {
        cycle.removeAll(where: predicate)
        removePending(where: predicate)
    }

    private mutating func removePending(where predicate: (QueuedTrack) -> Bool) {
        pending.removeAll(where: predicate)
        shuffled.removeAll(where: predicate)
    }
}
