import SwiftUI
import Combine
import FlixCore

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// The app is portrait; the player switches to landscape for wide videos.
    static var orientationLock: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppDelegate.orientationLock
    }
}

@main
struct FlixifyApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var phase

    init() {
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 600 << 20)
        Theme.configureAppearance()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(Library.shared)
                .environmentObject(UserStore.shared)
                .environmentObject(MetaStore.shared)
                .environmentObject(Trending.shared)
                .preferredColorScheme(.dark)
                .task { await model.start() }
        }
        .onChange(of: phase) { p in
            if p == .active { model.foreground() }
            if p == .background { UserStore.shared.flush() }
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var rows: [Row] = []
    @Published var hero: Item?
    @Published var ready = false
    @Published var newEps: [(u: String, n: Int)] = []

    private var started = false
    private var computing = false
    private var pending = false
    private var bag = Set<AnyCancellable>()
    private var newEpsAt: Double = 0

    func start() async {
        guard !started else { return }
        started = true
        let b = Bundle.main
        await Library.shared.load(seed: b.url(forResource: "seed-index.json", withExtension: "gz"))
        Library.shared.seedPosters(b.url(forResource: "seed-posters.json", withExtension: "gz"))
        await MetaStore.shared.load(seed: b.url(forResource: "seed-meta.json", withExtension: "gz"))
        await refreshHome()
        ready = true
        observe()
        // check the servers for new uploads first, then trending and IMDb data for anything new
        Task {
            await Library.shared.maybeRefresh()
            self.enqueueMeta()
            await Trending.shared.refresh()
            await self.checkNewEpisodes()
        }
        enqueueMeta()
    }

    func foreground() {
        guard ready else { return }
        Task {
            await Library.shared.maybeRefresh()
            await Trending.shared.refresh()
            await checkNewEpisodes()
        }
    }

    private func observe() {
        Library.shared.$version.dropFirst().debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.scheduleHome(); self?.enqueueMeta() }.store(in: &bag)
        Trending.shared.$items.dropFirst().sink { [weak self] _ in self?.scheduleHome() }.store(in: &bag)
        UserStore.shared.$data.dropFirst().debounce(for: .seconds(1.5), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.scheduleHome() }.store(in: &bag)
        MetaStore.shared.$version.dropFirst().debounce(for: .seconds(8), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.scheduleHome() }.store(in: &bag)
    }

    func enqueueMeta() {
        let lib = Library.shared
        let watched = UserStore.shared.data.hist.compactMap { lib.byU[$0.u] }
        MetaStore.shared.enqueueMissing(lib.visible, priority: watched)
    }

    func ctx() -> RecsContext {
        let lib = Library.shared
        return RecsContext(items: lib.visible, byU: lib.byU, meta: MetaStore.shared.meta, trending: Trending.shared.items, newEps: newEps, user: UserStore.shared.data)
    }

    func scheduleHome() { Task { await refreshHome() } }

    func refreshHome() async {
        if computing { pending = true; return }
        computing = true
        let c = ctx()
        let r = await Task.detached(priority: .userInitiated) { Recs.home(c) }.value
        rows = r.rows
        if hero == nil || Library.shared.byU[hero!.u] == nil { hero = r.hero }
        computing = false
        if pending { pending = false; await refreshHome() }
    }

    /// New episodes of series you watch (checked every 15 minutes at most).
    func checkNewEpisodes() async {
        guard Date.ms - newEpsAt > 15 * 60_000 else { return }
        newEpsAt = Date.ms
        let lib = Library.shared, user = UserStore.shared
        let follow = user.data.hist.compactMap { lib.byU[$0.u] }.filter { $0.isSeries }.prefix(15)
        var out: [(u: String, n: Int)] = []
        for it in follow {
            guard let d = try? await lib.details(it.u) else { continue }
            let count = d.episodeCount
            if let known = user.data.known[it.u] {
                if count > known { out.append((it.u, count - known)) }
            } else {
                user.knownEpisodes(it.u, count)
            }
        }
        newEps = out
        scheduleHome()
    }

    func sawEpisodes(_ u: String, _ count: Int) {
        UserStore.shared.knownEpisodes(u, count)
        if newEps.contains(where: { $0.u == u }) { newEps.removeAll { $0.u == u }; scheduleHome() }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab = 0

    var body: some View {
        ZStack {
            if model.ready {
                TabView(selection: $tab) {
                    NavigationStack { HomeView().flixDestinations() }
                        .tabItem { Label("Home", systemImage: "house.fill") }.tag(0)
                    NavigationStack { BrowseView(cat: "all").flixDestinations() }
                        .tabItem { Label("Browse", systemImage: "square.grid.2x2.fill") }.tag(1)
                    NavigationStack { TrendingView().flixDestinations() }
                        .tabItem { Label("Trending", systemImage: "flame.fill") }.tag(2)
                    NavigationStack { SearchView().flixDestinations() }
                        .tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(3)
                    NavigationStack { MyListView().flixDestinations() }
                        .tabItem { Label("My List", systemImage: "bookmark.fill") }.tag(4)
                }
                .tint(.white)
                .transition(.opacity)
            } else {
                SplashView()
            }
        }
        .animation(.easeOut(duration: 0.35), value: model.ready)
    }
}

struct SplashView: View {
    @State private var pulse = false
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Text("FLIXIFY")
                .font(Theme.font(44, .heavy))
                .foregroundColor(Theme.red)
                .scaleEffect(pulse ? 1.04 : 0.98)
                .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
        }
        .onAppear { pulse = true }
    }
}

extension View {
    func flixDestinations() -> some View {
        navigationDestination(for: Item.self) { TitleView(item: $0) }
            .navigationDestination(for: RowLink.self) { link in
                switch link {
                case let .browse(cat, genre): BrowseView(cat: cat, genre: genre)
                case .list: MyListView()
                }
            }
    }
}
