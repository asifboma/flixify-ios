import Foundation

public struct Category: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let type: String   // "movie" | "series"
    public let lang: String
    public let url: String
}

public enum Catalog {
    public static let cats: [Category] = [
        Category(id: "hindi", name: "Hindi Movies", type: "movie", lang: "Hindi", url: "http://172.16.50.14/DHAKA-FLIX-14/Hindi%20Movies/"),
        Category(id: "english", name: "English Movies", type: "movie", lang: "English", url: "http://172.16.50.7/DHAKA-FLIX-7/English%20Movies/"),
        Category(id: "english1080", name: "English Movies 1080p", type: "movie", lang: "English", url: "http://172.16.50.14/DHAKA-FLIX-14/English%20Movies%20%281080p%29/"),
        Category(id: "imdb250", name: "IMDb Top 250", type: "movie", lang: "English", url: "http://172.16.50.14/DHAKA-FLIX-14/IMDb%20Top-250%20Movies/"),
        Category(id: "hindidub", name: "South Hindi Dubbed", type: "movie", lang: "South Indian", url: "http://172.16.50.14/DHAKA-FLIX-14/SOUTH%20INDIAN%20MOVIES/Hindi%20Dubbed/"),
        Category(id: "south", name: "South Indian Movies", type: "movie", lang: "South Indian", url: "http://172.16.50.14/DHAKA-FLIX-14/SOUTH%20INDIAN%20MOVIES/South%20Movies/"),
        Category(id: "bangla", name: "Kolkata Bangla Movies", type: "movie", lang: "Bangla", url: "http://172.16.50.7/DHAKA-FLIX-7/Kolkata%20Bangla%20Movies/"),
        Category(id: "foreign", name: "Foreign Language Movies", type: "movie", lang: "Foreign", url: "http://172.16.50.7/DHAKA-FLIX-7/Foreign%20Language%20Movies/"),
        Category(id: "animation", name: "Animation Movies", type: "movie", lang: "Animation", url: "http://172.16.50.14/DHAKA-FLIX-14/Animation%20Movies/"),
        Category(id: "animation1080", name: "Animation Movies 1080p", type: "movie", lang: "Animation", url: "http://172.16.50.14/DHAKA-FLIX-14/Animation%20Movies%20%281080p%29/"),
        Category(id: "3d", name: "3D Movies", type: "movie", lang: "English", url: "http://172.16.50.7/DHAKA-FLIX-7/3D%20Movies/"),
        Category(id: "series", name: "TV & Web Series", type: "series", lang: "English", url: "http://172.16.50.12/DHAKA-FLIX-12/TV-WEB-Series/"),
        Category(id: "korean", name: "Korean Series", type: "series", lang: "Korean", url: "http://172.16.50.14/DHAKA-FLIX-14/KOREAN%20TV%20%26%20WEB%20Series/"),
        Category(id: "cartoon", name: "Anime & Cartoon Series", type: "series", lang: "Anime", url: "http://172.16.50.10/DHAKA-FLIX-10/Anime%20%26%20Cartoon%20TV%20Series/"),
        Category(id: "docs", name: "Documentary", type: "series", lang: "Documentary", url: "http://172.16.50.10/DHAKA-FLIX-10/Documentary/"),
        Category(id: "wwe", name: "WWE & AEW", type: "series", lang: "Sports", url: "http://172.16.50.10/DHAKA-FLIX-10/WWE%20%26%20AEW%20Wrestling/"),
        Category(id: "shows", name: "Awards & TV Shows", type: "series", lang: "Shows", url: "http://172.16.50.10/DHAKA-FLIX-10/Awards%20%26%20TV%20Shows/"),
    ]
    public static let byId: [String: Category] = Dictionary(uniqueKeysWithValues: cats.map { ($0.id, $0) })
}

