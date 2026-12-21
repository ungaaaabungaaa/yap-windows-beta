import Foundation

/// Shortens a reply to about `words` words for the small overlay, as a fallback when the AI writes too much.
/// It never cuts the end silently: the middle goes, on word boundaries, and a final question stays whole.
public func fits(_ text: String, words limit: Int = 15) -> String {
    let all = text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard limit > 2, all.count > limit else { return text }
    // The last sentence, when it asks something, is what the owner must answer: keep all of it.
    var tail: [String] = []
    if all.last?.hasSuffix("?") == true {
        var i = all.count - 1
        while i > 0, !all[i - 1].hasSuffix("."), !all[i - 1].hasSuffix("!"), !all[i - 1].hasSuffix("?") { i -= 1 }
        tail = Array(all[i...])
    }
    if tail.isEmpty { tail = Array(all.suffix(max(1, limit / 3))) }
    let headCount = max(1, limit - tail.count)
    guard headCount + tail.count < all.count else { return text }
    return (all.prefix(headCount) + ["…"] + tail).joined(separator: " ")
}
