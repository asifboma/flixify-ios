import Foundation
import Combine

/// IMDb data for a title (shared by every copy of it).
public struct Meta: Codable, Sendable {
    public var id: String
    public var r: Double?      // rating
    public var v: Int?        // votes
    public var g: [String]?   // genres
    public var rt: Int?       // runtime minutes
    public var img: String?   // IMDb poster
    public var full: Bool?    // genres/rating fetched
}

/// Plot, cast and artwork for one title, from Cinemeta (keyed by IMDb id).
public struct TitleInfo: Codable, Sendable {
    public struct Video: Codable, Sendable { public let season: Int; public let episode: Int; public let name: String; public let thumb: String?; public let overview: String? }
    public var plot: String = ""
    public var cast: [String] = []
    public var director: [String] = []
    public var genres: [String] = []
    public var rating: String?
    public var runtime: String?
    public var background: String?
    public var logo: String?
    public var poster: String?
    public var videos: [Video] = []

    public func video(season: Int, episode: Int) -> Video? { videos.first { $0.season == season && $0.episode == episode } }
}

@MainActor
public final class MetaStore: ObservableObject {
    public static let shared = MetaStore()

    @Published public private(set) var version = 0
    public private(set) var meta: [String: Meta] = [:]     // by Item.mkey
    private var miss: [String: Double] = [:]
    private var info: [String: TitleInfo] = [:]             // by IMDb id
    private var queue: [Item] = []
    private var queued = Set<String>()
    private var inFlight: [String: Task<Meta?, Never>] = [:]
    private var running = false
    private var dirty = false
    private var bumpPending = false
    let limiter = Limiter(4)

    struct Saved: Codable { var meta: [String: Meta]; var miss: [String: Double] }

    public func load(seed: URL?) async {
        let seedURL = seed
        let saved: Saved? = await Task.detached(priority: .userInitiated) {
            if let s = Store.read(Saved.self, "meta.json") { return s }
            if let s = seedURL, let gz = try? Data(contentsOf: s), let d = Gzip.decompress(gz),
               let m = try? JSONDecoder().decode([String: Meta].self, from: d) { return Saved(meta: m, miss: [:]) }
            return nil
        }.value
        if let saved { meta = saved.meta; miss = saved.miss }
        info = Store.read([String: TitleInfo].self, "details.json") ?? [:]
        version += 1
    }

    public func of(_ it: Item) -> Meta? { meta[it.mkey] }
    public var matched: Int { meta.count }

