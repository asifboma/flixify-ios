import SwiftUI
import FlixCore

struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var lib: Library
    @State private var showStatus = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if lib.offline {
                    Label("Can't reach the DhakaFlix servers. Connect to your DhakaFlix-enabled Wi-Fi; showing the last saved library.", systemImage: "wifi.exclamationmark")
                        .font(Theme.font(12, .medium)).foregroundColor(.white)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.25)))
                        .padding(.horizontal, 16)
                }
                if lib.crawl.running && lib.items.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView(value: Double(lib.crawl.done), total: Double(max(lib.crawl.total, 1))).tint(Theme.red)
                        Text("Building your library… \(lib.crawl.label)").font(Theme.font(13)).foregroundColor(Theme.dim)
                    }
                    .padding(24)
                }
                if let hero = model.hero { HeroView(item: hero).padding(.top, 6) }
                ForEach(model.rows) { row in RowView(row: row) }
                Color.clear.frame(height: 24)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .refreshable {
            await lib.quickScan().value
            await Trending.shared.refresh()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Text("FLIXIFY").font(Theme.font(22, .heavy)).foregroundColor(Theme.red)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showStatus = true } label: {
                    HStack(spacing: 6) {
                        if lib.scanning || lib.crawl.running { ProgressView().scaleEffect(0.7) }
                        Circle().fill(lib.offline ? Color.orange : Color.green).frame(width: 7, height: 7)
                        Text("\(lib.visible.count)").font(Theme.font(12, .medium)).foregroundColor(Theme.dim)
                    }
                }
            }
        }
        .sheet(isPresented: $showStatus) { LibraryStatusView() }
    }
}

struct LibraryStatusView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var meta: MetaStore
    @EnvironmentObject var trending: Trending
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Library") {
                    row("Titles", "\(lib.visible.count)")
                    row("Files hidden as extra copies", "\(lib.items.count - lib.visible.count)")
                    row("Checked for uploads", lib.scanning ? "checking…" : agoText(lib.lastScan))
                    if lib.lastAdded > 0 { row("New in last check", "\(lib.lastAdded)") }
                    row("Full scan", lib.crawl.running ? "\(lib.crawl.done)/\(lib.crawl.total) \(lib.crawl.label)" : agoText(lib.builtAt))
                    row("Servers", lib.offline ? "not reachable" : "online")
                }
                Section("Data") {
                    row("Titles matched with IMDb", "\(meta.matched)")
                    row("Trending updated", trending.running ? "updating…" : agoText(trending.at))
                }
                Section {
                    Button("Check for new uploads") { lib.quickScan() }
                    Button("Refresh trending") { Task { await trending.refresh(force: true) } }
                    Button("Rescan the whole library") { lib.buildIndex() }.disabled(lib.crawl.running)
                } footer: {
                    Text("Flixify checks the servers for new uploads every time you open it. A full rescan runs weekly and takes a few minutes.")
                }
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k); Spacer(); Text(v).foregroundColor(Theme.dim) }.font(Theme.font(14))
    }
}
