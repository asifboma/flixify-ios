import Foundation
import Combine

/// What people are talking about, searching for and reading about right now, matched against the
/// titles that are actually on the servers. Port of lib/trending.js.
///   talk   : Bluesky trending topics
///   search : Google Trends daily searches (Bangladesh, India, US)
///   read   : Wikipedia most-viewed articles (last 3 days)
///   IMDb   : IMDb popularity rank
///   watch  : Netflix global Top 10 of the week
@MainActor
public final class Trending: ObservableObject {
    public static let shared = Trending()

    struct Cache: Codable { var at: Double; var items: [TrendItem] }
    @Published public private(set) var items: [TrendItem] = []
    @Published public private(set) var at: Double = 0
    @Published public private(set) var running = false
    static let ttl = 3 * 3_600_000.0

    private init() {
        if let c = Store.read(Cache.self, "trending.json") { items = c.items; at = c.at }
    }

    public func refresh(force: Bool = false) async {
        if running { return }
        if !force && Date.ms - at < Trending.ttl && !items.isEmpty { return }
        running = true
        let lib = Library.shared, meta = MetaStore.shared
        let visible = lib.visible
        let ids = Dictionary(visible.compactMap { it in meta.of(it).map { (it.u, $0.id) } }, uniquingKeysWith: { a, _ in a })
        let out = await Task.detached(priority: .utility) { await Trending.compute(visible, ids: ids) }.value
        if !out.isEmpty {
            items = out; at = Date.ms
            Store.write(Cache(at: at, items: items), "trending.json")
        }
        running = false
    }

    // MARK: sources
    struct Wiki { let q: String; let hinted: Bool; let hint: String; let year: Int; var views: Double }
    struct Search { let q: String; let movieish: Bool; let traffic: Double; let geo: String }
    struct Talk { let q: String; let desc: String; let posts: Int }
    struct Watch { let q: String; let rank: Int; let cat: String }

