import Foundation

public enum RowLink: Hashable, Sendable {
    case browse(cat: String, genre: String?)
    case list
}

public struct ContinueInfo: Hashable, Sendable {
    public let file: String
    public let code: String
    public let label: String
    public let pct: Double
    public let pos: Double
    public let next: Bool
}

public struct Row: Identifiable, Sendable {
    public let id: String
    public let title: String
    public var items: [Item]
    public var cw: [ContinueInfo]? = nil
    public var top10 = false
    public var why: [[String]]? = nil
    public var link: RowLink? = nil
    public var badge: String? = nil
}

public struct TrendItem: Codable, Sendable { public let u: String; public let s: Double; public let why: [String] }

/// Everything the recommender looks at, as plain values so it can run off the main thread.
public struct RecsContext: @unchecked Sendable {
    public var items: [Item]
    public var byU: [String: Item]
    public var meta: [String: Meta]
    public var trending: [TrendItem]
    public var newEps: [(u: String, n: Int)]
    public var user: UserData
    public var recentUploads: Set<String> = []

    public init(items: [Item], byU: [String: Item], meta: [String: Meta], trending: [TrendItem], newEps: [(u: String, n: Int)], user: UserData) {
        self.items = items; self.byU = byU; self.meta = meta; self.trending = trending; self.newEps = newEps; self.user = user
    }
    func m(_ it: Item) -> Meta? { meta[it.mkey] }
}

/// Port of lib/recs.js: a taste profile from what you watched (category, language, genre and decade,
/// fading with a 30-day half-life) scores every title; rows are built from those scores.
public enum Recs {
    static let day = 86_400_000.0

    static func langKey(_ cat: Category?) -> String {
        guard let cat else { return "|" }
        return cat.lang + "|" + cat.type
    }

    struct Profile {
        var cat: [String: Double] = [:], lang: [String: Double] = [:], genre: [String: Double] = [:], dec: [Int: Double] = [:]
        var n = 0.0
        var mx: (cat: Double, lang: Double, genre: Double, dec: Double) = (1, 1, 1, 1)
    }

    static func profile(_ ctx: RecsContext) -> Profile {
        var p = Profile()
        let now = Date.ms
        for h in ctx.user.hist {
            guard let it = ctx.byU[h.u] else { continue }
            let w = pow(0.5, (now - h.ts) / (30 * day)) * (1 + Double(min(h.n, 6)) * 0.25)
            let cat = it.cat
            p.cat[it.c, default: 0] += w
            p.lang[langKey(cat), default: 0] += w
            for g in ctx.m(it)?.g ?? [] { p.genre[g, default: 0] += w }
            let dec = it.year / 10 * 10
            if dec > 0 { p.dec[dec, default: 0] += w }
            p.n += w
        }
        func mx<K>(_ d: [K: Double]) -> Double { max(1e-9, d.values.max() ?? 0) }
        p.mx = (mx(p.cat), mx(p.lang), mx(p.genre), mx(p.dec))
        return p
    }

    static func quality(_ it: Item, _ m: Meta?) -> Double {
        var s = 0.0
        if let m, let r = m.r { s += (r - 6.2) * 0.45 + min(log10(Double(m.v ?? 0) + 1), 6) * 0.08 }
        if it.isCam { s -= 1.5 }
        return s
    }

    static func score(_ it: Item, _ p: Profile, _ ctx: RecsContext, now: Double) -> Double {
        let m = ctx.m(it)
        let cat = it.cat
        var s = 0.0
        s += 1.6 * (p.cat[it.c] ?? 0) / p.mx.cat
        s += 1.4 * (p.lang[langKey(cat)] ?? 0) / p.mx.lang
        if let g = m?.g, !g.isEmpty { s += 2.6 * g.reduce(0) { $0 + (p.genre[$1] ?? 0) } / p.mx.genre / Double(g.count).squareRoot() }
        s += 0.5 * (p.dec[it.year / 10 * 10] ?? 0) / p.mx.dec
        let age = (now - it.t) / day
        if age < 30 { s += 0.9 * (1 - age / 30) }
        return s + quality(it, m)
    }

