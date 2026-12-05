import Foundation
import Combine

struct IndexFile: Codable {
    var built: Double
    var scanned: Double
    var items: [Item]
    var groups: [String: Double]
}

/// The catalogue: crawls the DhakaFlix servers into an index, keeps it fresh with quick scans,
/// and turns a title folder into seasons/episodes or movie versions. Port of lib/library.js.
@MainActor
public final class Library: ObservableObject {
    public static let shared = Library()

    public struct Crawl: Equatable { public var running = false; public var done = 0; public var total = Catalog.cats.count; public var label = ""; public var full = false }

    @Published public private(set) var crawl = Crawl()
    @Published public private(set) var scanning = false
    @Published public private(set) var lastScan: Double = 0
    @Published public private(set) var lastAdded = 0
    @Published public private(set) var version = 0
    @Published public private(set) var offline = false
    @Published public private(set) var loaded = false

    public private(set) var items: [Item] = []
    public private(set) var visible: [Item] = []
    public private(set) var byU: [String: Item] = [:]
    public private(set) var newest: [String] = []
    private var alts: [String: [Item]] = [:]
    private var built: Double = 0
    private var groups: [String: Double] = [:]
    private var scanTask: Task<Void, Never>?
    private var crawlTask: Task<Void, Never>?

    static let reindexAfter: Double = 7 * 86_400_000
    static let scanAfter: Double = 10 * 60_000

    // MARK: loading / saving
    /// Loads the saved index, or the snapshot bundled with the app on first launch.
    public func load(seed: URL?) async {
        let saved = Store.url("index.json")
        let seedURL = seed
        let file: IndexFile? = await Task.detached(priority: .userInitiated) {
            if let d = try? Data(contentsOf: saved), let f = try? JSONDecoder().decode(IndexFile.self, from: d) { return f }
            if let s = seedURL, let gz = try? Data(contentsOf: s), let d = Gzip.decompress(gz), let f = try? JSONDecoder().decode(IndexFile.self, from: d) { return f }
            return nil
        }.value
        if let file {
            items = file.items; built = file.built; lastScan = file.scanned; groups = file.groups
        }
        reindex()
        loaded = true
    }

    private func save() {
        let f = IndexFile(built: built, scanned: lastScan, items: items, groups: groups)
        if let d = try? JSONEncoder().encode(f) {
            let dest = Store.url("index.json")
            DispatchQueue.global(qos: .utility).async { try? d.write(to: dest, options: .atomic) }
        }
    }

    // MARK: index maps + duplicate copies
    nonisolated static func rawName(_ u: String) -> String {
        var s = u
        if s.hasSuffix("/") { s.removeLast() }
        let last = s.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        return last.removingPercentEncoding ?? last
    }

    /// Re-derives title, year, quality and key from the raw folder name.
    nonisolated static func derive(_ it: Item) {
        let raw = rawName(it.u)
        if !raw.isEmpty {
            let p = Names.parseName(raw)
            it.n = p.title
            if !p.year.isEmpty { it.y = p.year }
            if !p.q.isEmpty { it.q = p.q }
        }
        it.k = Names.key(it.n)
        it.tg = Names.tagsOf(raw)
    }

    static func qRank(_ it: Item) -> Int {
        let q = it.q
        let base = it.is4K ? 4 : q.contains("1080") ? 3 : q.contains("720") ? 2 : (q.contains("480") || q.contains("576")) ? 1 : 0
        return base - (it.isCam ? 5 : 0)
    }

    /// The same movie often sits on the servers several times (720p in one folder, 1080p or 4K in
    /// another). Only the best copy is listed; the others become extra versions of it.
    private func dedupe() {
        alts.removeAll()
        var groupsByTitle: [String: [Item]] = [:]
        for it in items {
            it.dup = nil
            guard it.type == "movie", !it.y.isEmpty, !it.k.isEmpty else { continue }
            groupsByTitle[it.dkey, default: []].append(it)
        }
        for (_, list) in groupsByTitle where list.count > 1 {
            let sorted = list.sorted { a, b in
                let qa = Library.qRank(a), qb = Library.qRank(b)
                if qa != qb { return qa > qb }
                let ia = a.c == "imdb250", ib = b.c == "imdb250"
                if ia != ib { return ia }
                return a.t > b.t
            }
            let best = sorted[0]
            for o in sorted.dropFirst() { o.dup = best.u }
            alts[best.u] = Array(sorted.dropFirst())
        }
        visible = items.filter { $0.dup == nil }
    }

