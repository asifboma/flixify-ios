import Foundation

/// Caps how many requests run at once.
public actor Limiter {
    private let max: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(_ max: Int) { self.max = max }

    public func acquire() async {
        if active < max { active += 1; return }
        await withCheckedContinuation { waiters.append($0) } // the slot is handed over by release()
    }

    public func release() {
        if waiters.isEmpty { active -= 1 } else { waiters.removeFirst().resume() }
    }
}

public enum Net {
    public static let browserUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// DhakaFlix servers on the LAN: no caching, short timeouts.
    public static let lan: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.httpMaximumConnectionsPerHost = 8
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    /// Internet APIs (IMDb, Cinemeta, trending sources).
    public static let web: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: c)
    }()

    public static func data(_ url: URL, headers: [String: String] = [:], session: URLSession = web) async throws -> Data {
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (d, r) = try await session.data(for: req)
        if let h = r as? HTTPURLResponse, h.statusCode >= 400 { throw URLError(.badServerResponse) }
        return d
    }

    public static func text(_ url: URL, headers: [String: String] = [:], session: URLSession = web) async throws -> String {
        String(decoding: try await data(url, headers: headers, session: session), as: UTF8.self)
    }

    public static func json(_ url: URL, headers: [String: String] = [:]) async throws -> Any {
        try JSONSerialization.jsonObject(with: try await data(url, headers: headers))
    }

    /// encodeURIComponent
    public static func component(_ s: String) -> String {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-_.!~*'()")
        // alphanumerics includes non-ASCII letters; restrict to ASCII
        set = set.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127)))
        return s.addingPercentEncoding(withAllowedCharacters: set) ?? s
    }
}

/// Where the app keeps its files (Application Support/Flixify).
public enum Store {
    public static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Flixify", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    public static func url(_ name: String) -> URL { dir.appendingPathComponent(name) }

    public static func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let d = try? Data(contentsOf: url(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    public static func write<T: Encodable>(_ value: T, _ name: String) {
        guard let d = try? JSONEncoder().encode(value) else { return }
        let dest = url(name)
        DispatchQueue.global(qos: .utility).async { try? d.write(to: dest, options: .atomic) }
    }
}

public extension Date {
    static var ms: Double { Date().timeIntervalSince1970 * 1000 }
}
