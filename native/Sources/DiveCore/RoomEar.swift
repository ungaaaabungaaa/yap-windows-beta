import Foundation

/// Finds where speech starts and pauses in a room that is not silent. The floor is the quietest
/// moment of the last three seconds, so a fan or a video that starts mid-sentence raises it too.
public struct RoomEar: Sendable {
    public enum Edge: Equatable, Sendable { case began, ended }
    public private(set) var voiced = false
    public private(set) var onset: Double?
    public private(set) var lastVoice: Double?
    public private(set) var quiet = 0.0
    private var recent: [Float] = []      // 50 ms averages
    private var sum: Float = 0, parts = 0
    private var above = 0.0
    private var loudest: Float = 0
    public init() {}

    public var floor: Float { recent.min() ?? 0 }

    /// One window of about 10 ms.
    public mutating func hear(_ level: Float, seconds: Double, end: Double) -> Edge? {
        sum += level; parts += 1
        if parts == 5 {
            recent.append(sum / 5); sum = 0; parts = 0
            if recent.count > 60 { recent.removeFirst() }
        }
        guard recent.count >= 4 else { return nil }   // the first 0.2 s only learn the room
        loudest = max(level, loudest * 0.998)
        let line = voiced ? max(0.0025, floor * 1.8, loudest * 0.1) : max(0.006, floor * 3)
        if level >= line {
            above += seconds; quiet = voiced ? 0 : quiet; lastVoice = voiced ? end : lastVoice
            if !voiced, above >= 0.039 {
                voiced = true; quiet = 0; lastVoice = end; onset = end - above; loudest = level
                return .began
            }
        } else {
            above = 0; quiet += seconds
            if voiced, quiet >= 0.119 { voiced = false; return .ended }
        }
        return nil
    }
}
