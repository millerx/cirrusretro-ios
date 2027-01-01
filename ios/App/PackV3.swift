import Foundation

extension PackManifest {
    struct ConsoleImage: Codable, Equatable {
        struct Credit: Codable, Equatable {
            let title, author, source, license, changes: String
            let license_url: String?

            var valid: Bool {
                let shareAlike = "https://creativecommons.org/licenses/by-sa/3.0/"
                let zero = "https://creativecommons.org/publicdomain/zero/1.0/"
                return [title, author, source, license, changes].allSatisfy(PackManifest.label)
                    && (license_url == nil || license_url == shareAlike || license_url == zero)
                    && (license != "CC BY-SA 3.0" || license_url == shareAlike)
            }
        }
        let path, media_type, sha256: String
        let credit: Credit
    }

    struct BoxArt: Codable, Equatable {
        struct Index: Codable, Equatable {
            let as_of, sha256: String

            var valid: Bool {
                guard as_of.matchesASCII(#"[0-9]{4}-[0-9]{2}-[0-9]{2}"#),
                      sha256.matchesASCII("[0-9a-f]{64}") else { return false }
                let parts = as_of.split(separator: "-").compactMap { Int($0) }
                let year = parts[0], month = parts[1], day = parts[2]
                let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
                let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
                return year > 0 && (1...12).contains(month) && (1...lengths[month-1]).contains(day)
            }
        }
        let base_url, provider, rights, access: String
        let index: Index?

        func accepts(_ name: String, console: String) -> Bool {
            guard [provider, rights].allSatisfy(PackManifest.label) else { return false }
            if access == "on-demand" || access == "track-open" { return CoverRequest(self, name: name, console: console) != nil }
            guard index == nil, name.matchesASCII(#"[A-Za-z0-9][A-Za-z0-9_-]{0,119}\.(jpg|png)"#) else { return false }
            return (access == "offline-only" && console == "nes" && base_url == "https://fi.zophar.net/soundcovers/nintendo-nes-nsf/")
                || (access == "test-only" && base_url == "https://art.example.invalid/covers/")
        }
    }

    func validateArtwork(_ archive: StoredArchive) throws {
        let covers = games.compactMap(\.cover)
        guard let console, covers.isEmpty == (box_art == nil),
              covers.allSatisfy({ box_art?.accepts($0, console: console) == true }) else {
            throw PlayerFailure("Invalid game artwork reference or provenance")
        }
        if let image = console_image {
            let jpeg = image.media_type == "image/jpeg"
            guard image.credit.valid, jpeg || image.media_type == "image/png",
                  image.path == (jpeg ? "artwork/console.jpg" : "artwork/console.png"),
                  let bytes = archive[image.path], Recording.contentID(bytes) == image.sha256 else {
                throw PlayerFailure("Invalid console artwork, credit or checksum")
            }
            _ = try ArtworkImage.decode(bytes, kind: jpeg ? .jpeg : .png)
        }
    }

    func request(for game: Game) -> CoverRequest? {
        guard schema_version == 3, let box_art, let console, let name = game.cover else { return nil }
        return CoverRequest(box_art, name: name, console: console)
    }
}

private extension String {
    func matchesASCII(_ expression: String) -> Bool {
        utf8.allSatisfy { $0 < 128 } && range(of: "\\A" + expression + "\\z", options: .regularExpression) != nil
    }
}

// Closed, app-owned profiles. Package text may select a known provider only
// after the access mode, console, literal base and provenance also match.
enum CoverProvider: String {
    case libretro = "Libretro Thumbnails"
    case zophar = "Zophar's Domain"

    struct Policy {
        let host: String
        let format: Format
        let cacheNamespace: String
        let retriesTransientFailure: Bool
    }

    // Keep remote decoders separate from the larger console image limits.
    enum Format: String {
        case png = "image/png"
        case jpeg = "image/jpeg"