    private func bump() {
        guard !bumpPending else { return }
        bumpPending = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self else { return }
            self.bumpPending = false
            self.version += 1
            if self.dirty { self.dirty = false; Store.write(Saved(meta: self.meta, miss: self.miss), "meta.json") }
        }
    }

    // MARK: matching queue
    /// Background matching for titles without IMDb data (newest uploads first).
    public func enqueueMissing(_ items: [Item], priority: [Item] = []) {
        let week = 7 * 86_400_000.0
        let need = (priority + items.sorted { $0.t > $1.t }).filter { it in
            meta[it.mkey] == nil && !queued.contains(it.mkey) && (miss[it.mkey].map { Date.ms - $0 > week } ?? true)
        }
        for it in need where !queued.contains(it.mkey) { queued.insert(it.mkey); queue.append(it) }
        // titles that are matched but have no genres yet (new matches)
        for it in priority + items.prefix(400) { if let m = meta[it.mkey], m.full != true, m.g == nil, !queued.contains("full:" + it.mkey) { queued.insert("full:" + it.mkey); queue.append(it) } }
        pump()
    }

    /// Match one title now (cards on screen, the title page).
    @discardableResult
    public func match(_ it: Item) async -> Meta? {
        if let m = meta[it.mkey] { return m }
        if let miss = miss[it.mkey], Date.ms - miss < 86_400_000 { return nil }
        if let t = inFlight[it.mkey] { return await t.value }
        let name = it.n, year = it.year, type = it.type, k = it.k
        let t = Task<Meta?, Never> { [limiter] in
            await limiter.acquire()
            let r = await MetaStore.suggest(name: name, year: year, type: type, key: k)
            await limiter.release()
            return r.map { Meta(id: $0.id, r: nil, v: nil, g: nil, rt: nil, img: $0.img, full: nil) }
        }
        inFlight[it.mkey] = t
        let m = await t.value
        inFlight[it.mkey] = nil
        if let m { meta[it.mkey] = m } else { miss[it.mkey] = Date.ms }
        dirty = true; bump()
        return m
    }

    private func pump() {
        guard !running else { return }
        running = true
        Task {
            while !queue.isEmpty {
                let batch = Array(queue.prefix(4))
                queue.removeFirst(batch.count)
                await withTaskGroup(of: Void.self) { g in
                    for it in batch { g.addTask { await self.process(it) } }
                }
            }
            running = false
        }
    }

    private func process(_ it: Item) async {
        if meta[it.mkey] == nil { await match(it) }
        // genres + rating for recommendations, once per title
        guard var m = meta[it.mkey], m.full != true else { return }
        if let i = await detail(id: m.id, series: it.isSeries) {
            if !i.genres.isEmpty { m.g = i.genres }
            if let r = i.rating.flatMap(Double.init) { m.r = r }
            if let rt = i.runtime.flatMap({ Int(Rx(#"\d+"#).match($0)?[0] ?? "") }) { m.rt = rt }
        }
        m.full = true
        meta[it.mkey] = m
        dirty = true; bump()
    }

    // MARK: IMDb suggestion service
    struct Sugg: Decodable {
        struct D: Decodable { let id: String?; let l: String?; let y: Int?; let qid: String?; let rank: Int?; let i: Img? }
        struct Img: Decodable { let imageUrl: String? }
        let d: [D]?
    }

    nonisolated static let movieTypes: Set<String> = ["movie", "tvMovie", "video", "short", "tvSpecial", "tvShort"]
    nonisolated static let seriesTypes: Set<String> = ["tvSeries", "tvMiniSeries", "tvSpecial", "tvShort", "tvMovie", "podcastSeries"]

    nonisolated static func imageURL(_ s: String?) -> String? {
        guard let s, let r = s.range(of: "._V1_") else { return s }
        return String(s[..<r.lowerBound]) + "._V1_QL75_UX380_.jpg"
    }

    nonisolated static func suggestURL(_ query: String) -> URL? {
        let q = query.lowercased()
        let first = q.first(where: { $0.isASCII && ($0.isLetter || $0.isNumber) }).map(String.init) ?? "x"
        return URL(string: "https://v3.sg.media-imdb.com/suggestion/\(first)/\(Net.component(q)).json")
    }

    nonisolated static func suggest(name: String, year: Int, type: String, key: String) async -> (id: String, img: String?, rank: Int?)? {
        guard let url = suggestURL(name + (year > 0 ? " \(year)" : "")),
              let d = try? await Net.data(url), let s = try? JSONDecoder().decode(Sugg.self, from: d) else { return nil }
        let okTypes = type == "series" ? seriesTypes : movieTypes
        let cands = (s.d ?? []).filter { ($0.id ?? "").hasPrefix("tt") }
        let hit = cands.first { c in
            guard let l = c.l, Names.key(l) == key else { return false }
            if let q = c.qid, !okTypes.contains(q) && !(type == "series" && q == "movie") { return false }
            if year > 0, let y = c.y, abs(y - year) > 1 { return false }
            return true
        }
        guard let h = hit, let id = h.id else { return nil }
        return (id, imageURL(h.i?.imageUrl), h.rank)
    }

    /// IMDb popularity rank (for trending).
    nonisolated static func rank(name: String, year: Int, key: String, id: String?) async -> (rank: Int, img: String?) {
        guard let url = suggestURL(name + (year > 0 ? " \(year)" : "")),
              let d = try? await Net.data(url), let s = try? JSONDecoder().decode(Sugg.self, from: d) else { return (0, nil) }
        let hit = (s.d ?? []).first { c in
            if let id { return c.id == id }
            guard let l = c.l else { return false }
            return Names.key(l) == key && (year == 0 || abs((c.y ?? 0) - year) <= 1)
        }
        return (hit?.rank ?? 0, imageURL(hit?.i?.imageUrl))
    }

    // MARK: Cinemeta
    public func detail(id: String, series: Bool) async -> TitleInfo? {
        if let i = info[id] { return i }
        guard let url = URL(string: "https://v3-cinemeta.strem.io/meta/\(series ? "series" : "movie")/\(id).json") else { return nil }
        var j = try? await Net.json(url) as? [String: Any]
        if (j?["meta"] as? [String: Any]) == nil, let alt = URL(string: "https://v3-cinemeta.strem.io/meta/\(series ? "movie" : "series")/\(id).json") {
            j = try? await Net.json(alt) as? [String: Any]
        }
        guard let m = j?["meta"] as? [String: Any] else { return nil }
        func strs(_ k: String) -> [String] { (m[k] as? [String]) ?? (m[k] as? String).map { [$0] } ?? [] }
        var i = TitleInfo()
        i.plot = (m["description"] as? String) ?? ""
        i.cast = Array(strs("cast").prefix(8))
        i.director = strs("director")
        i.genres = strs("genres").isEmpty ? strs("genre") : strs("genres")
        i.rating = (m["imdbRating"] as? String) ?? (m["imdbRating"] as? Double).map { String($0) }
        i.runtime = m["runtime"] as? String
        i.background = m["background"] as? String
        i.logo = m["logo"] as? String
        i.poster = m["poster"] as? String
        if let vids = m["videos"] as? [[String: Any]] {
            i.videos = vids.compactMap { v in
                guard let s = (v["season"] as? Int) ?? (v["season"] as? Double).map({ Int($0) }),
                      let e = (v["episode"] as? Int) ?? (v["number"] as? Int) ?? (v["episode"] as? Double).map({ Int($0) }) else { return nil }
                return TitleInfo.Video(season: s, episode: e, name: (v["name"] as? String) ?? (v["title"] as? String) ?? "",
                                       thumb: v["thumbnail"] as? String, overview: (v["overview"] as? String) ?? (v["description"] as? String))
            }
        }
        info[id] = i
        if info.count > 400 { info.removeAll() }
        Store.write(info, "details.json")
        return i
    }

    public func cachedDetail(_ id: String) -> TitleInfo? { info[id] }

    // MARK: artwork
    public static func posterURL(id: String) -> URL? { URL(string: "https://images.metahub.space/poster/medium/\(id)/img") }
    public static func backgroundURL(id: String) -> URL? { URL(string: "https://images.metahub.space/background/medium/\(id)/img") }
    public static func logoURL(id: String) -> URL? { URL(string: "https://images.metahub.space/logo/medium/\(id)/img") }
}
