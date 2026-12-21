import Foundation

/// Sites Dive can open or search directly, so it never has to find the address bar.
public enum Sites {
    private static let table: [String: (home: String, search: String)] = [
        "google": ("https://www.google.com/", "https://www.google.com/search?q="),
        "youtube": ("https://www.youtube.com/", "https://www.youtube.com/results?search_query="),
        "instagram": ("https://www.instagram.com/", "https://www.instagram.com/explore/search/keyword/?q="),
        "wikipedia": ("https://en.wikipedia.org/", "https://en.wikipedia.org/w/index.php?search="),
        "reddit": ("https://www.reddit.com/", "https://www.reddit.com/search/?q="),
        "github": ("https://github.com/", "https://github.com/search?q="),
        "amazon": ("https://www.amazon.com/", "https://www.amazon.com/s?k="),
        "linkedin": ("https://www.linkedin.com/", "https://www.linkedin.com/search/results/all/?keywords="),
        "x": ("https://x.com/", "https://x.com/search?q="),
        "tiktok": ("https://www.tiktok.com/", "https://www.tiktok.com/search?q="),
        "facebook": ("https://www.facebook.com/", "https://www.facebook.com/search/top?q="),
        "gmail": ("https://mail.google.com/", "https://mail.google.com/mail/u/0/#search/"),
        // Opens inside the Spotify app.
        "spotify": ("spotify:home", "spotify:search:"),
        "maps": ("https://www.google.com/maps", "https://www.google.com/maps/search/"),
    ]
    private static let alias = ["twitter": "x", "google maps": "maps", "you tube": "youtube", "insta": "instagram", "git hub": "github",
                                "linked in": "linkedin", "web": "google", "the web": "google", "internet": "google", "the internet": "google", "online": "google"]

    /// A known site name, or a plain domain such as example.com. Never a path or a full link.
    public static func name(_ raw: String) -> String? {
        let s = raw.lowercased().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " dot ", with: ".")
        let known = alias[s] ?? s
        if table[known] != nil { return known }
        let bare = known.hasPrefix("www.") ? String(known.dropFirst(4)) : known
        if bare.hasSuffix(".com"), table[String(bare.dropLast(4))] != nil { return String(bare.dropLast(4)) }
        return known.range(of: #"^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$"#, options: .regularExpression) != nil ? known : nil
    }

    public static func url(_ site: String, _ query: String) -> URL? {
        guard let site = name(site) else { return nil }
        guard let entry = table[site] else { return query.isEmpty ? URL(string: "https://\(site)/") : nil }
        if query.isEmpty { return URL(string: entry.home) }
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return query.addingPercentEncoding(withAllowedCharacters: plain).flatMap { URL(string: entry.search + $0) }
    }

    /// Direct requests, with no model call. Longer tasks return nil.
    static func match(_ text: String) -> Step? {
        func groups(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: "(?i)^" + pattern + "$"),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
        func step(_ site: String, _ query: String) -> Step? {
            guard let site = name(site) else { return nil }
            let long = query.range(of: #"(?i)\b(then|and (click|open|play|send|type|scroll|go|find|select|press|show|tell|read|like|follow|message))\b"#, options: .regularExpression) != nil
            return long || url(site, query) == nil ? nil : .web(site, query)
        }
        if let g = groups(#"(?:search|find|look up) (?:on |in )?(.+?) for (.+)"#), let s = step(g[0], g[1]) { return s }
        if let g = groups(#"(?:search|find|look up) (?:for )?(.+) (?:on|in) (.+?)"#), let s = step(g[1], g[0]) { return s }
        if let g = groups(#"(?:open|open up|launch|go to) (.+?)(?:,? and|,? then|, and then| and then|,) (?:search|look up|find)(?: for)? (.+)"#), let s = step(g[0], g[1]) { return s }
        if let g = groups(#"(?:search|go to|visit|open|open up|launch) (?:on |in )?(.+)"#), let s = step(g[0], "") { return s }
        if let g = groups(#"google (.+)"#), name(text) == nil, let s = step("google", g[0]) { return s }
        return nil
    }
}
