import Foundation

/// NSRegularExpression with JavaScript-like helpers, so the PC app's parsing rules port 1:1.
public struct Rx: @unchecked Sendable {
    public let re: NSRegularExpression

    public init(_ pattern: String, _ caseInsensitive: Bool = false) {
        // swiftlint:disable:next force_try
        re = try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    @inline(__always) static func all(_ s: String) -> NSRange { NSRange(s.startIndex..<s.endIndex, in: s) }

    public func test(_ s: String) -> Bool { re.firstMatch(in: s, options: [], range: Rx.all(s)) != nil }

    public func match(_ s: String) -> RxMatch? {
        guard let m = re.firstMatch(in: s, options: [], range: Rx.all(s)) else { return nil }
        return RxMatch(m, in: s)
    }

    public func matches(_ s: String) -> [RxMatch] {
        re.matches(in: s, options: [], range: Rx.all(s)).map { RxMatch($0, in: s) }
    }

    /// Replace every match (JS `/g`). `with` is literal text.
    public func replaceAll(_ s: String, _ with: String) -> String {
        re.stringByReplacingMatches(in: s, options: [], range: Rx.all(s), withTemplate: NSRegularExpression.escapedTemplate(for: with))
    }

    /// Replace the first match only (JS without `/g`).
    public func replaceFirst(_ s: String, _ with: String) -> String {
        guard let m = re.firstMatch(in: s, options: [], range: Rx.all(s)), let r = Range(m.range, in: s) else { return s }
        return s.replacingCharacters(in: r, with: with)
    }
}

public struct RxMatch {
    public let groups: [String?]
    public let start: String.Index
    public let end: String.Index

    init(_ m: NSTextCheckingResult, in s: String) {
        groups = (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } }
        let r = Range(m.range, in: s)!
        start = r.lowerBound
        end = r.upperBound
    }

    public subscript(_ i: Int) -> String? { i < groups.count ? groups[i] : nil }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
