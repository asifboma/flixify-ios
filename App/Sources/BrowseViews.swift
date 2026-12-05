import SwiftUI
import FlixCore

/// Movies / series / one category, with genre chips, sorting and filters.
struct BrowseView: View {
    var cat: String = "all"        // all | movies | series | a category id
    var genre: String? = nil
    @EnvironmentObject var lib: Library
    @EnvironmentObject var meta: MetaStore
    @State private var scope = ""
    @State private var genreSel: String? = nil
    @State private var sort: Sort = .added
    @State private var quality = "Any"
    @State private var decade = 0
    @State private var results: [Item] = []
    @State private var genres: [String] = []
    @State private var didInit = false

    enum Sort: String, CaseIterable { case added = "Recently Added", rating = "Top Rated", popular = "Most Popular", year = "Newest", az = "A–Z" }

    var title: String {
        switch scope {
        case "all": return "Browse"
        case "movies": return "Movies"
        case "series": return "Series & Shows"
        default: return Catalog.byId[scope]?.name ?? "Browse"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(scopeChips, id: \.0) { id, name in Chip(title: name, on: scope == id) { scope = id } }
                    }
                    .padding(.horizontal, 12)
                }
                if !genres.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            Chip(title: "All Genres", on: genreSel == nil) { genreSel = nil }
                            ForEach(genres, id: \.self) { g in Chip(title: g, on: genreSel == g) { genreSel = g } }
                        }
                        .padding(.horizontal, 12)
                    }
                }
                HStack(spacing: 10) {
                    Menu {
                        Picker("Sort", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    } label: { pill(icon: "arrow.up.arrow.down", sort.rawValue) }
                    Menu {
                        Picker("Quality", selection: $quality) { ForEach(["Any", "4K", "1080p", "720p"], id: \.self) { Text($0).tag($0) } }
                        Picker("Decade", selection: $decade) {
                            Text("Any decade").tag(0)
                            ForEach([2020, 2010, 2000, 1990, 1980, 1970], id: \.self) { Text("\(String($0))s").tag($0) }
                        }
                    } label: { pill(icon: "line.3.horizontal.decrease", quality == "Any" && decade == 0 ? "Filters" : [quality == "Any" ? "" : quality, decade == 0 ? "" : "\(decade)s"].filter { !$0.isEmpty }.joined(separator: " · ")) }
                    Spacer()
                    Text("\(results.count) titles").font(Theme.font(12)).foregroundColor(Theme.dim)
                }
                .padding(.horizontal, 12)
                PosterGrid(items: results)
            }
            .padding(.vertical, 8)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !didInit { didInit = true; scope = cat; genreSel = genre; recompute() }
        }
        .onChange(of: scope) { _ in genreSel = nil; recompute() }
        .onChange(of: genreSel) { _ in recompute() }
        .onChange(of: sort) { _ in recompute() }
        .onChange(of: quality) { _ in recompute() }
        .onChange(of: decade) { _ in recompute() }
        .onChange(of: lib.version) { _ in recompute() }
    }

    var scopeChips: [(String, String)] {
        let base: [(String, String)] = [("all", "All"), ("movies", "Movies"), ("series", "Series")]
        let type = scope == "movies" ? "movie" : scope == "series" ? "series" : Catalog.byId[scope]?.type
        let cats = Catalog.cats.filter { type == nil || $0.type == type }.map { ($0.id, $0.name) }
        return base + cats
    }

    func pill(icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon).font(Theme.font(12, .medium)).foregroundColor(.white)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(Color.white.opacity(0.1)))
    }

    func recompute() {
        let m = meta.meta
        var list = lib.visible.filter { it in
            switch scope {
            case "all": return true
            case "movies": return it.type == "movie"
            case "series": return it.type == "series"
            default: return it.c == scope
            }
        }
        // genres present in this scope, most common first
        var counts: [String: Int] = [:]
        for it in list { for g in m[it.mkey]?.g ?? [] { counts[g, default: 0] += 1 } }
        genres = counts.filter { $0.value >= 3 }.sorted { $0.value > $1.value }.map(\.key)
        if let g = genreSel { list = list.filter { m[$0.mkey]?.g?.contains(g) == true } }
        if quality == "4K" { list = list.filter(\.is4K) } else if quality != "Any" { list = list.filter { $0.q == quality } }
        if decade > 0 { list = list.filter { $0.year >= decade && $0.year < decade + 10 } }
        switch sort {
        case .added: list.sort { $0.t > $1.t }
        case .rating: list = list.filter { (m[$0.mkey]?.v ?? 0) >= 1000 }.sorted { (m[$0.mkey]?.r ?? 0) > (m[$1.mkey]?.r ?? 0) }
        case .popular: list.sort { (m[$0.mkey]?.v ?? 0) > (m[$1.mkey]?.v ?? 0) }
        case .year: list.sort { $0.year != $1.year ? $0.year > $1.year : $0.t > $1.t }
        case .az: list.sort { $0.n.localizedCaseInsensitiveCompare($1.n) == .orderedAscending }
        }
        results = list
    }
}

