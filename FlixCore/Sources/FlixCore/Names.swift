import Foundation

/// Folder/file names -> clean OTT-style titles, seasons and episodes.
/// A direct port of the PC app's lib/names.js; FlixCoreTests checks both give the same results.
public enum Names {
    // MARK: normalising
    static let rxQuote = Rx("['’`´]")
    static let rxNonWord = Rx("[^a-z0-9\\x{0980}-\\x{09FF}]+")
    static let rxSpaces = Rx(#"\s+"#)
    static let rxArticle = Rx("^(the|a|an) ")

    public static func norm(_ s: String) -> String {
        var view = String.UnicodeScalarView()
        for sc in s.decomposedStringWithCompatibilityMapping.unicodeScalars where !(0x300...0x36F).contains(sc.value) { view.append(sc) }
        var t = String(view).lowercased()
        t = t.replacingOccurrences(of: "&", with: " and ")
        t = rxQuote.replaceAll(t, "")
        t = rxNonWord.replaceAll(t, " ")
        return rxSpaces.replaceAll(t.trimmed, " ")
    }

    /// Matching key: normalised, leading article dropped.
    public static func key(_ s: String) -> String { rxArticle.replaceFirst(norm(s), "") }

    // MARK: titles (folder names)
    public struct ParsedName: Equatable { public let title: String; public let year: String; public let q: String }

    static let rxTitleYear = Rx(#"^(.*?)\s*[\(\[]\s*(?:TV\s*(?:Series|Mini[- ]?Series|Cartoon|Shows?|Documentary|Movie|Special|Program(?:me)?)|Mini[- ]?Series|TV Special|Web Series|Anime|Documentary|Shows?)?\s*((?:19|20)\d\d)"#, true)
    static let rxQualTail = Rx(#"\s*\b(480p|576p|720p|1080p|2160p|4K)\b.*$"#, true)
    static let rxNumbering = Rx(#"^\d{1,3}\.\s+(?=\S)"#)
    static let rxQual = Rx(#"\b(2160p|4K|1080p|720p|480p)\b"#, true)

    static func fixK(_ g: String) -> String { g.lowercased().hasSuffix("k") ? String(g.dropLast()) + "K" : g }

    public static func parseName(_ raw: String) -> ParsedName {
        var title = raw, year = ""
        if let m = rxTitleYear.match(raw), let t = m[1], !t.isEmpty {
            title = t
            year = m[2] ?? ""
        } else {
            title = rxQualTail.replaceFirst(raw, "")
        }
        title = rxNumbering.replaceFirst(title, "") // "057. 12th Fail" (IMDb Top 250 numbering)
        var q = ""
        if let m = rxQual.match(raw), let g = m[1] { q = fixK(g) }
        let t = title.trimmed
        return ParsedName(title: t.isEmpty ? raw : t, year: year, q: q)
    }

    static let rxMulti = Rx(#"multi[\s.-]*audio"#, true)
    static let rxDual = Rx(#"dual[\s.-]*audio"#, true)
    static let rxHindiDub = Rx(#"hindi[\s.-]*dub"#, true)
    static let rx4K = Rx(#"\b(2160p|4k|uhd)\b"#, true)
    static let rxHDR = Rx(#"\bHDR\b|dolby[\s.-]*vision|\bDV\b"#, true)
    static let rxCam = Rx(#"\bHDTC|HDTS|\bCAM\b|HQ[\s.-]*S-?Print|\bTC\b"#, true)

    public static func tagsOf(_ raw: String) -> [String] {
        var t: [String] = []
        if rxMulti.test(raw) { t.append("Multi Audio") } else if rxDual.test(raw) { t.append("Dual Audio") }
        if rxHindiDub.test(raw) { t.append("Hindi Dubbed") }
        if rx4K.test(raw) { t.append("4K") }
        if rxHDR.test(raw) { t.append("HDR") }
        if rxCam.test(raw) { t.append("Cam") }
        return t
    }

    static let rxTitleLike1 = Rx(#"\b(480p|576p|720p|1080p|2160p|4K|HDTC|HDTS|WEB-?DL|BluRay|WEBRip)\b"#, true)
    static let rxTitleLike2 = Rx(#"\((?:TV|Mini)[^)]*\d{4}"#, true)
    static let rxSeasonLike = Rx(#"^(season|series|s\d+|specials?|complete)\b"#, true)

    public static func titleLike(_ n: String) -> Bool { rxTitleLike1.test(n) || rxTitleLike2.test(n) }
    public static func seasonLike(_ n: String) -> Bool { rxSeasonLike.test(n.trimmed) }

    // MARK: seasons
    public struct SeasonInfo: Equatable { public let n: Int; public let label: String; public let sub: String }

    static let rxSeasonNum = Rx(#"\b(?:season|series|saison|staffel|s)[\s._-]*0*(\d{1,3})\b"#, true)
    static let rxParen = Rx(#"\(([^)]*[a-z][^)]*)\)"#, true)
    static let rxParenJunk = Rx(#"\d{3,4}p|audio|dub|esub"#, true)
    static let rxBrackets = Rx(#"\[[^\]]*\]"#)
    static let rxParenYearAudio = Rx(#"\((?:\d{4}|[^)]*(?:audio|dub|\d{3,4}p)[^)]*)\)"#, true)
    static let rxDots = Rx(#"[._]+"#)
    static let rxSpecial = Rx("special|ova|oad|extra|bonus|movie|film", true)

    public static func parseSeason(_ name: String) -> SeasonInfo {
        let parts = name.components(separatedBy: " / ")
        var n: Int? = nil
        var sub = ""
        var i = parts.count - 1
        while i >= 0 && n == nil {
            if let m = rxSeasonNum.match(parts[i]), let d = m[1] {
                n = Int(d)
                if let p = rxParen.match(parts[i]), let inner = p[1], !rxParenJunk.test(inner) { sub = inner.trimmed } // "(The Substitute Soul Reaper)"
            }
            i -= 1
        }
        var clean = rxBrackets.replaceAll(parts[parts.count - 1], "")
        clean = rxParenYearAudio.replaceAll(clean, "")
        clean = rxDots.replaceAll(clean, " ")
        clean = rxSpaces.replaceAll(clean, " ").trimmed
        if let n { return SeasonInfo(n: n, label: "Season \(n)", sub: sub) }
        if rxSpecial.test(name) { return SeasonInfo(n: 900, label: clean.isEmpty ? "Specials" : clean, sub: "") }
        return SeasonInfo(n: 800, label: clean.isEmpty ? "Episodes" : clean, sub: "")
    }

    // MARK: episodes
    public struct EpisodeInfo: Equatable { public let s: Int?; public let e: Int?; public let e2: Int?; public let title: String }

    static let rxStop = Rx(#"[\s._-]*(?:\b(?:2160p|4k|1080p|720p|576p|480p|360p|web[- .]?dl|webrip|web|bluray|blu-ray|brrip|bdrip|bd|hdrip|dvdrip|hdtv|x26[45]|h\.?26[45]|hevc|avc|10bit|8bit|aac\d?|ddp?\d?|dd5|atmos|amzn|nf|dsnp|hmax|atvp|hulu|pcok|esubs?|msubs?|multi|dual|hindi|english|complete|proper|repack|uncut|extended|internal|remaster(?:ed)?|org|hq)\b|[\[\(\{]).*$"#, true)
    static let rxJunkTitle = Rx(#"^(?:part|ep|episode|e)?\s*\d*$"#, true)
    static let rxEdgePunct = Rx(#"^[\s\-–—:|]+|[\s\-–—:|]+$"#)
    static let rxHasLetter = Rx("[a-z\\x{0980}-\\x{09FF}]", true)
    static let rxShortGroup = Rx(#"^-?\s*[a-z0-9]+$"#, true)

    static func cleanEpTitle(_ s: String, _ seriesKey: String) -> String {
        var t = rxStop.replaceFirst(s, "")
        t = rxDots.replaceAll(t, " ")
        t = rxEdgePunct.replaceAll(t, "")
        t = rxSpaces.replaceAll(t, " ").trimmed
        if t.isEmpty || rxJunkTitle.test(t) || !rxHasLetter.test(t) { return "" }
        if !seriesKey.isEmpty && key(t) == seriesKey { return "" }
        if rxShortGroup.test(t) && t.utf16.count <= 3 { return "" } // release group leftovers
        return t
    }

    static let rxExt = Rx(#"\.[a-z0-9]{2,4}$"#, true)
    static let rxSE = Rx(#"\bS(\d{1,3})[\s._-]*E(\d{1,4})(?:[\s._-]*-?[\s._-]*E(\d{1,4}))?"#, true)
    static let rxNxN = Rx(#"\b(\d{1,2})x(\d{2,3})\b"#)
    static let rxEpWord = Rx(#"\b(?:Ep|Episode|Epi)[\s._-]*(\d{1,4})\b"#, true)
    static let rxE = Rx(#"\bE(\d{2,4})\b"#)
    static let rxDash = Rx(#"\s-\s(\d{1,4})(?:v\d)?(?=[\s.\[(]|$)"#)
    static let rxLead = Rx(#"^(\d{1,3})(?=[\s._-])"#)
    static let rxPart = Rx(#"\bPart[\s._-]*(\d{1,2})\b"#, true)
    static let rxGroups = Rx(#"\[[^\]]*\]|\{[^}]*\}"#)

    public static func parseEpisode(_ file: String, _ seriesName: String? = nil) -> EpisodeInfo {
        let name = rxExt.replaceFirst(file, "")
        let series = seriesName ?? ""
        let sk = series.isEmpty ? "" : key(series)
        var s: Int? = nil, e: Int? = nil, e2: Int? = nil
        var m: RxMatch? = nil
        if let x = rxSE.match(name) { m = x; s = Int(x[1]!); e = Int(x[2]!); e2 = x[3].flatMap { Int($0) } }
        else if let x = rxNxN.match(name) { m = x; s = Int(x[1]!); e = Int(x[2]!) }
        else if let x = rxEpWord.match(name) { m = x; e = Int(x[1]!) }
        else if let x = rxE.match(name) { m = x; e = Int(x[1]!) }
        else if let x = rxDash.match(name) { m = x; e = Int(x[1]!) }
        else if let x = rxLead.match(name) { m = x; e = Int(x[1]!) }
        else if let x = rxPart.match(name) { m = x; e = Int(x[1]!) }
        let rest = m.map { String(name[$0.end...]) } ?? ""
        var title = cleanEpTitle(rest, sk)
        if e == nil {
            // no episode number: strip release-group brackets and the series name, keep the rest
            var t = rxGroups.replaceAll(name, " ")
            t = rxDots.replaceAll(t, " ")
            t = rxSpaces.replaceAll(t, " ").trimmed
            if !series.isEmpty {
                t = Rx("^" + NSRegularExpression.escapedPattern(for: series) + #"\b[\s:-]*"#, true).replaceFirst(t, "")
            }
            let c = cleanEpTitle(t, sk)
            title = !c.isEmpty ? c : (!t.isEmpty ? t : name)
        }
        return EpisodeInfo(s: s, e: e, e2: e2, title: title)
    }

    // MARK: versions ("1080p · WEB-DL · HEVC · Dual Audio")
    static let rxVQ = Rx(#"\b(2160p|4K|1080p|720p|576p|480p)\b"#, true)
    static let rxSrc = Rx(#"\b(WEB[- .]?DL|WEBRip|BluRay|Blu-Ray|BRRip|BDRip|HDRip|DVDRip|HDTV|HDTC|HDTS|CAM|HQ[ .-]?S-?Print|WEB)\b"#, true)
    static let rxWebDL = Rx(#"web[- .]?dl"#, true)
    static let rxWebOnly = Rx("^web$", true)
    static let rxBluRay = Rx("blu-?ray", true)
    static let rxHEVC = Rx(#"x265|hevc|h\.?265"#, true)
    static let rxAV1 = Rx(#"\bav1\b"#, true)
    static let rx10bit = Rx("10bit", true)
    static let rxFileExt = Rx(#"\.([a-z0-9]{2,4})$"#, true)

    public static func versionLabel(_ f: String) -> String {
        var out: [String] = []
        if let m = rxVQ.match(f), let g = m[1] { out.append(fixK(g)) }
        if let m = rxSrc.match(f), var g = m[1] {
            g = rxWebDL.replaceFirst(g, "WEB-DL")
            g = rxWebOnly.replaceFirst(g, "WEB-DL")
            g = rxBluRay.replaceFirst(g, "BluRay")
            out.append(g)
        }
        if rxHEVC.test(f) { out.append("HEVC") } else if rxAV1.test(f) { out.append("AV1") }
        if rx10bit.test(f) { out.append("10-bit") }
        if rxMulti.test(f) { out.append("Multi Audio") } else if rxDual.test(f) { out.append("Dual Audio") }
        if out.isEmpty, let m = rxFileExt.match(f), let e = m[1] { out.append(e.uppercased()) }
        return out.joined(separator: " · ")
    }

    // MARK: languages
    static let langs: [String: String] = [
        "eng": "English", "en": "English", "hin": "Hindi", "hi": "Hindi", "ben": "Bengali", "bn": "Bengali", "jpn": "Japanese", "ja": "Japanese",
        "kor": "Korean", "ko": "Korean", "tam": "Tamil", "tel": "Telugu", "mal": "Malayalam", "kan": "Kannada", "mar": "Marathi", "pan": "Punjabi",
        "guj": "Gujarati", "urd": "Urdu", "spa": "Spanish", "es": "Spanish", "fre": "French", "fra": "French", "fr": "French", "ger": "German",
        "deu": "German", "de": "German", "ita": "Italian", "it": "Italian", "por": "Portuguese", "pt": "Portuguese", "rus": "Russian", "ru": "Russian",
        "chi": "Chinese", "zho": "Chinese", "zh": "Chinese", "ara": "Arabic", "ar": "Arabic", "tur": "Turkish", "tr": "Turkish", "ind": "Indonesian",
        "may": "Malay", "msa": "Malay", "tha": "Thai", "vie": "Vietnamese", "pol": "Polish", "dut": "Dutch", "nld": "Dutch", "swe": "Swedish",
        "nor": "Norwegian", "dan": "Danish", "fin": "Finnish", "gre": "Greek", "ell": "Greek", "heb": "Hebrew", "per": "Persian", "fas": "Persian",
        "ukr": "Ukrainian", "cze": "Czech", "ces": "Czech", "hun": "Hungarian", "rum": "Romanian", "ron": "Romanian", "fil": "Filipino",
        "tgl": "Tagalog", "nep": "Nepali", "sin": "Sinhala", "und": "", "unk": "",
    ]

    public static func langName(_ code: String) -> String {
        let c = code.lowercased()
        if let l = langs[c] { return l }
        return c.isEmpty ? "" : c.uppercased()
    }
}
