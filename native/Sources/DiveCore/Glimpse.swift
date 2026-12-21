import CoreGraphics
import Foundation

/// One picture of a window or a screen, taken only when a request needs to see.
/// The size limit and JPEG quality started from Freefall's capture (MIT). 1200 and 0.6 read the same text and found the same
/// places as 1280 and 0.7 in a test with real window pictures, with about 12% fewer picture tokens and a quarter fewer bytes.
public struct Glimpse: Sendable {
    public static let longest = 1200.0, quality = 0.6
    /// Each request can ask for this many.
    public static let most = 8
    public let jpeg: Data
    public let width, height: Int
    /// The part of the desktop it shows, in points.
    public let area: CGRect
    /// The whole screen, so a place in it can belong to any app.
    public let whole: Bool
    public init(jpeg: Data, width: Int, height: Int, area: CGRect, whole: Bool) {
        self.jpeg = jpeg; self.width = width; self.height = height; self.area = area; self.whole = whole
    }

    /// Small windows get more pixels so their text stays readable, and nothing gets longer than the limit.
    public static func size(_ area: CGRect) -> (width: Int, height: Int) {
        let scale = min(2, longest / max(area.width, area.height, 1))
        return (max(1, Int((area.width * scale).rounded())), max(1, Int((area.height * scale).rounded())))
    }

    /// A place in the picture as a place on the desktop. Nil outside the picture.
    public func place(_ x: Int, _ y: Int) -> CGPoint? {
        guard (0..<width).contains(x), (0..<height).contains(y) else { return nil }
        return CGPoint(x: area.minX + (Double(x) + 0.5) * area.width / Double(width), y: area.minY + (Double(y) + 0.5) * area.height / Double(height))
    }

    var base64: String { jpeg.base64EncodedString() }
    var link: String { "data:image/jpeg;base64," + base64 }
}

/// Open windows with their places, front to back. This needs no picture and no extra permission.
public struct Place: Equatable, Sendable {
    public let app: String, rect: CGRect, pid: Int32, id: Int
    public init(app: String, rect: CGRect, pid: Int32, id: Int = 0) { self.app = app; self.rect = rect; self.pid = pid; self.id = id }

    /// The window that shows at a point. `all` is front to back.
    public static func top(_ point: CGPoint, _ all: [Place]) -> Place? { all.first { $0.rect.contains(point) } }

    /// Words about where things are. The window list costs about 15 tokens per window, so other requests go without it.
    public static func asked(_ words: String) -> Bool {
        words.range(of: #"(?i)\b(windows?|above|below|beneath|underneath|behind|beside|next to|on top|(top|bottom|left|right|upper|lower|other)[ -]?(hand )?(side|corner|half|one|app|window|screen)|on the (left|right)|to the (left|right)|(which|what) apps?|(apps?|everything|all) (that are |that is )?(open|running|visible)|open apps|on (my|the) screen|monitor|desktop)\b"#, options: .regularExpression) != nil
    }

    /// Words that point at one window. General words such as "windows" or "desktop" do not.
    static func pointed(_ words: String) -> Bool {
        words.range(of: #"(?i)\b((window|app) ?(is|that is|that's)? ?(above|below|beneath|underneath|under|behind|beside|next to|on top|(on|to|at|in) the (far )?(left|right|top|bottom|upper|lower))|(top|bottom|left|right|upper|lower|other)[ -]?(hand |most )?(app|window))\b"#, options: .regularExpression) != nil
    }

    static func lines(_ all: [Place], screens: [CGRect]) -> String {
        func n(_ v: CGFloat) -> String { String(Int(v.rounded())) }
        let rows = all.enumerated().map { i, p in "\(i + 1) \(Prompt.quote(p.app, 40)) left \(n(p.rect.minX)) top \(n(p.rect.minY)) width \(n(p.rect.width)) height \(n(p.rect.height))" }
        let size = screens.map { "left \(n($0.minX)) top \(n($0.minY)) width \(n($0.width)) height \(n($0.height))" }.joined(separator: " and ")
        return "\nOpen windows, front to back (a smaller top is higher up; screen: \(size)):\n" + (rows.isEmpty ? "(none)" : rows.joined(separator: "\n"))
    }
}
