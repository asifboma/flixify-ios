import Foundation

public struct ListEntry: Sendable, Hashable {
    public let n: String   // display name
    public let u: String   // absolute URL
    public let t: Double   // modified (ms since 1970)
    public let s: String   // size text
}

public struct Listing: Sendable {
    public var folders: [ListEntry] = []
    public var files: [ListEntry] = []
}

actor ListCache {
    private var map: [String: (at: Date, v: Listing)] = [:]
    func get(_ k: String, maxAge: TimeInterval) -> Listing? {
        guard let h = map[k], Date().timeIntervalSince(h.at) < maxAge else { return nil }
        return h.v
    }
    func put(_ k: String, _ v: Listing) {
        if map.count > 4000 { map.removeAll(keepingCapacity: true) }
        map[k] = (Date(), v)
    }
}

/// The DhakaFlix servers run h5ai; its folder pages are plain HTML tables.
public enum H5AI {
    static let row = Rx(#"<tr><td class="fb-i"><img[^>]*alt="([^"]*)"[^>]*/?></td><td class="fb-n"><a href="([^"]+)">([^<]*)</a></td><td class="fb-d">([^<]*)</td><td class="fb-s">([^<]*)</td></tr>"#)
    static let rxNumEnt = Rx(#"&#(x[0-9a-fA-F]+|\d+);"#)
    static let cache = ListCache()
    static let limiter = Limiter(8)

    public static let video = Rx(#"\.(mkv|mp4|avi|m4v|mov|wmv|ts|m2ts|mts|webm|flv|mpg|mpeg|vob|3gp|ogv|divx|rmvb|rm|asf)$"#, true)
    public static let image = Rx(#"\.(jpe?g|png|webp)$"#, true)
    public static let sub = Rx(#"\.(srt|ass|ssa|sub|vtt|smi)$"#, true)

    static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.timeZone = TimeZone(identifier: "Asia/Dhaka") // the servers are in Dhaka
        return f
    }()

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var t = s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#039;", with: "'").replacingOccurrences(of: "&#39;", with: "'")
        let ms = rxNumEnt.matches(t)
        for m in ms.reversed() {
            guard let g = m[1] else { continue }
            let code = g.hasPrefix("x") ? UInt32(g.dropFirst(), radix: 16) : UInt32(g)
            if let code, let sc = Unicode.Scalar(code) { t.replaceSubrange(m.start..<m.end, with: String(Character(sc))) }
        }
        return t.replacingOccurrences(of: "&amp;", with: "&")
    }

    static func resolve(_ href: String, _ base: URL) -> String? {
        if let u = URL(string: href, relativeTo: base) { return u.absoluteString }
        let enc = href.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? href
        return URL(string: enc, relativeTo: base)?.absoluteString
    }

    public static func parse(_ html: String, base: URL) -> Listing {
        var out = Listing()
        for m in row.matches(html) {
            let alt = m[1] ?? ""
            if alt == "folder-parent" { continue }
            guard let href = m[2], let u = resolve(decodeEntities(href), base) else { continue }
            let date = (m[4] ?? "").trimmed
            let t = date.isEmpty ? 0 : (dateFmt.date(from: date)?.timeIntervalSince1970 ?? 0) * 1000
            let e = ListEntry(n: decodeEntities(m[3] ?? ""), u: u, t: t, s: (m[5] ?? "").trimmed)
            if alt == "folder" { out.folders.append(e) } else { out.files.append(e) }
        }
        return out
    }

    /// Folder listing, cached for 10 minutes unless `fresh`.
    public static func list(_ url: String, fresh: Bool = false) async throws -> Listing {
        let key = url.hasSuffix("/") ? url : url + "/"
        if !fresh, let v = await cache.get(key, maxAge: 600) { return v }
        guard let u = URL(string: key) else { throw URLError(.badURL) }
        await limiter.acquire()
        var lastError: Error = URLError(.unknown)
        for _ in 0..<3 {
            do {
                let d = try await Net.data(u, session: Net.lan)
                await limiter.release()
                let v = parse(String(decoding: d, as: UTF8.self), base: u)
                await cache.put(key, v)
                return v
            } catch {
                lastError = error
                if (error as? URLError)?.code == .cancelled { break }
            }
        }
        await limiter.release()
        throw lastError
    }
}

/// gzip (.gz) decoding with the system's raw-DEFLATE decoder.
public enum Gzip {
    public static func decompress(_ data: Data) -> Data? {
        let b = [UInt8](data)
        guard b.count > 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { return nil }
        let flags = b[3]
        var i = 10
        if flags & 4 != 0 { guard i + 2 <= b.count else { return nil }; i += 2 + Int(b[i]) + Int(b[i + 1]) << 8 }
        if flags & 8 != 0 { while i < b.count && b[i] != 0 { i += 1 }; i += 1 }
        if flags & 16 != 0 { while i < b.count && b[i] != 0 { i += 1 }; i += 1 }
        if flags & 2 != 0 { i += 2 }
        guard i < b.count - 8 else { return nil }
        let body = data.subdata(in: (data.startIndex + i)..<(data.endIndex - 8))
        return try? (body as NSData).decompressed(using: .zlib) as Data
    }
}