struct SearchView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var meta: MetaStore
    @EnvironmentObject var trending: Trending
    @State private var q = ""
    @State private var results: [Item] = []

    var body: some View {
        ScrollView {
            if q.trimmingCharacters(in: .whitespaces).isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Trending Searches").font(Theme.font(17, .semibold)).padding(.horizontal, 16)
                    ForEach(trending.items.prefix(15).compactMap { lib.byU[$0.u] }) { it in
                        NavigationLink(value: it) {
                            HStack(spacing: 12) {
                                PosterImage(item: it).frame(width: 112, height: 64).clipShape(RoundedRectangle(cornerRadius: 4))
                                Text(it.n).font(Theme.font(14, .medium)).lineLimit(2)
                                Spacer()
                                Image(systemName: "play.circle").font(.system(size: 24)).foregroundColor(.white.opacity(0.85))
                            }
                            .padding(.horizontal, 16)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 8)
            } else if results.isEmpty {
                Text("No titles found for “\(q)”").font(Theme.font(14)).foregroundColor(Theme.dim).padding(.top, 60)
            } else {
                PosterGrid(items: results).padding(.top, 8)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $q, placement: .navigationBarDrawer(displayMode: .always), prompt: "Titles, series, genres")
        .autocorrectionDisabled()
        .task(id: q) {
            try? await Task.sleep(nanoseconds: 180_000_000)
            if Task.isCancelled { return }
            let m = meta.meta
            var r = Recs.search(q, items: lib.visible, meta: m)
            if r.count < 5 {
                // genre search ("thriller", "comedy")
                let g = q.trimmingCharacters(in: .whitespaces).lowercased()
                if g.count >= 3 {
                    let extra = lib.visible.filter { (m[$0.mkey]?.g ?? []).contains { $0.lowercased().hasPrefix(g) } }
                        .sorted { (m[$0.mkey]?.v ?? 0) > (m[$1.mkey]?.v ?? 0) }.prefix(200)
                    let add = extra.filter { e in !r.contains(e) }
                    r += add
                }
            }
            results = r
        }
    }
}

struct TrendingView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var trending: Trending

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("What people are watching, searching for and talking about right now, and you can play it here.")
                    .font(Theme.font(12)).foregroundColor(Theme.dim).padding(.horizontal, 16)
                let list = trending.items.compactMap { t in lib.byU[t.u].map { (t, $0) } }
                if list.isEmpty {
                    VStack(spacing: 12) {
                        if trending.running { ProgressView() }
                        Text(trending.running ? "Collecting trends…" : "No trending titles yet. Pull down to refresh.").font(Theme.font(13)).foregroundColor(Theme.dim)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 60)
                }
                ForEach(Array(list.enumerated()), id: \.offset) { i, x in
                    NavigationLink(value: x.1) {
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(i + 1)").font(Theme.font(24, .heavy)).foregroundColor(i < 3 ? Theme.red : .white.opacity(0.5)).frame(width: 34)
                            PosterCard(item: x.1, width: 72)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(x.1.n).font(Theme.font(15, .semibold)).lineLimit(2)
                                Text([x.1.y, x.1.cat?.name ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(Theme.font(11)).foregroundColor(Theme.dim)
                                ForEach(x.0.why, id: \.self) { w in
                                    Label(w, systemImage: icon(w)).font(Theme.font(11, .medium)).foregroundColor(.white.opacity(0.85))
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 10)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Trending Now")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Text(trending.running ? "updating…" : agoText(trending.at)).font(Theme.font(11)).foregroundColor(Theme.dim)
            }
        }
        .refreshable { await trending.refresh(force: true) }
    }

    func icon(_ why: String) -> String {
        if why.contains("Wikipedia") { return "book" }
        if why.contains("Google") { return "magnifyingglass" }
        if why.contains("Bluesky") { return "bubble.left.and.bubble.right" }
        if why.contains("Netflix") { return "tv" }
        if why.contains("IMDb") { return "chart.line.uptrend.xyaxis" }
        return "flame"
    }
}

struct MyListView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var user: UserStore
    @State private var tab = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Picker("", selection: $tab) {
                    Text("My List").tag(0)
                    Text("Watched").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                if tab == 0 {
                    let list = user.data.list.compactMap { lib.byU[$0] }
                    if list.isEmpty {
                        empty("Tap + My List on any title to save it here.")
                    } else {
                        PosterGrid(items: list)
                    }
                } else {
                    let hist = user.data.hist.compactMap { h in lib.byU[h.u] }
                    if hist.isEmpty { empty("Titles you watch will show up here.") }
                    ForEach(hist) { it in
                        HStack(spacing: 12) {
                            NavigationLink(value: it) {
                                HStack(spacing: 12) {
                                    PosterCard(item: it, width: 54)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(it.n).font(Theme.font(14, .medium)).lineLimit(2)
                                        Text(lastWatched(it)).font(Theme.font(11)).foregroundColor(Theme.dim)
                                    }
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                            Button { user.removeHistory(it.u) } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 20)).foregroundColor(.white.opacity(0.4)) }
                                .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
            .padding(.vertical, 10)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("My List")
        .navigationBarTitleDisplayMode(.inline)
    }

    func empty(_ t: String) -> some View {
        Text(t).font(Theme.font(13)).foregroundColor(Theme.dim).frame(maxWidth: .infinity).padding(.top, 60)
    }

    func lastWatched(_ it: Item) -> String {
        guard let p = user.progress(of: it.u).values.max(by: { $0.ts < $1.ts }) else { return "" }
        let what = p.code.isEmpty ? "" : p.code + " · "
        let state: String = p.done ? "Finished" : "\(timeText(p.pos)) watched"
        let ago: String = agoText(p.ts)
        return "\(what)\(state) · \(ago)"
    }
}
