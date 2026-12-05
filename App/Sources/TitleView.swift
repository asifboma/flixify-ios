import SwiftUI
import FlixCore

struct TitleView: View {
    let item: Item
    @EnvironmentObject var user: UserStore
    @EnvironmentObject var model: AppModel
    @State private var details: TitleDetails?
    @State private var info: TitleInfo?
    @State private var meta: Meta?
    @State private var failed = false
    @State private var seasonIdx = 0
    @State private var similar: [Item] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                VStack(alignment: .leading, spacing: 14) {
                    titleBlock
                    playButton
                    actions
                    if let plot = info?.plot, !plot.isEmpty {
                        Text(plot).font(Theme.font(14)).foregroundColor(.white.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                    }
                    credits
                    if let d = details {
                        if d.kind == .series { seasons(d) } else { versions(d) }
                    } else if failed {
                        Label("Can't reach the server for this title. Pull down on Home to retry when you're on the DhakaFlix network.", systemImage: "wifi.exclamationmark")
                            .font(Theme.font(13)).foregroundColor(.orange)
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 30)
                    }
                    if !similar.isEmpty {
                        Text("More Like This").font(Theme.font(17, .semibold)).padding(.top, 8)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 10) {
                            ForEach(similar) { it in NavigationLink(value: it) { PosterCard(item: it, width: nil) }.buttonStyle(.plain) }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .ignoresSafeArea(edges: .top)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: item.u) { await load() }
    }

    // MARK: header
    var backdropURLs: [URL] {
        var out: [URL] = []
        if let b = info?.background, let u = URL(string: b) { out.append(u) }
        if let m = meta, let u = MetaStore.backgroundURL(id: m.id) { out.append(u) }
        return out
    }

    var header: some View {
        Color.clear
            .aspectRatio(16 / 10, contentMode: .fit)
            .overlay {
                if backdropURLs.isEmpty {
                    PosterImage(item: item, maxPixel: 900).blur(radius: 18).opacity(0.7)
                } else {
                    RemoteImage(urls: backdropURLs, maxPixel: 1200) { PosterImage(item: item, maxPixel: 900).blur(radius: 18).opacity(0.7) }
                }
            }
            .overlay(LinearGradient(colors: [.black.opacity(0.35), .clear, Theme.bg], startPoint: .top, endPoint: .bottom))
            .clipped()
    }

