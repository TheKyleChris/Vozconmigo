import Foundation

public enum DisplaySpeed: String, CaseIterable, Sendable {
    case stable = "안정"
    case normal = "보통"
    case fast = "빠름"

    fileprivate var alpha: Double {
        switch self {
        case .stable: 0.25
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
        recent.append(pitch)
        let limit = speed == .stable ? 10 : 3
        if recent.count > limit { recent.removeFirst(recent.count - limit) }
        guard let midi else { return pitch }

        if let jump = confirmedChange(to: pitch, from: midi, speed: speed) {
            return jump
        }
        guard recent.count >= 3 else { return midi }
        let center: Double
        if speed == .stable {
            // Average roughly one vibrato cycle in semitones. Exclude unconfirmed
            // jumps so even a short octave error can't pull the needle away.
            let local = recent.filter { abs($0 - midi) < 1.6 }
            // A fast continuous slide can move through the entire window.
            guard !local.isEmpty else { return recent.suffix(3).sorted()[1] }
            center = local.reduce(0, +) / Double(local.count)
        } else {
            center = recent.sorted()[1]
        }
        return midi + speed.alpha * (center - midi)
    }

    // Bypass the average on a new note. Give a possible octave error one
    // extra hop, and require a tighter cluster for a small step near vibrato.
    private mutating func confirmedChange(to pitch: Double, from previous: Double, speed: DisplaySpeed) -> Double? {
        let distance = abs(pitch - previous)
        let required: Int
        if speed != .stable {
            guard distance >= 1.2, recent.count >= 2, abs(recent[recent.count - 2] - previous) >= 1.2 else {
                return nil
            }
            required = 2
        } else if abs(distance - 12) < 1 {
            required = 3
        } else if distance >= 1.6 {
            required = 2
        } else if distance >= 0.75 {
            required = 4
        } else {
            return nil
        }
        let tail = recent.suffix(required)
        let tolerance = required == 4 ? 0.25 : 0.6
        guard tail.count == required, tail.allSatisfy({ abs($0 - pitch) <= tolerance }) else { return nil }
        recent = Array(tail)
        return tail.reduce(0, +) / Double(required)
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

// Keep the graph still when the midpoint hovers around a rounding boundary.
// Reframe if the voice or the guide approaches an edge, or the range shrinks.
struct PitchPlotScale: Equatable {
    let center: Double
    let extent: Double

    init(low: Double, high: Double, previous: PitchPlotScale? = nil) {
        let midpoint = (low + high) / 2
        let fit = max(7, ceil((high - low) / 2) + 2)
        if let previous, abs(midpoint - previous.center) < 2,
            low >= previous.center - previous.extent + 1, high <= previous.center + previous.extent - 1,
            fit >= previous.extent - 1
        {
            self = previous
        } else {
            center = midpoint.rounded()
            extent = fit
        }
    }
}
