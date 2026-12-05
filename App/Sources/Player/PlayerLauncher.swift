import UIKit
import FlixCore

struct PlayEntry: Hashable {
    let u: String
    let title: String
    let code: String
    let label: String
    let subs: [SubFile]
    let epCount: Int
}

@MainActor
enum PlayerLauncher {
    /// Every episode in order for a series; the chosen (or best) version for a movie.
    static func entries(item: Item, details d: TitleDetails, version: Version? = nil) -> [PlayEntry] {
        if d.kind == .series {
            let all = d.allEpisodes
            return all.map { PlayEntry(u: $0.u, title: item.n, code: $0.code, label: $0.label, subs: $0.subs, epCount: all.count) }
        }
        let vs = version.map { [$0] } ?? Array(d.versions.prefix(1))
        return vs.map { PlayEntry(u: $0.u, title: item.n, code: "", label: $0.label, subs: $0.subs, epCount: 0) }
    }

    /// Play / Resume: continues where you stopped (or the next episode), else starts from the top.
    static func resume(_ item: Item, details: TitleDetails? = nil) {
        Task {
            var d = details
            if d == nil { d = try? await Library.shared.details(item.u) }
            guard let d else {
                alert("Can't reach the server", "Connect to your DhakaFlix-enabled Wi-Fi and try again.")
                return
            }
            let user = UserStore.shared
            if d.kind == .movie {
                // continue the version you were watching, if any
                let mine = user.progress(of: item.u)
                let last = mine.max { $0.value.ts < $1.value.ts }
                let v = last.flatMap { l in d.versions.first { $0.u == l.key } } ?? d.versions.first
                guard let v else { alert("Nothing to play", "No video files were found in this folder."); return }
                let p = last.flatMap { $0.key == v.u ? $0.value : nil }
                play(item: item, entries: entries(item: item, details: d, version: v), index: 0, start: p.map { $0.done ? 0 : max(0, $0.pos - 3) } ?? 0)
            } else {
                let all = entries(item: item, details: d)
                guard !all.isEmpty else { alert("Nothing to play", "No episodes were found in this folder."); return }
                let r = user.resumeTarget(title: item.u, files: all.map(\.u))
                play(item: item, entries: all, index: r.index, start: r.pos)
            }
        }
    }

    static func play(item: Item, entries: [PlayEntry], index: Int, start: Double) {
        guard !entries.isEmpty, let top = topController() else { return }
        let vc = PlayerViewController(item: item, entries: entries, index: min(index, entries.count - 1), start: start)
        vc.modalPresentationStyle = .fullScreen
        AppDelegate.orientationLock = .allButUpsideDown
        top.present(vc, animated: true)
    }

    static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var vc = scene?.windows.first { $0.isKeyWindow }?.rootViewController ?? scene?.windows.first?.rootViewController
        while let p = vc?.presentedViewController { vc = p }
        return vc
    }

    static func alert(_ title: String, _ message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        topController()?.present(a, animated: true)
    }
}
