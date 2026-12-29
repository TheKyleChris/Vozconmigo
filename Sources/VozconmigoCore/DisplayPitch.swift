import Foundation

public enum DisplaySpeed: String, CaseIterable, Sendable {
    case stable = "안정"
    case normal = "보통"
    case fast = "빠름"

    fileprivate var alpha: Double {
        switch self {
        case .stable: 0.18
        case .normal: 0.32
        case .fast: 0.55
        }
    }
}

// Consume every gated microphone frame, even when the UI polls in batches.
// Count 20 ms hops, not song timestamps (affected by tempo and looping).
public struct DisplayPitchStabilizer: Sendable {
    public private(set) var midi: Double?
    public private(set) var key: Int?
    public private(set) var keyboardBase = 48
    public private(set) var low: Double?
    public private(set) var high: Double?
    private var recent = [Double]()
    private var reliable = [Double]()
    private var missing = 0

    public init() {}

    // Only the readout has release grace. The graph always breaks at gaps.
    public mutating func update(_ raw: Frame, tuning: Tuning = Tuning(), speed: DisplaySpeed = .stable) -> Frame {
        guard let hz = raw.hz, hz > 0 else {
            reliable.removeAll(keepingCapacity: true)
            recent.removeAll(keepingCapacity: true)
            missing += 1
            if missing >= 10 {
                midi = nil
                key = nil
            }
            return raw
        }
        missing = 0
        let pitch = tuning.midi(hz)
        updateRange(pitch, confidence: raw.confidence, tuning: tuning)
        let value = smooth(pitch, speed: speed)
        midi = value
        if key.map({ abs(value - Double($0)) >= 0.62 }) ?? true {
            let note = Int(value.rounded())
            key = note
            if !(keyboardBase..<(keyboardBase + 36)).contains(note) {
                keyboardBase = (note / 12 - 1) * 12
            }
        }
        var point = raw
        point.hz = tuning.hz(value)
        return point
    }

    private mutating func smooth(_ pitch: Double, speed: DisplaySpeed) -> Double {
        let previous = recent.last
        recent.append(pitch)
        if recent.count > (speed == .stable ? 5 : 3) { recent.removeFirst() }
        guard let midi else { return pitch }
        if let previous, abs(previous - midi) >= 1.2, abs(pitch - midi) >= 1.2, abs(pitch - previous) <= 0.6 {
            recent = [previous, pitch]
            return (previous + pitch) / 2
        }
        guard recent.count >= 3 else { return midi }
        let sorted = recent.sorted()
        let median = (sorted[sorted.count / 2] + sorted[(sorted.count - 1) / 2]) / 2
        return midi + speed.alpha * (median - midi)
    }

    private mutating func updateRange(_ pitch: Double, confidence: Double, tuning: Tuning) {
        guard confidence >= 0.85 else {
            reliable.removeAll(keepingCapacity: true)
            return
        }
        reliable.append(pitch)
        if reliable.count > 6 { reliable.removeFirst() }
        guard reliable.count == 6 else { return }
        let sorted = reliable.sorted()
        guard sorted[5] - sorted[0] <= 0.8 else { return }
        let hz = tuning.hz((sorted[2] + sorted[3]) / 2)
        low = min(low ?? hz, hz)
        high = max(high ?? hz, hz)
    }
}
