import Foundation
import Combine

public struct HistEntry: Codable, Sendable { public var u: String; public var ts: Double; public var n: Int }
public struct NextRef: Codable, Hashable, Sendable { public var u: String; public var code: String; public var label: String
    public init(u: String, code: String, label: String) { self.u = u; self.code = code; self.label = label } }
public struct Prog: Codable, Sendable {
    public var t: String        // title (Item.u)
    public var pos: Double
    public var dur: Double
    public var ts: Double
    public var code: String
    public var label: String
    public var next: NextRef?
    public var done: Bool { dur > 0 && pos / dur > 0.93 }
}

public struct UserData: Codable, Sendable {
    public var hist: [HistEntry] = []
    public var prog: [String: Prog] = [:]     // by file URL
    public var list: [String] = []
    public var known: [String: Int] = [:]     // episode counts of followed series
    public var keepAudio: String?
    public var keepSub: String?
}

/// History, progress and My List; kept on the phone only.
@MainActor
public final class UserStore: ObservableObject {
    public static let shared = UserStore()
    @Published public private(set) var data: UserData = Store.read(UserData.self, "user.json") ?? UserData()
    private var saveTask: Task<Void, Never>?

    private func touch() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled else { return }
            Store.write(self.data, "user.json")
        }
    }
    public func flush() { Store.write(data, "user.json") }

    public func progress(file: String, title: String, pos: Double, dur: Double, code: String, label: String, next: NextRef?, started: Bool, epCount: Int) {
        let prev = data.prog[file]
        data.prog[file] = Prog(t: title, pos: pos, dur: dur > 0 ? dur : (prev?.dur ?? 0), ts: Date.ms, code: code, label: label, next: next ?? prev?.next)
        if let i = data.hist.firstIndex(where: { $0.u == title }) {
            data.hist[i].ts = Date.ms
            if started { data.hist[i].n += 1 }
        } else {
            data.hist.insert(HistEntry(u: title, ts: Date.ms, n: 1), at: 0)
        }
        data.hist.sort { $0.ts > $1.ts }
        if data.hist.count > 300 { data.hist = Array(data.hist.prefix(300)) }
        if epCount > 0 { data.known[title] = max(data.known[title] ?? 0, epCount) }
        if data.prog.count > 3000 {
            for k in data.prog.sorted(by: { $0.value.ts < $1.value.ts }).prefix(data.prog.count - 3000).map { $0.key } { data.prog[k] = nil }
        }
        touch()
    }

    public func inList(_ u: String) -> Bool { data.list.contains(u) }
    public func toggleList(_ u: String) {
        if let i = data.list.firstIndex(of: u) { data.list.remove(at: i) } else { data.list.insert(u, at: 0) }
        touch()
    }
    public func removeHistory(_ u: String) {
        data.hist.removeAll { $0.u == u }
        data.prog = data.prog.filter { $0.value.t != u }
        touch()
    }
    public func knownEpisodes(_ u: String, _ count: Int) { data.known[u] = count; touch() }
    public func setTrackPrefs(audio: String?, sub: String?) { data.keepAudio = audio; data.keepSub = sub; touch() }

    /// Progress entries of one title, by file.
    public func progress(of title: String) -> [String: Prog] { data.prog.filter { $0.value.t == title } }

    /// Where "Play"/"Resume" should start: the next episode after a finished one, or the last position.
    public func resumeTarget(title: String, files: [String]) -> (index: Int, pos: Double, resumed: Bool) {
        guard let (file, p) = data.prog.filter({ $0.value.t == title }).max(by: { $0.value.ts < $1.value.ts }) else { return (0, 0, false) }
        if p.done {
            if let n = p.next, let i = files.firstIndex(of: n.u) { return (i, 0, true) }
            return (files.firstIndex(of: file) ?? 0, 0, false)
        }
        if let i = files.firstIndex(of: file) { return (i, p.pos > 20 ? max(0, p.pos - 3) : 0, p.pos > 20) }
        return (0, 0, false)
    }
}
