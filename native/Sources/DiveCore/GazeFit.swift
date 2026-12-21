import Foundation

/// Turns eye and head measurements into a place on the screen. Learned from the setup dots and then from the
/// owner's own clicks, because people look where they click. Kept as plain numbers.
public struct GazeFit: Codable, Equatable, Sendable {
    public let mean, scale: [Double]
    public let x, y: [Double]
    /// Typical miss, as a share of the screen width, measured on dots the fit had not seen.
    public let miss: Double
    public let display: UInt32

    public struct Sample: Codable, Sendable {
        public let dot: Int, at: SIMD2<Double>, features: [Double]
        public init(dot: Int, at: SIMD2<Double>, features: [Double]) { self.dot = dot; self.at = at; self.features = features }
    }

    /// The smallest change that counts for each measurement. During setup the head hardly moves. Without these limits
    /// its tiny movements looked important, and a small shift in the chair later threw the result across the screen.
    public static let least = [0.03, 0.02, 0.05, 0.06, 0.06, 0.08, 0.08, 0.08, 0.06, 0.06, 0.02]

    /// `aspect` is height divided by width, so the miss counts both directions alike.
    public static func learn(_ samples: [Sample], clicks: [Sample] = [], aspect: Double, display: UInt32) -> GazeFit? {
        let dots = Set(samples.map(\.dot))
        guard dots.count >= 6, let width = samples.first?.features.count, (samples + clicks).allSatisfy({ $0.features.count == width }), let all = solve(samples, clicks) else { return nil }
        var misses: [Double] = []
        for dot in dots {
            let held = samples.filter { $0.dot == dot }
            guard let fit = solve(samples.filter { $0.dot != dot }, clicks) else { return nil }
            let p = held.map { fit.point($0.features) }
            let x = p.map(\.x).reduce(0, +) / Double(p.count) - held[0].at.x, y = (p.map(\.y).reduce(0, +) / Double(p.count) - held[0].at.y) * aspect
            misses.append((x * x + y * y).squareRoot())
        }
        return GazeFit(mean: all.mean, scale: all.scale, x: all.x, y: all.y, miss: misses.sorted()[misses.count / 2], display: display)
    }

    /// 0 to 1 across and down the screen.
    public func point(_ f: [Double]) -> SIMD2<Double> {
        guard f.count == mean.count else { return [0.5, 0.5] }
        let z = [1] + f.indices.map { (f[$0] - mean[$0]) / scale[$0] }
        func at(_ w: [Double]) -> Double { min(1, max(0, zip(w, z).reduce(0) { $0 + $1.0 * $1.1 })) }
        return [at(x), at(y)]
    }

    /// The place the eyes rested on: the middle of the tightest group, so a glance on the way does not pull it off.
    public static func rest(_ points: [SIMD2<Double>]) -> SIMD2<Double>? {
        func far(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { let d = a - b; return (d * d).sum().squareRoot() }
        guard let middle = points.min(by: { a, b in points.reduce(0) { $0 + min(0.15, far(a, $1)) } < points.reduce(0) { $0 + min(0.15, far(b, $1)) } }) else { return nil }
        let near = points.filter { far($0, middle) < 0.08 }
        return near.reduce(SIMD2<Double>.zero, +) / Double(near.count)
    }

    /// Ridge regression: few dots, so large weights are held back. Each dot counts once, however many pictures it has.
    private static func solve(_ dots: [Sample], _ clicks: [Sample]) -> GazeFit? {
        let count = Dictionary(grouping: dots, by: \.dot).mapValues { Double($0.count) }
        // Newer clicks fit how the owner sits now.
        let s = dots.map { ($0, 1 / count[$0.dot]!) } + clicks.enumerated().map { ($1, 0.4 + 0.8 * Double($0 + 1) / Double(clicks.count)) }
        guard let width = s.first?.0.features.count else { return nil }
        let n = s.reduce(0) { $0 + $1.1 }
        let mean = (0..<width).map { i in s.reduce(0) { $0 + $1.0.features[i] * $1.1 } / n }
        let scale = (0..<width).map { i in max(width == least.count ? least[i] : 1e-6, (s.reduce(0) { $0 + pow($1.0.features[i] - mean[i], 2) * $1.1 } / n).squareRoot()) }
        let rows = s.map { r in [1] + (0..<width).map { (r.0.features[$0] - mean[$0]) / scale[$0] } }
        let k = width + 1
        func sum(_ value: (Int) -> Double) -> Double { s.indices.reduce(0) { $0 + value($1) * s[$1].1 } }
        var m = (0..<k).map { i in (0..<k).map { j in sum { rows[$0][i] * rows[$0][j] } + (i == j && i > 0 ? 0.02 * n : 0) }
            + [sum { rows[$0][i] * s[$0].0.at.x }, sum { rows[$0][i] * s[$0].0.at.y }] }
        for c in 0..<k {
            guard let p = (c..<k).max(by: { abs(m[$0][c]) < abs(m[$1][c]) }), abs(m[p][c]) > 1e-9 else { return nil }
            m.swapAt(c, p)
            for r in 0..<k where r != c {
                let f = m[r][c] / m[c][c]
                for j in c..<(k + 2) { m[r][j] -= f * m[c][j] }
            }
        }
        return GazeFit(mean: mean, scale: scale, x: (0..<k).map { m[$0][k] / m[$0][$0] }, y: (0..<k).map { m[$0][k + 1] / m[$0][$0] }, miss: 1, display: 0)
    }
}

/// Finds the middle of the iris from the dark pixels around a first guess. Looking across the whole screen moves it only
/// a few pixels, so a whole-pixel answer is too coarse.
public enum Iris {
    /// `light` is one byte per pixel, rows `stride` apart. `eye` is the eye's width in pixels. The answer is in pixels from the top left.
    public static func center(_ light: UnsafePointer<UInt8>, width: Int, height: Int, stride: Int, guess: SIMD2<Double>, eye: Double) -> SIMD2<Double>? {
        let r = eye * 0.24
        guard eye >= 12, guess.x - r * 2 > 1, guess.y - r * 2 > 1, guess.x + r * 2 < Double(width - 2), guess.y + r * 2 < Double(height - 2) else { return nil }
        var c = guess
        for _ in 0..<6 {
            let xs = Int(c.x - r)...Int(c.x + r), ys = Int(c.y - r * 0.8)...Int(c.y + r * 0.8)
            guard xs.lowerBound >= 0, ys.lowerBound >= 0, xs.upperBound < width, ys.upperBound < height else { return nil }
            var low = 255.0, total = 0.0, n = 0.0
            for y in ys { for x in xs { let v = Double(light[y * stride + x]); low = min(low, v); total += v; n += 1 } }
            let limit = low + (total / n - low) * 0.9
            guard limit - low > 4 else { return nil }
            var sum = SIMD2<Double>.zero, weight = 0.0
            for y in ys { for x in xs {
                let dx = Double(x) - c.x, dy = Double(y) - c.y, v = Double(light[y * stride + x])
                guard dx * dx + dy * dy <= r * r, v < limit else { continue }
                sum += SIMD2(Double(x), Double(y)) * (limit - v); weight += limit - v
            } }
            guard weight > 0 else { return nil }
            let new = sum / weight, moved = abs(new.x - c.x) + abs(new.y - c.y)
            c = new
            if moved < 0.02 { break }
        }
        return abs(c.x - guess.x) < r * 1.5 && abs(c.y - guess.y) < r * 1.2 ? c : nil
    }
}
