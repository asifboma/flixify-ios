import SwiftUI
import FlixCore

/// Poster candidates for a title: IMDb artwork when the title is matched, else the poster
/// image in its folder on the server, else a fresh IMDb lookup.
@MainActor
enum Posters {
    static func urls(for it: Item) async -> [URL] {
        var out: [URL] = []
        if let m = MetaStore.shared.of(it) {
            if let u = MetaStore.posterURL(id: m.id) { out.append(u) }
            if let i = m.img, let u = URL(string: i) { out.append(u) }
        }
        if let p = Library.shared.cachedPoster(it.u), let u = URL(string: p) { out.append(u) }
        if !out.isEmpty {
            return out
        }
        if let p = await Library.shared.poster(for: it.u), let u = URL(string: p) { out.append(u) }
        if out.isEmpty, let m = await MetaStore.shared.match(it) {
            if let u = MetaStore.posterURL(id: m.id) { out.append(u) }
            if let i = m.img, let u = URL(string: i) { out.append(u) }
        }
        return out
    }
}

struct PosterImage: View {
    let item: Item
    var maxPixel: CGFloat = 420
    @State private var urls: [URL]? = nil

    var body: some View {
        Group {
            if let urls, !urls.isEmpty {
                RemoteImage(urls: urls, maxPixel: maxPixel) { TitlePlaceholder(item: item) }
            } else if urls != nil {
                TitlePlaceholder(item: item)
            } else {
                Theme.card
            }
        }
        .task(id: item.u) { urls = await Posters.urls(for: item) }
    }
}

struct TitlePlaceholder: View {
    let item: Item
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.2, green: 0.07, blue: 0.09), Theme.card], startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 4) {
                Text(item.n).font(Theme.font(13, .semibold)).multilineTextAlignment(.center).lineLimit(4)
                if !item.y.isEmpty { Text(item.y).font(Theme.font(11)).foregroundColor(Theme.dim) }
            }
            .foregroundColor(.white)
            .padding(8)
        }
    }
}

struct PosterCard: View {
    let item: Item
    var width: CGFloat? = 108

    var body: some View {
        Group {
            if let width {
                PosterImage(item: item).frame(width: width, height: width * 1.5)
            } else {
                Color.clear.aspectRatio(2 / 3, contentMode: .fit).overlay(PosterImage(item: item))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if item.is4K { Badge(text: "4K") } else if item.isCam { Badge(text: "CAM", color: .orange) }
        }
        .contentShape(Rectangle())
    }
}

struct Badge: View {
    let text: String
    var color: Color = Theme.red
    var body: some View {
        Text(text).font(Theme.font(9, .bold)).foregroundColor(.white)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 3).fill(color))
            .padding(5)
    }
}

struct ContinueCard: View {
    let item: Item
    let info: ContinueInfo
    var body: some View {
        Button { PlayerLauncher.resume(item) } label: {
            VStack(spacing: 0) {
                ZStack {
                    PosterImage(item: item).frame(width: 108, height: 150)
                    Circle().fill(.black.opacity(0.5)).frame(width: 40, height: 40)
                        .overlay(Image(systemName: "play.fill").font(.system(size: 16)).foregroundColor(.white))
                        .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1.5))
                }
                ProgressLine(value: info.next ? 0 : info.pct)
                Text(info.next ? "Next: " + (info.code.isEmpty ? "Episode" : info.code) : (info.code.isEmpty ? timeText(info.pos) : info.code))
                    .font(Theme.font(11, .medium)).foregroundColor(Theme.dim).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.vertical, 6)
                    .background(Theme.card)
            }
            .frame(width: 108)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            NavigationLink(value: item) { Label("Details", systemImage: "info.circle") }
            Button(role: .destructive) { UserStore.shared.removeHistory(item.u) } label: { Label("Remove from Continue Watching", systemImage: "xmark") }
        }
    }
}

struct Top10Card: View {
    let item: Item
    let rank: Int
    var body: some View {
        HStack(alignment: .bottom, spacing: -14) {
            ZStack {
                ForEach(0..<4, id: \.self) { i in
                    Text("\(rank)").font(Theme.font(96, .heavy)).foregroundColor(.white.opacity(0.85))
                        .offset(x: [-1.5, 1.5, 0, 0][i], y: [0, 0, -1.5, 1.5][i])
                }
                Text("\(rank)").font(Theme.font(96, .heavy)).foregroundColor(Theme.bg)
            }
            .frame(height: 110, alignment: .bottom)
            .offset(y: 18)
            PosterCard(item: item, width: 96)
        }
        .padding(.trailing, 6)
    }
}

struct RowView: View {
    let row: Row

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if let link = row.link {
                    NavigationLink(value: link) {
                        HStack(spacing: 4) {
                            Text(row.title)
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundColor(Theme.dim)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(row.title)
                }
            }
            .font(Theme.font(17, .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: row.top10 ? 2 : 8) {
                    ForEach(row.items.indices, id: \.self) { i in
                        let it = row.items[i]
                        if let cw = row.cw, i < cw.count {
                            ContinueCard(item: it, info: cw[i])
                        } else if row.top10 {
                            NavigationLink(value: it) { Top10Card(item: it, rank: i + 1) }.buttonStyle(.plain)
                        } else {
                            NavigationLink(value: it) {
                                PosterCard(item: it)
                                    .overlay(alignment: .bottom) {
                                        if let b = row.badge {
                                            Text(b).font(Theme.font(9, .bold)).foregroundColor(.white).frame(maxWidth: .infinity)
                                                .padding(.vertical, 3).background(Theme.red)
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

struct HeroView: View {
    let item: Item
    @EnvironmentObject var user: UserStore
    @EnvironmentObject var meta: MetaStore

    var body: some View {
        ZStack(alignment: .bottom) {
            NavigationLink(value: item) {
                Color.clear
                    .aspectRatio(0.72, contentMode: .fit)
                    .overlay(PosterImage(item: item, maxPixel: 900))
                    .overlay(LinearGradient(colors: [.clear, .clear, .black.opacity(0.9)], startPoint: .top, endPoint: .bottom))
            }
            .buttonStyle(.plain)

            VStack(spacing: 12) {
                Text(genreLine).font(Theme.font(12, .medium)).foregroundColor(.white.opacity(0.85)).lineLimit(1)
                HStack(spacing: 10) {
                    Button { PlayerLauncher.resume(item) } label: {
                        Label("Play", systemImage: "play.fill").font(Theme.font(15, .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 6).fill(.white)).foregroundColor(.black)
                    }
                    Button { user.toggleList(item.u) } label: {
                        Label("My List", systemImage: user.inList(item.u) ? "checkmark" : "plus").font(Theme.font(15, .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.22))).foregroundColor(.white)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.6), radius: 20, y: 10)
        .padding(.horizontal, 24)
    }

    var genreLine: String {
        let g = meta.of(item)?.g ?? []
        var parts = Array(g.prefix(3))
        if parts.isEmpty { parts = [item.cat?.name ?? "", item.y].filter { !$0.isEmpty } }
        return parts.joined(separator: "  •  ")
    }
}

/// Grid of posters that pages in as you scroll.
struct PosterGrid: View {
    let items: [Item]
    @State private var limit = 120

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 8)], spacing: 10) {
            ForEach(items.prefix(limit)) { it in
                NavigationLink(value: it) { PosterCard(item: it, width: nil) }.buttonStyle(.plain)
                    .onAppear { if it.u == items.prefix(limit).last?.u, limit < items.count { limit += 120 } }
            }
        }
        .padding(.horizontal, 12)
        .onChange(of: items.first?.u) { _ in limit = 120 }
    }
}