/// One title (a movie or a series folder) on the servers.
public final class Item: Codable, Identifiable, Hashable, @unchecked Sendable {
    public let u: String          // folder URL
    public var n: String          // clean title
    public var y: String          // year
    public var q: String          // quality
    public var c: String          // category id
    public var g: String          // top-level group folder
    public var t: Double          // upload time (ms since 1970)
    public var a: Double?         // first seen by this app (ms)
    public var k: String          // matching key
    public var tg: [String]       // tags: 4K, Dual Audio, Cam...
    public var dup: String? = nil // a better copy of the same movie exists (its url)

    enum CodingKeys: String, CodingKey { case u, n, y, q, c, g, t, a, k, tg }

    public init(u: String, n: String, y: String, q: String, c: String, g: String, t: Double, a: Double? = nil) {
        self.u = u; self.n = n; self.y = y; self.q = q; self.c = c; self.g = g; self.t = t; self.a = a
        self.k = Names.key(n); self.tg = []
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        u = try c.decode(String.self, forKey: .u)
        n = try c.decodeIfPresent(String.self, forKey: .n) ?? ""
        y = try c.decodeIfPresent(String.self, forKey: .y) ?? ""
        q = try c.decodeIfPresent(String.self, forKey: .q) ?? ""
        self.c = try c.decodeIfPresent(String.self, forKey: .c) ?? ""
        g = try c.decodeIfPresent(String.self, forKey: .g) ?? ""
        t = try c.decodeIfPresent(Double.self, forKey: .t) ?? 0
        a = try c.decodeIfPresent(Double.self, forKey: .a)
        k = try c.decodeIfPresent(String.self, forKey: .k) ?? Names.key(n)
        tg = try c.decodeIfPresent([String].self, forKey: .tg) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(u, forKey: .u); try c.encode(n, forKey: .n); try c.encode(y, forKey: .y); try c.encode(q, forKey: .q)
        try c.encode(self.c, forKey: .c); try c.encode(g, forKey: .g); try c.encode(t, forKey: .t)
        try c.encodeIfPresent(a, forKey: .a); try c.encode(k, forKey: .k); try c.encode(tg, forKey: .tg)
    }

    public var id: String { u }
    public var year: Int { Int(y) ?? 0 }
    public var cat: Category? { Catalog.byId[c] }
    public var type: String { cat?.type ?? "movie" }
    public var isSeries: Bool { type == "series" }
    /// same title regardless of copy
    public var dkey: String { k + "|" + y }
    /// key for IMDb data (shared by every copy of a title)
    public var mkey: String { k + "|" + y + "|" + type }
    public var isCam: Bool { tg.contains("Cam") }
    public var is4K: Bool { tg.contains("4K") || q.uppercased() == "4K" || q == "2160p" }

    public static func == (a: Item, b: Item) -> Bool { a.u == b.u }
    public func hash(into h: inout Hasher) { h.combine(u) }
}

public struct SubFile: Hashable, Codable, Sendable {
    public let u: String
    public let label: String
}

public struct Episode: Identifiable, Hashable, Sendable {
    public let u: String
    public let s: Int?
    public let e: Int
    public let e2: Int?
    public let title: String
    public let size: String
    public let subs: [SubFile]
    public var label: String = ""
    public var code: String = ""
    public var season: Int = 0
    public var id: String { u }
}

public struct Season: Identifiable, Hashable, Sendable {
    public var id: Int
    public let n: Int
    public var label: String
    public let sub: String
    public let folder: String
    public var episodes: [Episode]
    /// "Season 2" or "Season 2 · Part 1"
    public var title: String {
        if sub.isEmpty { return label }
        return label + " · " + sub
    }
}

public struct Version: Identifiable, Hashable, Sendable {
    public let u: String
    public let label: String
    public let size: String
    public let subs: [SubFile]
    public var id: String { u }
}

public struct TitleDetails: Sendable {
    public enum Kind: Sendable { case movie, series }
    public let kind: Kind
    public let name: String
    public let versions: [Version]
    public let seasons: [Season]
    public let poster: String

    public var episodeCount: Int { seasons.reduce(0) { $0 + $1.episodes.count } }
    public var allEpisodes: [Episode] { seasons.flatMap { $0.episodes } }
}