    static func similarity(_ a: Item, _ b: Item, _ ctx: RecsContext) -> Double {
        let ma = ctx.m(a), mb = ctx.m(b)
        var s = 0.0
        if a.cat?.lang == b.cat?.lang { s += 1.2 }
        if a.type == b.type { s += 0.6 }
        let ga = Set(ma?.g ?? []), gb = mb?.g ?? []
        if !ga.isEmpty && !gb.isEmpty { s += 3 * Double(gb.filter { ga.contains($0) }.count) / (Double(ga.count * gb.count)).squareRoot() }
        if a.year > 0 && b.year > 0 { s += max(0, 1 - Double(abs(a.year - b.year)) / 15) * 0.6 }
        return s + quality(b, mb) * 0.6
    }

    static func topN(_ list: [Item], _ n: Int, exclude: Set<String> = [], _ score: (Item) -> Double) -> [Item] {
        var seen = exclude
        var out: [Item] = []
        for (it, _) in list.map({ ($0, score($0)) }).sorted(by: { $0.1 > $1.1 }) {
            if seen.contains(it.dkey) { continue }
            seen.insert(it.dkey)
            out.append(it)
            if out.count >= n { break }
        }
        return out
    }

    static func continueRow(_ ctx: RecsContext) -> [(Item, ContinueInfo)] {
        var byTitle: [String: (file: String, p: Prog)] = [:]
        for (file, p) in ctx.user.prog { if let o = byTitle[p.t], o.p.ts >= p.ts { continue }; byTitle[p.t] = (file, p) }
        var out: [(Item, ContinueInfo)] = []
        for x in byTitle.values.sorted(by: { $0.p.ts > $1.p.ts }) {
            guard let it = ctx.byU[x.p.t] else { continue }
            let p = x.p
            if p.done {
                guard let n = p.next else { continue }
                out.append((it, ContinueInfo(file: n.u, code: n.code, label: n.label, pct: 0, pos: 0, next: true)))
            } else if p.pos > 20 {
                out.append((it, ContinueInfo(file: x.file, code: p.code, label: p.label, pct: p.dur > 0 ? p.pos / p.dur : 0, pos: p.pos, next: false)))
            }
            if out.count >= 20 { break }
        }
        return out
    }