    var titleBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let logo = info?.logo, let u = URL(string: logo) {
                LogoImage(url: u, title: item.n)
            } else {
                Text(item.n).font(Theme.font(26, .bold)).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                if let r = meta?.r { Label(String(format: "%.1f", r), systemImage: "star.fill").foregroundColor(.yellow) }
                if !item.y.isEmpty { Text(item.y) }
                if let rt = meta?.rt, !item.isSeries { Text("\(rt / 60 > 0 ? "\(rt / 60)h " : "")\(rt % 60)m") }
                if let d = details, d.kind == .series { Text("\(d.seasons.filter { $0.n < 800 }.count) Seasons") }
                if !item.q.isEmpty { Text(item.q).padding(.horizontal, 5).padding(.vertical, 1).overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.dim)) }
                ForEach(item.tg.filter { $0 != "4K" }, id: \.self) { Text($0) }
            }
            .font(Theme.font(12, .medium)).foregroundColor(Theme.dim).lineLimit(1)
            if let g = (meta?.g ?? info?.genres), !g.isEmpty {
                Text(g.joined(separator: " • ")).font(Theme.font(12)).foregroundColor(Theme.dim)
            }
        }
    }

    // MARK: play
    var entries: [PlayEntry] { details.map { PlayerLauncher.entries(item: item, details: $0) } ?? [] }

    var playLabel: String {
        guard !entries.isEmpty else { return "Play" }
        let r = user.resumeTarget(title: item.u, files: entries.map(\.u))
        if r.resumed || r.index > 0 { return "Resume" + (entries[r.index].code.isEmpty ? "" : " " + entries[r.index].code) }
        return "Play" + (entries[r.index].code.isEmpty ? "" : " " + entries[r.index].code)
    }

    var playButton: some View {
        Button {
            guard let d = details else { return }
            PlayerLauncher.resume(item, details: d)
        } label: {
            Label(playLabel, systemImage: "play.fill")
                .font(Theme.font(16, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: 6).fill(details == nil ? Color.white.opacity(0.4) : .white))
                .foregroundColor(.black)
        }
        .buttonStyle(.plain)
        .disabled(details == nil)
    }

    var actions: some View {
        HStack(spacing: 34) {
            Button { user.toggleList(item.u) } label: {
                VStack(spacing: 4) {
                    Image(systemName: user.inList(item.u) ? "checkmark" : "plus").font(.system(size: 20))
                    Text("My List").font(Theme.font(11))
                }
            }
            if user.data.hist.contains(where: { $0.u == item.u }) {
                Button { user.removeHistory(item.u) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "eye.slash").font(.system(size: 20))
                        Text("Clear Progress").font(Theme.font(11))
                    }
                }
            }
            Spacer()
        }
        .buttonStyle(.plain)
        .foregroundColor(.white)
    }

    @ViewBuilder var credits: some View {
        if let i = info {
            VStack(alignment: .leading, spacing: 3) {
                if !i.cast.isEmpty { Text("Cast: ").foregroundColor(Theme.dim) + Text(i.cast.prefix(5).joined(separator: ", ")) }
                if !i.director.isEmpty { Text("Director: ").foregroundColor(Theme.dim) + Text(i.director.joined(separator: ", ")) }
                if let c = item.cat { Text("Category: ").foregroundColor(Theme.dim) + Text(c.name) }
            }
            .font(Theme.font(12))
        }
    }

    // MARK: seasons + episodes
    func seasons(_ d: TitleDetails) -> some View {
        let s = d.seasons.isEmpty ? nil : d.seasons[min(seasonIdx, d.seasons.count - 1)]
        return VStack(alignment: .leading, spacing: 12) {
            if d.seasons.count > 1 {
                Menu {
                    ForEach(d.seasons) { x in
                        Button((x.sub.isEmpty ? x.label : x.label + " · " + x.sub) + "  (\(x.episodes.count))") { seasonIdx = x.id }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(s.map { $0.sub.isEmpty ? $0.label : $0.label + " · " + $0.sub } ?? "").font(Theme.font(15, .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raised))
                }
                .foregroundColor(.white)
            } else if let s {
                Text(s.sub.isEmpty ? s.label : s.label + " · " + s.sub).font(Theme.font(15, .semibold))
            }
            if let s {
                ForEach(s.episodes) { ep in episodeRow(ep, d) }
            }
        }
        .padding(.top, 6)
    }

    func episodeRow(_ ep: Episode, _ d: TitleDetails) -> some View {
        let v = info?.video(season: ep.season, episode: ep.e)
        let p = user.data.prog[ep.u]
        return Button {
            let all = PlayerLauncher.entries(item: item, details: d)
            let i = all.firstIndex { $0.u == ep.u } ?? 0
            let pos = (p.map { $0.done ? 0 : max(0, $0.pos - 3) }) ?? 0
            PlayerLauncher.play(item: item, entries: all, index: i, start: pos)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    ZStack(alignment: .bottom) {
                        Group {
                            if let t = v?.thumb, let u = URL(string: t) {
                                RemoteImage(urls: [u], maxPixel: 400) { PosterImage(item: item) }
                            } else if !backdropURLs.isEmpty {
                                RemoteImage(urls: backdropURLs, maxPixel: 400) { PosterImage(item: item) }
                            } else {
                                PosterImage(item: item)
                            }
                        }
                        .frame(width: 128, height: 72)
                        .overlay(Image(systemName: "play.circle").font(.system(size: 26)).foregroundColor(.white.opacity(0.9)))
                        if let p, p.dur > 0 { ProgressLine(value: p.pos / p.dur) }
                    }
                    .frame(width: 128, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(episodeTitle(ep, v)).font(Theme.font(14, .medium)).lineLimit(2)
                        Text([ep.code, ep.size].filter { !$0.isEmpty }.joined(separator: " · ")).font(Theme.font(11)).foregroundColor(Theme.dim)
                    }
                    Spacer(minLength: 0)
                }
                if let o = v?.overview, !o.isEmpty {
                    Text(o).font(Theme.font(12)).foregroundColor(Theme.dim).lineLimit(3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    func episodeTitle(_ ep: Episode, _ v: TitleInfo.Video?) -> String {
        // file names often have no episode title; IMDb/Cinemeta usually does
        if ep.title.isEmpty, let n = v?.name, !n.isEmpty { return "\(ep.e). \(n)" }
        return ep.label
    }

    // MARK: versions
    func versions(_ d: TitleDetails) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if d.versions.count > 1 { Text("Versions").font(Theme.font(17, .semibold)).padding(.top, 6) }
            ForEach(Array(d.versions.enumerated()), id: \.offset) { i, v in
                Button {
                    let p = user.data.prog[v.u]
                    PlayerLauncher.play(item: item, entries: PlayerLauncher.entries(item: item, details: d, version: v), index: 0, start: (p.map { $0.done ? 0 : max(0, $0.pos - 3) }) ?? 0)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "play.fill").font(.system(size: 13)).frame(width: 34, height: 34).background(Circle().fill(Theme.raised))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(v.label).font(Theme.font(14, .medium))
                            Text([i == 0 ? "Best quality" : "", v.size, v.subs.isEmpty ? "" : "Subtitles"].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(Theme.font(11)).foregroundColor(Theme.dim)
                        }
                        Spacer()
                        if let p = user.data.prog[v.u], p.dur > 0, !p.done { Text(timeText(p.pos)).font(Theme.font(11)).foregroundColor(Theme.dim) }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: loading
    func load() async {
        meta = MetaStore.shared.of(item)
        async let det: TitleDetails? = try? Library.shared.details(item.u)
        if meta == nil { meta = await MetaStore.shared.match(item) }
        if let m = meta { info = await MetaStore.shared.detail(id: m.id, series: item.isSeries) }
        let d = await det
        if let d {
            details = d
            if d.kind == .series {
                let all = PlayerLauncher.entries(item: item, details: d)
                let r = user.resumeTarget(title: item.u, files: all.map(\.u))
                if r.index < all.count, let s = d.seasons.first(where: { $0.episodes.contains { $0.u == all[r.index].u } }) { seasonIdx = s.id }
                if d.episodeCount > 0 { model.sawEpisodes(item.u, d.episodeCount) }
            }
        } else {
            failed = true
        }
        let c = model.ctx()
        let it = item
        similar = await Task.detached(priority: .utility) { Recs.similar(it, c) }.value
    }
}

/// Title logo (transparent artwork), fitted; falls back to the title text.
struct LogoImage: View {
    let url: URL
    let title: String
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 250, maxHeight: 76, alignment: .leading)
            } else if failed {
                Text(title).font(Theme.font(26, .bold)).fixedSize(horizontal: false, vertical: true)
            } else {
                Color.clear.frame(height: 60)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: url) {
            image = await ImageLoader.load(url, maxPixel: 800)
            failed = image == nil
        }
    }
}