    nonisolated static let rxWikiSkip = Rx(#"^(Main Page|Special:|Wikipedia:|Portal:|File:|Help:|Deaths in|List of|\.)"#)
    nonisolated static let rxWikiHint = Rx(#"^(.*?)\s*\(((?:\d{4} )?(?:[a-z]+ )?(?:film|TV series|miniseries|web series|TV program|series|season \d+|anime|American TV series|Indian TV series))\)$"#, true)

    nonisolated static func wikipedia() async -> [Wiki] {
        var merged: [String: Wiki] = [:]
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy/MM/dd"
        fmt.timeZone = TimeZone(identifier: "UTC")
        for back in 1...3 {
            let d = fmt.string(from: Date(timeIntervalSinceNow: -Double(back) * 86400))
            guard let url = URL(string: "https://wikimedia.org/api/rest_v1/metrics/pageviews/top/en.wikipedia/all-access/\(d)"),
                  let j = try? await Net.json(url, headers: ["User-Agent": "FlixifyPersonal/2.0 (personal media app)"]) as? [String: Any],
                  let first = (j["items"] as? [[String: Any]])?.first, let arts = first["articles"] as? [[String: Any]] else { continue }
            for a in arts {
                guard let art = a["article"] as? String else { continue }
                let raw = art.replacingOccurrences(of: "_", with: " ")
                if rxWikiSkip.test(raw) { continue }
                let m = rxWikiHint.match(raw)
                let hint = m?[2] ?? ""
                let yr = Int(Rx(#"\d{4}"#).match(hint)?[0] ?? "") ?? 0
                let title = Rx(#"\s+season \d+$"#, true).replaceFirst(m?[1] ?? raw, "")
                let views = (a["views"] as? Double) ?? Double(a["views"] as? Int ?? 0)
                let k = Names.key(title) + "|\(yr)"
                if merged[k] != nil { merged[k]!.views += views } else { merged[k] = Wiki(q: title, hinted: m != nil, hint: hint, year: yr, views: views) }
            }
        }
        return Array(merged.values)
    }

    nonisolated static let rxSearchJunk = Rx(#"\b(full movie|movie|film|web series|tv series|series|trailer|teaser|release date|ott release|ott|box office collection|box office|collection|cast|review|download|songs?|episode \d+|season \d+|day \d+|hindi dubbed|imdb|netflix|prime video|hotstar|zee5|watch online|online|free|kab aayega)\b"#, true)
    nonisolated static let rxMovieish = Rx("movie|film|series|season|trailer|ott|box office|release|episode|netflix|prime|hotstar", true)

    nonisolated static func googleTrends() async -> [Search] {
        var out: [Search] = []
        for geo in ["BD", "IN", "US"] {
            guard let url = URL(string: "https://trends.google.com/trending/rss?geo=\(geo)"),
                  let xml = try? await Net.text(url, headers: ["User-Agent": Net.browserUA, "Accept-Language": "en"]) else { continue }
            for item in xml.components(separatedBy: "<item>").dropFirst() {
                let title = H5AI.decodeEntities(Rx("<title>([^<]*)</title>").match(item)?[1] ?? "")
                let traffic = Rx("<ht:approx_traffic>([^<]*)<").match(item)?[1] ?? "100+"
                let news = Rx("<ht:news_item_title>([^<]*)<").matches(item).compactMap { $0[1] }.joined(separator: " ")
                var n = Double(traffic.filter(\.isNumber)) ?? 100
                if traffic.uppercased().contains("K") { n *= 1000 } else if traffic.uppercased().contains("M") { n *= 1_000_000 }
                let movieish = rxMovieish.test(title + " " + news)
                var q = rxSearchJunk.replaceAll(title, " ")
                q = Rx(#"\b(19|20)\d\d\b"#).replaceAll(q, " ")
                q = Names.rxSpaces.replaceAll(q, " ").trimmed
                if !q.isEmpty { out.append(Search(q: q, movieish: movieish, traffic: max(n, 1), geo: geo)) }
            }
        }
        return out
    }

    nonisolated static func bluesky() async -> [Talk] {
        var out: [Talk] = []
        if let url = URL(string: "https://public.api.bsky.app/xrpc/app.bsky.unspecced.getTrends?limit=25"),
           let j = try? await Net.json(url) as? [String: Any] {
            for t in (j["trends"] as? [[String: Any]]) ?? [] {
                let name: String = (t["displayName"] as? String) ?? (t["topic"] as? String) ?? ""
                let d1: String = (t["description"] as? String) ?? ""
                let d2: String = (t["category"] as? String) ?? ""
                let posts: Int = (t["postCount"] as? Int) ?? 0
                out.append(Talk(q: name, desc: d1 + " " + d2, posts: posts))
            }
        }
        if let url = URL(string: "https://public.api.bsky.app/xrpc/app.bsky.unspecced.getTrendingTopics?limit=25"),
           let j = try? await Net.json(url) as? [String: Any] {
            for t in ((j["topics"] as? [[String: Any]]) ?? []) + ((j["suggested"] as? [[String: Any]]) ?? []) {
                out.append(Talk(q: (t["displayName"] as? String) ?? (t["topic"] as? String) ?? "", desc: (t["description"] as? String) ?? "", posts: 0))
            }
        }
        return out
    }

    nonisolated static func netflix() async -> [Watch] {
        guard let url = URL(string: "https://www.netflix.com/tudum/top10/data/all-weeks-global.tsv"),
              let tsv = try? await Net.text(url, headers: ["User-Agent": Net.browserUA]) else { return [] }
        let rows = tsv.trimmed.components(separatedBy: "\n").dropFirst().map { $0.components(separatedBy: "\t") }.filter { $0.count > 3 }
        let week = rows.map { $0[0] }.max() ?? ""
        return rows.filter { $0[0] == week }.map { Watch(q: $0[3], rank: Int($0[2]) ?? 10, cat: $0[1]) }
    }

    // MARK: matching
    nonisolated static func best(_ list: [Item]?, _ year: Int = 0) -> Item? {
        guard var l = list, !l.isEmpty else { return nil }
        if year > 0 { l = l.filter { abs($0.year - year) <= 1 }; if l.isEmpty { return nil } }
        return l.max { a, b in a.year != b.year ? a.year < b.year : a.t < b.t }
    }

    /// Library titles named inside free text (n-grams of the text).
    nonisolated static func findIn(_ text: String, _ keys: [String: [Item]]) -> [String] {
        let w = Names.norm(text).split(separator: " ").map(String.init)
        var found: [String] = []
        var n = min(7, w.count)
        while n >= 2 {
            var i = 0
            while i + n <= w.count {
                let g = Names.rxArticle.replaceFirst(w[i..<(i + n)].joined(separator: " "), "")
                if keys[g] != nil && g.count >= 6 { found.append(g) }
                i += 1
            }
            n -= 1
        }
        return found
    }

    nonisolated static let rxEntertainment = Rx("film|movie|series|show|season|episode|trailer|finale|premiere|entertainment|tv|anime|cast|actor|netflix|box office", true)
    nonisolated static let rxNetflixSuffix = Rx(#":\s*(season|limited series|part|volume).*$"#, true)

    nonisolated static func compute(_ items: [Item], ids: [String: String]) async -> [TrendItem] {
        var keys: [String: [Item]] = [:]
        for it in items where !it.k.isEmpty { keys[it.k, default: []].append(it) }
        let year = Calendar.current.component(.year, from: Date())
        async let wikiA = wikipedia()
        async let googA = googleTrends()
        async let bskyA = bluesky()
        async let nfA = netflix()
        let (wiki, goog, bsky, nf) = await (wikiA, googA, bskyA, nfA)

        var score: [String: (item: Item, s: Double, why: [String])] = [:]
        func add(_ it: Item?, _ pts: Double, _ why: String) {
            guard let it else { return }
            let dk = it.dkey
            var o = score[dk] ?? (it, 0, [])
            o.s += pts
            if !o.why.contains(why) { o.why.append(why) }
            score[dk] = o
        }
        // Wikipedia: people reading about it
        let maxViews = max(1, wiki.map(\.views).max() ?? 1)
        for w in wiki {
            let kind = Rx("film", true).test(w.q + " " + w.hint) ? "movie" : Rx("series|season|program|anime", true).test(w.hint) ? "series" : ""
            let pool = (keys[Names.key(w.q)] ?? []).filter { kind.isEmpty || $0.type == kind }
            guard let it = best(pool, w.year) else { continue }
            if !w.hinted && !(it.year >= year - 1) { continue } // un-hinted article names only count for new titles
            if w.hinted && w.year == 0 && it.type == "movie" && it.year < year - 3 { continue }
            add(it, 1.5 + 3 * (w.views / maxViews).squareRoot(), "Popular on Wikipedia")
        }
        // Google: people searching for it
        for g in goog {
            var it = best(keys[Names.key(g.q)])
            if it == nil && g.movieish, let f = findIn(g.q, keys).first { it = best(keys[f]) }
            guard let found = it else { continue }
            if !g.movieish && !(found.year >= year - 2) { continue }
            add(found, 2 + log10(g.traffic) / 2, "Searched on Google" + (g.geo == "BD" ? " in Bangladesh" : g.geo == "IN" ? " in India" : ""))
        }
        // Bluesky: people talking about it
        for b in bsky {
            if let f = findIn(b.q, keys).first, let it = best(keys[f]), it.year >= year - 2, rxEntertainment.test(b.q + " " + b.desc) {
                add(it, 2.2 + min(log10(Double(b.posts) + 1) / 2, 1.5), "Talked about on Bluesky")
            }
        }
        // Netflix Top 10: people watching it
        for n in nf {
            let kind = n.cat.lowercased().hasPrefix("films") ? "movie" : "series"
            guard let it = best((keys[Names.key(rxNetflixSuffix.replaceFirst(n.q, ""))] ?? []).filter { $0.type == kind }) else { continue }
            if kind == "movie" && it.year < year - 2 { continue } // an old film with the same name
            add(it, 1 + 2.5 * Double(11 - n.rank) / 10, "#\(n.rank) on Netflix this week")
        }
        // IMDb popularity for new uploads and everything matched so far
        var check: [Item] = score.values.map(\.item)
        var seen = Set(check.map(\.k))
        for it in items.filter({ $0.year >= year - 1 }).sorted(by: { $0.t > $1.t }) where check.count < 120 {
            if !seen.contains(it.k) { seen.insert(it.k); check.append(it) }
        }
        let ranks = await withTaskGroup(of: (Item, Int).self) { g -> [(Item, Int)] in
            var r: [(Item, Int)] = []
            var next = 0
            for _ in 0..<min(4, check.count) {
                let it = check[next]; next += 1
                g.addTask { (it, await MetaStore.rank(name: it.n, year: it.year, key: it.k, id: ids[it.u]).rank) }
            }
            while let x = await g.next() {
                r.append(x)
                if next < check.count {
                    let it = check[next]; next += 1
                    g.addTask { (it, await MetaStore.rank(name: it.n, year: it.year, key: it.k, id: ids[it.u]).rank) }
                }
            }
            return r
        }
        for (it, rank) in ranks where rank > 0 && rank <= 600 { add(it, 3.5 * (1 - Double(rank) / 700), "#\(rank) on IMDb popularity") }

        return score.values.map { TrendItem(u: $0.item.u, s: ($0.s * 100).rounded() / 100, why: $0.why) }
            .sorted { $0.s > $1.s }.prefix(40).map { $0 }
    }
}