        var decoder: ArtworkImage.Kind {
            switch self {
            case .png: return .cover
            case .jpeg: return .remoteJPEG
            }
        }
    }

    var policy: Policy {
        switch self {
        case .zophar:
            return Policy(host: "fi.zophar.net", format: .jpeg,
                          cacheNamespace: "private-us-nes-track-open-v1", retriesTransientFailure: false)
        case .libretro:
            return Policy(host: "thumbnails.libretro.com", format: .png,
                          cacheNamespace: "private-us-v1", retriesTransientFailure: true)
        }
    }
}

// The only value accepted by the live transport. No URL resolution, DNS or
// credential handling takes place while validating the package.
struct CoverRequest: Hashable {
    private static let libretroDirectories = [
        "nes": "Nintendo%20-%20Nintendo%20Entertainment%20System",
        "snes": "Nintendo%20-%20Super%20Nintendo%20Entertainment%20System",
        "genesis": "Sega%20-%20Mega%20Drive%20-%20Genesis"
    ]
    let provider: CoverProvider
    let path: String
    let key: String
    let synthetic: Bool
    let ownerGeneration: UUID?

    // Only the bound manifest may supply both an assignment and its grant.
    static func catalog(for collection: InstalledCollection) -> [String: Self] {
        let manifest = collection.manifest
        guard manifest.schema_version == 3, let art = manifest.box_art, let console = manifest.console else { return [:] }
        let owner = collection.verifiedOwnerMapping ? collection.generation : nil
        var result = [String: Self]()
        for game in manifest.games {
            if let name = game.cover {
                result[game.id] = Self(art, name: name, console: console, verified: owner)
            }
        }
        return result
    }

    init?(_ art: PackManifest.BoxArt, name: String, console: String) {
        self.init(art, name: name, console: console, verified: nil)
    }

    private init?(_ art: PackManifest.BoxArt, name: String, console: String, verified: UUID?) {
        guard let provider = CoverProvider(rawValue: art.provider), PackManifest.label(art.rights) else { return nil }
        self.provider = provider
        let policy = provider.policy
        let origin = "https://" + policy.host
        switch provider {
        case .zophar:
            let prefix = "/soundcovers/nintendo-nes-nsf/"
            guard console == "nes", art.access == "track-open", art.index == nil,
                  art.provider.utf8.elementsEqual(provider.rawValue.utf8),
                  art.base_url.utf8.elementsEqual((origin + prefix).utf8),
                  name.matchesASCII(#"nes_[A-Za-z0-9][A-Za-z0-9_-]{0,115}\.jpg"#) else { return nil }
            path = prefix + name
            synthetic = name == "nes_cirrus_synthetic_study.jpg"
            ownerGeneration = verified
        case .libretro:
            ownerGeneration = nil
            guard let directory = Self.libretroDirectories[console], art.access == "on-demand",
                  let index = art.index, index.valid,
                  name.matchesASCII(#"[A-Za-z0-9'!(][A-Za-z0-9 _.,!'+()$~-]{0,250}\.png"#) else { return nil }
            let prefix = "/\(directory)/Named_Boxarts/"
            guard art.base_url.utf8.elementsEqual((origin + prefix).utf8) else { return nil }
            var segment = ""
            for byte in name.utf8 {
                switch byte {
                case 65...90, 97...122, 48...57, 45, 46, 95, 126: segment.unicodeScalars.append(UnicodeScalar(byte))
                default: segment += String(format: "%%%02X", byte)
                }
            }
            path = prefix + segment
            synthetic = index.sha256 == "d6a6a84822501a26ea92111fd75259575022870c03ee6b079301158fa14029a9"
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = policy.host
        components.percentEncodedPath = path
        let canonical = origin + path
        guard components.url?.absoluteString == canonical else { return nil }
        key = Recording.contentID(Data((policy.cacheNamespace + "\n" + canonical).utf8))
    }
}