    private func reindex() {
        var m: [String: Item] = [:]
        m.reserveCapacity(items.count)
        for it in items { m[it.u] = it }
        byU = m
        dedupe()
        version += 1
    }

    // MARK: crawling
    struct Found: Sendable { let e: ListEntry; let group: String }

    nonisolated static let rxYearFirst = Rx(#"^\(\d{4}\)"#)

    nonisolated static func crawlFolders(_ folders: [ListEntry], group: String, depth: Int, fresh: Bool) async -> [Found] {
        var out: [Found] = []
        var kids: [ListEntry] = []
        for f in folders {
            if (Names.titleLike(f.n) && !rxYearFirst.test(f.n)) || depth >= 4 { out.append(Found(e: f, group: group)) } else { kids.append(f) }
        }
        await withTaskGroup(of: [Found].self) { g in
            for f in kids {
                g.addTask {
                    guard let l = try? await H5AI.list(f.u, fresh: fresh) else { return [] }
                    let hasMedia = l.files.contains { H5AI.video.test($0.n) || H5AI.image.test($0.n) }
                    let seasons = !l.folders.isEmpty && l.folders.allSatisfy { Names.seasonLike($0.n) }
                    if hasMedia || seasons { return [Found(e: f, group: group)] }
                    return await crawlFolders(l.folders, group: depth == 0 ? f.n : group, depth: depth + 1, fresh: fresh)
                }
            }
            for await r in g { out += r }
        }
        return out
    }

    nonisolated static func makeItems(_ found: [Found], _ cat: Category) -> [Item] {
        found.map { f in
            let p = Names.parseName(f.e.n)
            let it = Item(u: f.e.u, n: p.title, y: p.year, q: p.q, c: cat.id, g: f.group, t: f.e.t)
            derive(it)
            return it
        }
    }

    /// Full crawl of every category (first run without a snapshot, then weekly).
    public func buildIndex() {
        guard crawlTask == nil else { return }
        crawl = Crawl(running: true, done: 0, total: Catalog.cats.count, label: "", full: true)
        crawlTask = Task {
            var all: [Item] = []
            var newGroups: [String: Double] = [:]
            let firstSeen = Dictionary(items.map { ($0.u, $0.a) }, uniquingKeysWith: { a, _ in a })
            var failures = 0
            for cat in Catalog.cats {
                crawl.label = cat.name
                do {
                    let root = try await H5AI.list(cat.url, fresh: true)
                    for f in root.folders { newGroups[f.u] = f.t }
                    let found = await Library.crawlFolders(root.folders, group: "", depth: 0, fresh: true)
                    let made = await Task.detached { Library.makeItems(found, cat) }.value
                    for it in made { if let a = firstSeen[it.u] { it.a = a } }
                    all += made
                    // partial results: replace this category in the live index
                    items = items.filter { $0.c != cat.id } + made
                    reindex()
                } catch { failures += 1 }
                crawl.done += 1
            }
            if failures < Catalog.cats.count {
                items = all; groups = newGroups; built = Date.ms; lastScan = Date.ms
                reindex(); save()
                offline = false
            } else {
                offline = true
            }
            crawl.running = false
            crawlTask = nil
        }
    }

    /// Quick scan: only re-walk top-level folders whose modified time changed (new uploads land there).
    @discardableResult
    public func quickScan() -> Task<Void, Never> {
        if let t = scanTask { return t }
        scanning = true
        let t = Task {
            let snapshot = groups
            let known = Set(byU.keys)
            let results: [(cat: Category, root: [ListEntry], items: [Item])?] = await withTaskGroup(of: (Category, [ListEntry], [Item])?.self) { g in
                for cat in Catalog.cats {
                    g.addTask {
                        guard let root = try? await H5AI.list(cat.url, fresh: true) else { return nil }
                        let dirty = root.folders.filter { snapshot[$0.u] != $0.t }
                        let found = await Library.crawlFolders(dirty, group: "", depth: 0, fresh: true)
                        return (cat, root.folders, Library.makeItems(found, cat))
                    }
                }
                var r: [(cat: Category, root: [ListEntry], items: [Item])?] = []
                for await x in g { r.append(x.map { (cat: $0.0, root: $0.1, items: $0.2) }) }
                return r
            }
            var added: [Item] = []
            var ok = 0
            for case let r? in results {
                ok += 1
                for it in r.items {
                    if let old = byU[it.u] { old.t = it.t; continue }
                    if known.contains(it.u) { continue }
                    it.a = Date.ms
                    items.append(it); byU[it.u] = it; added.append(it)
                }
                for f in r.root { groups[f.u] = f.t }
            }
            offline = ok == 0
            if ok > 0 {
                lastScan = Date.ms
                lastAdded = added.count
                newest = added.sorted { $0.t > $1.t }.prefix(50).map(\.u)
                if !added.isEmpty { reindex() }
                save()
            }
            scanning = false
            scanTask = nil
        }
        scanTask = t
        return t
    }

    /// Before showing the UI: full crawl if there is no index (or it is a week old), else a quick scan.
    public func maybeRefresh() async {
        if items.isEmpty || groups.isEmpty { buildIndex(); return }
        if Date.ms - built > Library.reindexAfter { buildIndex(); return }
        if Date.ms - lastScan > Library.scanAfter { await quickScan().value }
    }

    // MARK: posters on the servers
    private var posters: [String: String] = Store.read([String: String].self, "posters.json") ?? [:]
    private var posterMiss: [String: Double] = [:]
    private var posterTasks: [String: Task<String?, Never>] = [:]
    private var postersDirty = false

    public func seedPosters(_ url: URL?) {
        guard posters.isEmpty, let url, let gz = try? Data(contentsOf: url), let d = Gzip.decompress(gz),
              let m = try? JSONDecoder().decode([String: String].self, from: d) else { return }
        posters = m
    }

    nonisolated static func pickPoster(_ files: [ListEntry]) -> String {
        let imgs = files.filter { H5AI.image.test($0.n) }
        guard !imgs.isEmpty else { return "" }
        let pref = imgs.first { Rx("poster|cover|folder|front|_AL_", true).test($0.n) } ?? imgs.first { Rx(#"\.jpe?g$"#, true).test($0.n) } ?? imgs[0]
        return pref.u
    }

    public func cachedPoster(_ u: String) -> String? { posters[u].flatMap { $0.isEmpty ? nil : $0 } }

    /// Poster image inside the title's folder (or its first sub-folders).
    public func poster(for u: String) async -> String? {
        if let p = posters[u], !p.isEmpty { return p }
        if let miss = posterMiss[u], Date.ms - miss < 86_400_000 { return nil }
        if let t = posterTasks[u] { return await t.value }
        let t = Task<String?, Never> {
            guard let l = try? await H5AI.list(u) else { return nil }
            var p = Library.pickPoster(l.files)
            if p.isEmpty { for f in l.folders.prefix(2) { if let s = try? await H5AI.list(f.u) { p = Library.pickPoster(s.files) }; if !p.isEmpty { break } } }
            return p.isEmpty ? nil : p
        }
        posterTasks[u] = t
        let p = await t.value
        posterTasks[u] = nil
        if let p { posters[u] = p; schedulePosterSave() } else { posterMiss[u] = Date.ms }
        return p
    }

    private func schedulePosterSave() {
        guard !postersDirty else { return }
        postersDirty = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard let self else { return }
            self.postersDirty = false
            Store.write(self.posters, "posters.json")
        }
    }

    // MARK: title structure
    struct Node: Sendable { var poster: String; var videos: [ListEntry]; var subs: [ListEntry]; var folders: [(name: String, node: Node)] }

    nonisolated static func tree(_ u: String, depth: Int = 0, fresh: Bool = false) async throws -> Node {
        let l = try await H5AI.list(u, fresh: fresh)
        let videos = l.files.filter { H5AI.video.test($0.n) }
        let subs = l.files.filter { H5AI.sub.test($0.n) }
        var folders: [(name: String, node: Node)] = []
        if depth < 3 {
            let sorted = l.folders.sorted { $0.n.localizedStandardCompare($1.n) == .orderedAscending }
            let kids = await withTaskGroup(of: (Int, String, Node?).self) { g -> [(Int, String, Node?)] in
                for (i, f) in sorted.enumerated() { g.addTask { (i, f.n, try? await tree(f.u, depth: depth + 1, fresh: fresh)) } }
                var r: [(Int, String, Node?)] = []
                for await x in g { r.append(x) }
                return r.sorted { $0.0 < $1.0 }
            }
            for (_, name, node) in kids { if let node { folders.append((name, node)) } }
        }
        return Node(poster: pickPoster(l.files), videos: videos, subs: subs, folders: folders)
    }

    nonisolated static func fileBase(_ n: String) -> String {
        guard let dot = n.lastIndex(of: "."), dot != n.startIndex else { return n.lowercased() }
        return String(n[..<dot]).lowercased()
    }

    nonisolated static func subLabel(_ n: String, _ base: String) -> String {
        let fb = fileBase(n)
        var rest = base.count <= fb.count ? String(fb.dropFirst(base.count)) : fb
        rest = Rx(#"^[._\s-]+"#).replaceFirst(rest, "")
        let first = rest.split(whereSeparator: { "._ -".contains($0) }).first.map(String.init) ?? ""
        let lang = Names.langName(first)
        var out: String = lang.isEmpty ? "Subtitle" : lang
        if Rx("sdh|cc", true).test(rest) { out += " (CC)" }
        if Rx("forced", true).test(rest) { out += " (Forced)" }
        return out
    }

    nonisolated static func subsFor(_ v: ListEntry, _ subs: [ListEntry]) -> [SubFile] {
        let b = fileBase(v.n)
        return subs.filter { fileBase($0.n).hasPrefix(b) }.map { SubFile(u: $0.u, label: subLabel($0.n, b)) }
    }

    nonisolated static func qualRank(_ l: String) -> Int {
        Rx("2160p|4K").test(l) ? 4 : l.contains("1080p") ? 3 : l.contains("720p") ? 2 : l.contains("480p") ? 1 : 0
    }

    nonisolated static let rxEpisodic = Rx(#"\bS\d{1,3}[\s._-]*E\d|\bEp?[\s._-]*\d{2,4}\b|\b\d{1,2}x\d{2}\b"#, true)
    nonisolated static let rxFolderQ = Rx(#"\b(2160p|1080p|720p|480p)\b"#, true)

    /// Seasons -> episodes for a series, or every copy of a movie as versions.
    public func details(_ u: String) async throws -> TitleDetails {
        let item = byU[u]
        let name = item?.n ?? Names.parseName(Library.rawName(u)).title
        let catType = item?.cat?.type ?? ""
        let bestU = item?.dup ?? u
        let otherCopies = ([bestU] + (alts[bestU] ?? []).map(\.u)).filter { $0 != u }
        return try await Library.buildDetails(u: u, name: name, catType: catType, otherCopies: otherCopies)
    }

    nonisolated static func buildDetails(u: String, name: String, catType: String, otherCopies: [String]) async throws -> TitleDetails {
        let root = try await tree(u, fresh: true)
        struct Group { let name: String; let videos: [ListEntry]; let subs: [ListEntry] }
        var groups: [Group] = []
        func walk(_ node: Node, _ prefix: String) {
            if !node.videos.isEmpty { groups.append(Group(name: prefix, videos: node.videos, subs: node.subs)) }
            for f in node.folders { walk(f.node, prefix.isEmpty ? f.name : prefix + " / " + f.name) }
        }
        walk(root, "")
        let looksEpisodic = groups.contains { g in g.videos.contains { rxEpisodic.test($0.n) } }
        let total = groups.reduce(0) { $0 + $1.videos.count }
        let isSeries = catType == "series" || looksEpisodic || (groups.count > 1 && total > 4)

        if !isSeries {
            for o in otherCopies {
                if let t = try? await tree(o) {
                    for n in [t] + t.folders.map { $0.node } where !n.videos.isEmpty { groups.append(Group(name: "", videos: n.videos, subs: n.subs)) }
                }
            }
            let vids = groups.flatMap { g in g.videos.map { (v: $0, subs: g.subs) } }
            var versions = vids.map { x -> Version in
                var subs = subsFor(x.v, x.subs)
                if x.subs.count == 1 && vids.count == 1 { subs += x.subs.map { SubFile(u: $0.u, label: subLabel($0.n, "")) } }
                let label = Names.versionLabel(x.v.n)
                return Version(u: x.v.u, label: label.isEmpty ? "Play" : label, size: x.v.s, subs: subs)
            }
            versions = versions.enumerated().sorted { a, b in
                let ra = qualRank(a.element.label), rb = qualRank(b.element.label)
                return ra != rb ? ra > rb : a.offset < b.offset
            }.map { $0.element }
            return TitleDetails(kind: .movie, name: name, versions: versions, seasons: [], poster: root.poster)
        }

        var seasons: [(id: String, season: Season)] = []
        for g in groups {
            let sp = g.name.isEmpty ? Names.SeasonInfo(n: 800, label: "Episodes", sub: "") : Names.parseSeason(g.name)
            let sortedVids = g.videos.sorted { $0.n.localizedStandardCompare($1.n) == .orderedAscending }
            let eps: [Episode] = sortedVids.enumerated().map { i, v in
                let p = Names.parseEpisode(v.n, name)
                return Episode(u: v.u, s: p.s, e: p.e ?? i + 1, e2: p.e2, title: p.title, size: v.s, subs: subsFor(v, g.subs))
            }
            // a folder without a season number whose files carry SxxEyy: split by parsed season
            var order: [Int] = []
            var bySeason: [Int: [Episode]] = [:]
            for ep in eps {
                let sn = sp.n < 800 ? sp.n : (ep.s ?? sp.n)
                if bySeason[sn] == nil { order.append(sn) }
                bySeason[sn, default: []].append(ep)
            }
            for sn in order {
                let list: [Episode] = bySeason[sn]!.sorted { (a: Episode, b: Episode) -> Bool in
                    if a.e != b.e { return a.e < b.e }
                    return a.u.localizedStandardCompare(b.u) == .orderedAscending
                }
                let label: String = sn < 800 ? "Season \(sn)" : sp.label
                let subPart: String = sp.sub.isEmpty ? "" : " " + sp.sub
                let id: String = label + subPart + "|" + g.name
                let s = Season(id: 0, n: sn, label: label, sub: sp.sub, folder: g.name, episodes: list)
                if let i = seasons.firstIndex(where: { $0.id == id }) { seasons[i].season = s } else { seasons.append((id, s)) }
            }
        }
        var arr: [Season] = []
        for p in seasons { arr.append(p.season) }
        arr.sort { (a: Season, b: Season) -> Bool in
            if a.n != b.n { return a.n < b.n }
            return a.folder.localizedStandardCompare(b.folder) == .orderedAscending
        }
        var counts: [String: Int] = [:]
        for s in arr { counts[s.label, default: 0] += 1 }
        for i in arr.indices where (counts[arr[i].label] ?? 0) > 1 {
            // same season twice (e.g. 720p + 1080p folders): keep both, name the difference
            if let q = rxFolderQ.match(arr[i].folder)?[1] { arr[i].label += " (\(q))" }
            else if arr[i].sub.isEmpty {
                let last: String = arr[i].folder.components(separatedBy: " / ").last ?? ""
                arr[i].label += " (\(last))"
            }
        }
        for i in arr.indices {
            arr[i].id = i
            let sn = arr[i].n
            for j in arr[i].episodes.indices {
                let e = arr[i].episodes[j]
                var num: String = "\(e.e)"
                if let e2 = e.e2 { num += "-\(e2)" }
                let name: String = e.title.isEmpty ? "Episode \(e.e)" : e.title
                arr[i].episodes[j].label = num + ". " + name
                arr[i].episodes[j].code = sn < 800 ? "S\(sn):E\(e.e)" : "E\(e.e)"
                arr[i].episodes[j].season = sn
            }
        }
        return TitleDetails(kind: .series, name: name, versions: [], seasons: arr, poster: root.poster)
    }

    // MARK: lookups
    public func item(_ u: String) -> Item? { byU[u] }
    public var builtAt: Double { built }
}