    public static func home(_ ctx: RecsContext) -> (rows: [Row], hero: Item?) {
        let p = profile(ctx)
        let now = Date.ms
        let items = ctx.items
        let watched = Set(ctx.user.hist.compactMap { ctx.byU[$0.u]?.dkey })
        var rows: [Row] = []

        let cw = continueRow(ctx)
        if !cw.isEmpty { rows.append(Row(id: "continue", title: "Continue Watching", items: cw.map { $0.0 }, cw: cw.map { $0.1 })) }

        let trend = ctx.trending.compactMap { t in ctx.byU[t.u].map { (it: $0, why: t.why) } }
        if !trend.isEmpty { rows.append(Row(id: "top10", title: "Top 10 Trending Today", items: trend.prefix(10).map { $0.it }, top10: true, why: trend.prefix(10).map { $0.why })) }

        let newEps = ctx.newEps.compactMap { ctx.byU[$0.u] }
        if !newEps.isEmpty { rows.append(Row(id: "newep", title: "New Episodes", items: newEps, badge: "New Episodes")) }

        let fresh = items.filter { now - $0.t < 21 * day }
        if p.n > 0 {
            rows.append(Row(id: "picks", title: "Top Picks for You",
                            items: topN(items.filter { $0.year >= 1990 || (ctx.m($0)?.v ?? 0) > 50000 }, 30, exclude: watched) { score($0, p, ctx, now: now) }))
            if !fresh.isEmpty { rows.append(Row(id: "freshyou", title: "New Uploads For You", items: topN(fresh, 30, exclude: watched) { score($0, p, ctx, now: now) })) }
            // "Because you watched" for the two most recent distinct titles
            var used = Set<String>()
            for src in ctx.user.hist.compactMap({ ctx.byU[$0.u] }).prefix(4) {
                if used.count >= 2 || used.contains(src.k) { continue }
                used.insert(src.k)
                let pool = items.filter { $0.k != src.k && ctx.m($0)?.g != nil }
                let list = topN(pool, 24, exclude: watched) { similarity(src, $0, ctx) }
                if list.count >= 6 { rows.append(Row(id: "because-" + src.k, title: "Because You Watched " + src.n, items: list)) }
            }
        } else if !fresh.isEmpty {
            rows.append(Row(id: "freshyou", title: "Fresh Uploads", items: topN(fresh, 30) { quality($0, ctx.m($0)) + (now - $0.t < 7 * day ? 1 : 0) }))
        }
        if trend.count > 10 { rows.append(Row(id: "trending", title: "Trending Now", items: trend.dropFirst(10).prefix(30).map { $0.it }, why: trend.dropFirst(10).prefix(30).map { $0.why })) }
        rows.append(Row(id: "latest", title: "Recently Added", items: topN(items, 40) { $0.t }))

        // favourite genres
        for g in p.genre.sorted(by: { $0.value > $1.value }).prefix(2).map { $0.key } {
            let pool = items.filter { ctx.m($0)?.g?.contains(g) == true }
            rows.append(Row(id: "genre-" + g, title: g + " You Might Like", items: topN(pool, 30, exclude: watched) { score($0, p, ctx, now: now) + Double.random(in: 0..<0.6) },
                            link: .browse(cat: "all", genre: g)))
        }
        let acclaimed = items.filter { (ctx.m($0)?.r ?? 0) >= 8 && (ctx.m($0)?.v ?? 0) >= 50000 }
        if !acclaimed.isEmpty { rows.append(Row(id: "acclaimed", title: "Critically Acclaimed", items: topN(acclaimed.shuffled(), 30, exclude: watched) { _ in 0 })) }
        let list = ctx.user.list.compactMap { ctx.byU[$0] }
        if !list.isEmpty { rows.append(Row(id: "mylist", title: "My List", items: list, link: .list)) }

        // categories, ordered by how much you watch them
        for c in Catalog.cats.sorted(by: { (p.cat[$0.id] ?? 0) > (p.cat[$1.id] ?? 0) }) {
            let l = items.filter { $0.c == c.id }
            if !l.isEmpty { rows.append(Row(id: "cat-" + c.id, title: c.name, items: topN(l, 30) { $0.t }, link: .browse(cat: c.id, genre: nil))) }
        }
        // hero: a trending title with IMDb artwork, else a fresh pick
        let heroPool = (trend.prefix(8).map { $0.it } + (rows.first { $0.id == "freshyou" }?.items.prefix(5) ?? [])).filter { ctx.m($0) != nil }
        let hero = heroPool.isEmpty ? rows.first { $0.id == "latest" }?.items.first : heroPool[Int.random(in: 0..<min(heroPool.count, 5))]
        return (rows, hero)
    }

    public static func similar(_ it: Item, _ ctx: RecsContext, n: Int = 18) -> [Item] {
        topN(ctx.items.filter { $0.k != it.k }, n, exclude: [it.dkey]) { similarity(it, $0, ctx) }
    }

    /// Search like the PC app: exact > prefix > all words > squashed text, then popularity.
    public static func search(_ q: String, items: [Item], meta: [String: Meta], limit: Int = 200) -> [Item] {
        let k = Names.norm(q)
        guard !k.isEmpty else { return [] }
        let terms = k.split(separator: " ").map(String.init)
        let k2 = Names.rxArticle.replaceFirst(k, "")
        let compact = k.replacingOccurrences(of: " ", with: "")
        var scored: [(Item, Double)] = []
        for it in items {
            let n = it.k
            var s: Double
            if n == k2 { s = 100 } else if n.hasPrefix(k2) { s = 60 } else if terms.allSatisfy({ n.contains($0) }) { s = 30 }
            else if compact.count >= 4 && n.replacingOccurrences(of: " ", with: "").contains(compact) { s = 25 } else { continue }
            if let m = meta[it.mkey] { s += min(log10(Double(m.v ?? 0) + 1), 6) }
            s += it.t / 1e13
            scored.append((it, s))
        }
        var seen = Set<String>()
        var out: [Item] = []
        for (it, _) in scored.sorted(by: { $0.1 > $1.1 }) {
            let dk = it.dkey + "|" + it.c
            if seen.contains(dk) { continue }
            seen.insert(dk); out.append(it)
            if out.count >= limit { break }
        }
        return out
    }
}
