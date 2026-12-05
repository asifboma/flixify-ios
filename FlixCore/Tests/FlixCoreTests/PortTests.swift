import XCTest
@testable import FlixCore

/// The fixtures were produced by the PC app's JavaScript (lib/names.js, lib/library.js) from real
/// folder and file names on the DhakaFlix servers. The Swift port must give identical results.
final class PortTests: XCTestCase {
    struct Fx: Decodable {
        struct T: Decodable { let raw: String; let title: String; let year: String; let q: String; let key: String; let norm: String; let tags: [String]; let titleLike: Bool; let seasonLike: Bool }
        struct E: Decodable { let file: String; let series: String; let s: Int?; let e: Int?; let e2: Int?; let title: String }
        struct S: Decodable { let raw: String; let n: Int; let label: String; let sub: String }
        struct V: Decodable { let file: String; let label: String }
        struct F: Decodable { let n: String; let u: String; let t: Double }
        struct L: Decodable { let folders: Int; let files: Int; let first: F }
        let titles: [T]; let episodes: [E]; let seasons: [S]; let versions: [V]; let listing: L
    }

    func fixture(_ name: String, _ ext: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func fx() throws -> Fx { try JSONDecoder().decode(Fx.self, from: fixture("names", "json")) }

    func report(_ bad: [String], _ total: Int, _ what: String) {
        XCTAssert(bad.isEmpty, "\(bad.count)/\(total) \(what) differ:\n" + bad.prefix(25).joined(separator: "\n"))
    }

    func testTitles() throws {
        let f = try fx()
        var bad: [String] = []
        for t in f.titles {
            let p = Names.parseName(t.raw)
            let got = "\(p.title)|\(p.year)|\(p.q)|\(Names.key(p.title))|\(Names.norm(t.raw))|\(Names.tagsOf(t.raw))|\(Names.titleLike(t.raw))|\(Names.seasonLike(t.raw))"
            let want = "\(t.title)|\(t.year)|\(t.q)|\(t.key)|\(t.norm)|\(t.tags)|\(t.titleLike)|\(t.seasonLike)"
            if got != want { bad.append("\(t.raw)\n   swift: \(got)\n   js:    \(want)") }
        }
        report(bad, f.titles.count, "titles")
    }

    func testEpisodes() throws {
        let f = try fx()
        var bad: [String] = []
        for e in f.episodes {
            let p = Names.parseEpisode(e.file, e.series)
            if p.s != e.s || p.e != e.e || p.e2 != e.e2 || p.title != e.title {
                bad.append("\(e.file)\n   swift: \(String(describing: p.s)) \(String(describing: p.e)) \(String(describing: p.e2)) '\(p.title)'\n   js:    \(String(describing: e.s)) \(String(describing: e.e)) \(String(describing: e.e2)) '\(e.title)'")
            }
        }
        report(bad, f.episodes.count, "episodes")
    }

    func testSeasons() throws {
        let f = try fx()
        var bad: [String] = []
        for s in f.seasons {
            let p = Names.parseSeason(s.raw)
            if p.n != s.n || p.label != s.label || p.sub != s.sub { bad.append("\(s.raw)\n   swift: \(p.n) '\(p.label)' '\(p.sub)'\n   js:    \(s.n) '\(s.label)' '\(s.sub)'") }
        }
        report(bad, f.seasons.count, "seasons")
    }

    func testVersions() throws {
        let f = try fx()
        let bad = f.versions.compactMap { v -> String? in
            let got = Names.versionLabel(v.file)
            return got == v.label ? nil : "\(v.file)\n   swift: \(got)\n   js:    \(v.label)"
        }
        report(bad, f.versions.count, "version labels")
    }

    func testListing() throws {
        let f = try fx()
        let html = String(decoding: try fixture("h5ai", "html"), as: UTF8.self)
        let base = URL(string: Catalog.byId["imdb250"]!.url)!
        let l = H5AI.parse(html, base: base)
        XCTAssertEqual(l.folders.count, f.listing.folders)
        XCTAssertEqual(l.files.count, f.listing.files)
        let first = try XCTUnwrap(l.folders.first)
        XCTAssertEqual(first.n, f.listing.first.n)
        XCTAssertEqual(first.u, f.listing.first.u)
        XCTAssertEqual(first.t, f.listing.first.t)
    }

    func testGzip() throws {
        let d = try XCTUnwrap(Gzip.decompress(try fixture("sample.json", "gz")))
        let j = try XCTUnwrap(JSONSerialization.jsonObject(with: d) as? [String: Any])
        XCTAssertEqual(j["hello"] as? String, "world")
        XCTAssertEqual((j["text"] as? String)?.count, 5000)
    }

    func testSearchAndRecs() throws {
        let now = Date.ms
        let a = Item(u: "http://172.16.50.14/a/", n: "Oppenheimer", y: "2023", q: "1080p", c: "english1080", g: "", t: now - 86_400_000)
        let b = Item(u: "http://172.16.50.14/b/", n: "Interstellar", y: "2014", q: "1080p", c: "imdb250", g: "", t: now - 3 * 86_400_000)
        let c = Item(u: "http://172.16.50.12/c/", n: "The Office", y: "2005", q: "720p", c: "series", g: "", t: now - 40 * 86_400_000)
        let items = [a, b, c]
        XCTAssertEqual(Recs.search("oppen", items: items, meta: [:]).first?.u, a.u)
        XCTAssertEqual(Recs.search("office", items: items, meta: [:]).first?.u, c.u)
        var user = UserData()
        user.hist = [HistEntry(u: a.u, ts: now, n: 2)]
        user.prog = ["http://172.16.50.14/a/file.mkv": Prog(t: a.u, pos: 600, dur: 7200, ts: now, code: "", label: "", next: nil)]
        let meta = [a.mkey: Meta(id: "tt15398776", r: 8.3, v: 900_000, g: ["Drama", "History"]), b.mkey: Meta(id: "tt0816692", r: 8.7, v: 2_000_000, g: ["Drama", "Sci-Fi"])]
        let ctx = RecsContext(items: items, byU: Dictionary(uniqueKeysWithValues: items.map { ($0.u, $0) }), meta: meta, trending: [], newEps: [], user: user)
        let home = Recs.home(ctx)
        XCTAssertEqual(home.rows.first?.id, "continue")
        XCTAssertTrue(home.rows.contains { $0.id == "latest" })
        XCTAssertEqual(Recs.similar(a, ctx).first?.u, b.u)
    }
}
