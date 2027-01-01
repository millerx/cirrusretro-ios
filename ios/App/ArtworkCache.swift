import Foundation
import CoreGraphics

// Confined to ArtworkService. A single atomic binary plist binds validators
// to a digest-checked re-encoded thumbnail. No original response bodies.
final class ArtworkCache {
    struct Value {
        let image: CGImage
        let policy: ArtworkPolicy?
    }
    private struct Stored: Codable {
        let key: String
        let policy: ArtworkPolicy
        let thumbnail: Data
        let digest: String
    }
    private struct Usage {
        var last: Date
        let cost: Int
        var deadline: Date?
    }
    private let root: URL
    private let now: @Sendable () -> Date
    private let files = FileManager.default
    private let diskLimit, memoryLimit: Int
    private var disk = [String: Usage]()
    private var memory = [String: Value]()
    private var usage = [String: Usage]()
    private var loaded = false
    private var serial = 0.0

    init(root: URL, diskLimit: Int = 128 << 20, memoryLimit: Int = 32 << 20,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
        self.root = root
        self.diskLimit = diskLimit
        self.memoryLimit = memoryLimit
    }

    private func url(_ key: String) -> URL { root.appendingPathComponent(key) }

    // Recover deadlines on launch without decoding pixels or retaining
    // thumbnail data. Old Libretro records have no hard deletion deadline.
    private struct Metadata: Decodable { let policy: ArtworkPolicy }

    private func load() throws {
        guard !loaded else { return }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        var dir = root, protection = URLResourceValues()
        protection.isExcludedFromBackup = true
        try dir.setResourceValues(protection)
        let keys: Set<URLResourceKey> = [.fileAllocatedSizeKey,.fileSizeKey,.contentModificationDateKey,.isRegularFileKey]
        for file in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) {
            let name = file.lastPathComponent
            guard name.utf8.count == 64, name.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let size = values.fileSize, size <= 5 << 20 else {
                try? files.removeItem(at: file)
                continue
            }
            let policy = autoreleasepool { () -> ArtworkPolicy? in
                guard let bytes = try? MusicImport.read(file, limit: 5 << 20) else { return nil }
                return try? PropertyListDecoder().decode(Metadata.self, from: bytes).policy
            }
            guard let policy, !policy.expired(now()) else {
                try? files.removeItem(at: file)
                continue
            }
            disk[name] = Usage(last: values.contentModificationDate ?? .distantPast,
                               cost: max(size, values.fileAllocatedSize ?? 0), deadline: policy.discardAfter)
        }
        loaded = true
        trimDisk()
    }

    @discardableResult
    func purgeExpired() -> Date? {
        let date = now()
        var next: Date?
        for entries in [disk, usage] {
            for (key, entry) in entries {
                guard let deadline = entry.deadline else { continue }
                if date >= deadline { remove(key) }
                else { next = min(next ?? deadline, deadline) }
            }
        }
        return next
    }

    private func trimDisk() {
        var total = disk.values.reduce(0) { $0 + $1.cost }
        guard total > diskLimit else { return }
        for (key, entry) in disk.sorted(by: { $0.value.last < $1.value.last }) {
            remove(key)
            total -= entry.cost
            if total <= diskLimit { break }
        }
    }

    private func remember(_ key: String, _ value: Value) {
        serial += 1
        let cost = value.image.bytesPerRow * value.image.height
        usage[key] = Usage(last: Date(timeIntervalSinceReferenceDate: serial), cost: cost, deadline: value.policy?.discardAfter)
        memory[key] = value
        var total = usage.values.reduce(0) { $0 + $1.cost }
        while total > memoryLimit, let oldest = usage.min(by: { $0.value.last < $1.value.last }) {
            total -= oldest.value.cost
            usage[oldest.key] = nil
            memory[oldest.key] = nil
        }
    }

    func lookup(_ key: String) -> Value? {
        try? load()
        if let deadline = disk[key]?.deadline ?? usage[key]?.deadline, now() >= deadline {
            remove(key)
            return nil
        }
        if disk[key] != nil {
            let date = Date()
            disk[key]?.last = date
            try? files.setAttributes([.modificationDate: date], ofItemAtPath: url(key).path)
        }
        if let hit = memory[key] {
            remember(key, hit)
            return hit
        }
        guard disk[key] != nil else { return nil }
        do {
            let data = try MusicImport.read(url(key), limit: 5 << 20)
            let saved = try PropertyListDecoder().decode(Stored.self, from: data)
            guard saved.key == key, saved.policy.storable, !saved.policy.expired(now()), Recording.contentID(saved.thumbnail) == saved.digest else {
                throw ArtworkFailure.invalid
            }
            let result = Value(image: try ArtworkImage.decode(saved.thumbnail, kind: .cached), policy: saved.policy)
            remember(key, result)
            return result
        } catch {
            remove(key)
            return nil
        }
    }

    func save(_ key: String, image: CGImage, policy: ArtworkPolicy? = nil) {
        if let policy {
            guard policy.storable, !policy.expired(now()) else { remove(key); return }
            do {
                try load()
                let png = try ArtworkImage.encode(image)
                let saved = Stored(key: key, policy: policy, thumbnail: png, digest: Recording.contentID(png))
                let bytes = try PropertyListEncoder().encode(saved)
                let file = url(key)
                try bytes.write(to: file, options: .atomic)
                let size = try file.resourceValues(forKeys: [.fileAllocatedSizeKey]).fileAllocatedSize ?? 0
                disk[key] = Usage(last: Date(), cost: max(bytes.count, size), deadline: policy.discardAfter)
                trimDisk()
            } catch {
                // Never let an older disk policy outlive a replacement.
                remove(key)
            }
        }
        remember(key, Value(image: image, policy: policy))
    }

    func remove(_ key: String) {
        if disk.removeValue(forKey: key) != nil { try? files.removeItem(at: url(key)) }
        memory[key] = nil
        usage[key] = nil
    }

    func retain(_ allowed: Set<String>) {
        try? load()
        for key in Set(disk.keys).union(memory.keys).subtracting(allowed) { remove(key) }
    }

    func clear() -> Bool {
        memory.removeAll()
        usage.removeAll()
        disk.removeAll()
        loaded = false
        do {
            try files.removeItem(at: root)
            return true
        } catch CocoaError.fileNoSuchFile { return true }
        catch { return false }
    }
}
