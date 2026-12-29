import Accelerate
import Foundation

public enum Notation: String, CaseIterable, Sendable {
    case korean = "한국식"
    case international = "국제식"
    case both = "동시 표시"
}
public struct Tuning: Sendable {
    public var notation: Notation
    public var flats: Bool
    public let a4: Double
    public init(_ notation: Notation = .korean, flats: Bool = false, a4: Double = 440) {
        self.notation = notation
        self.flats = flats
        self.a4 = min(446, max(432, a4))
    }
    public func midi(_ hz: Double) -> Double { 69 + 12 * log2(hz / a4) }
    public func hz(_ midi: Double) -> Double { a4 * exp2((midi - 69) / 12) }
    public func name(_ note: Int) -> String {
        let pc = (note % 12 + 12) % 12
        let octave = (note - pc) / 12 - 1
        let base = [0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6][pc]
        let accidental = [1, 3, 6, 8, 10].contains(pc)
        let index = base + (accidental && flats ? 1 : 0)
        let suffix = accidental ? (flats ? "♭" : "#") : ""
        let ko = "\(octave - 2)옥타브 " + ["도", "레", "미", "파", "솔", "라", "시"][index] + suffix
        let en = ["C", "D", "E", "F", "G", "A", "B"][index] + suffix + String(octave)
        switch notation {
        case .korean: return ko
        case .international: return en
        case .both: return ko + " · " + en
        }
    }
}

public struct Frame: Sendable, Equatable {
    public var time: Double
    public var hz: Double?
    public var confidence: Double
    public var db: Double
    public init(_ time: Double, _ hz: Double?, confidence: Double = 1, db: Double = -30) {
        self.time = time
        self.hz = hz
        self.confidence = confidence
        self.db = db
    }
}

// One instance per sequential stream. A nil frequency is an explicit abstention.
public protocol PitchEngine: AnyObject {
    func analyze(_ samples: [Float], rate: Double, time: Double) -> Frame
    func reset()
}

public final class MPM: PitchEngine {
    private var last: Double?
    private var pending = false
    public init() {}
    public func reset() {
        last = nil
        pending = false
    }

    // A changing pitch loses more correlation over a full period than a
    // half period. Independently measure coherent energy at the proposed
    // fundamental with a Hann-weighted quadrature projection. This taper is
    // only for harmonic evidence, not for NSDF peak or lag estimation.
    fileprivate static func amplitude(_ samples: [Float], lag: Double) -> Double {
        let theta = 2 * Double.pi / lag
        let c = cos(theta)
        let s = sin(theta)
        let step = 2 * Double.pi / Double(samples.count)
        let cw = cos(step)
        let sw = sin(step)
        var re = 0.0
        var im = 0.0
        var a = 1.0
        var b = 0.0
        var u = 1.0
        var v = 0.0
        for sample in samples {
            let z = Double(sample) * (1 - u)
            re += z * a
            im += z * b
            (a, b) = (a * c - b * s, b * c + a * s)
            (u, v) = (u * cw - v * sw, v * cw + u * sw)
        }
        return 2 * hypot(re, im) / Double(samples.count)
    }

    public func analyze(_ samples: [Float], rate: Double, time: Double) -> Frame {
        let n = samples.count
        var result = Frame(time, nil, confidence: 0, db: -120)
        guard (4000...768000).contains(rate), n >= Int(rate / 40) else {
            reset()
            return result
        }
        // Constant subtraction only. No phase-shifting high-pass or window taper.
        let x = vDSP.add(-vDSP.mean(samples), samples)
        let rms = Double(vDSP.rootMeanSquare(x))
        result.db = 20 * log10(max(rms, 1e-6))
        guard rms.isFinite, result.db > -58 else {
            reset()
            return result
        }
        let lo = max(2, Int(rate / 1500) - 1)
        let hi = min(n - 2, Int(ceil(rate / 50)) + 2)
        var nsdf = [Double](repeating: 0, count: hi + 2)
        // NSDF denominator updates in O(1). vDSP uses contiguous, vectorized dot products.
        x.withUnsafeBufferPointer { buf in
            let p = buf.baseAddress!
            var energy = 2 * rms * rms * Double(n)
            for k in 0...hi + 1 {
                if k > 0 { energy -= Double(p[k - 1] * p[k - 1] + p[n - k] * p[n - k]) }
                if k < lo - 1 { continue }
                var r: Float = 0
                vDSP_dotpr(p, 1, p + k, 1, &r, vDSP_Length(n - k))
                nsdf[k] = 2 * Double(r) / max(energy, 1e-12)
            }
        }
        var peaks = [(lag: Double, value: Double)]()
        for k in lo...hi {
            let a = nsdf[k - 1]
            let b = nsdf[k]
            let c = nsdf[k + 1]
            guard b > 0.60, a < b, b >= c else { continue }
            let d = 0.5 * (a - c) / (a - 2 * b + c)
            let lag = Double(k) + d
            guard rate / lag >= 49.85, rate / lag <= 1505 else { continue }
            peaks.append((lag, min(1, b + 0.25 * (c - a) * d)))
        }
        guard let best = peaks.map(\.value).max(), best >= 0.78,
            var peak = peaks.first(where: { $0.value >= best - 0.032 })
        else {
            reset()
            return result
        }
        // A weak odd harmonic breaks half-period symmetry. For a true upper
        // octave the double-period peak has no meaningful extra energy.
        if let lower = peaks.first(where: { abs($0.lag / peak.lag - 2) < 0.045 }) {
            let evidence = Self.amplitude(x, lag: lower.lag) / rms
            let wasLower = last.map { abs(log2(rate / lower.lag / $0)) < 0.07 } ?? false
            if lower.value - peak.value > 0.006 || evidence > (wasLower ? 0.036 : 0.055) {
                peak = lower
            }
        }
        let f = rate / peak.lag
        if let last, abs(abs(log2(f / last)) - 1) < 0.07, !pending,
            let old = peaks.first(where: { abs(log2(rate / $0.lag / last)) < 0.07 }),
            abs(peak.value - old.value) < 0.035
        {
            pending = true
            // Do not fabricate a pitch when the transition is ambiguous.
            result.confidence = peak.value
            return result
        } else {
            pending = false
        }
        last = f
        result.hz = min(1500, max(50, f))
        result.confidence = peak.value
        return result
    }
}

public enum VoiceFocus: String, CaseIterable, Sendable {
    case direct = "직접 목소리 집중"
    case normal = "보통"
    case sensitive = "민감"

    fileprivate var thresholds: (start: Double, hold: Double, confidence: Double) {
        switch self {
        case .direct: (-36, -42, 0.85)
        case .normal: (-42, -48, 0.82)
        case .sensitive: (-50, -55, 0.78)
        }
    }
}

public struct GateSettings: Sendable {
    public let focus: VoiceFocus
    public let adjustment: Double
    public static let adjustmentRange = -3.0...3.0

    public init(focus: VoiceFocus = .direct, adjustment: Double = 0) {
        self.focus = focus
        self.adjustment = min(Self.adjustmentRange.upperBound, max(Self.adjustmentRange.lowerBound, adjustment))
    }

    public var onsetGateDb: Double { focus.thresholds.start + adjustment }
    public var holdGateDb: Double { focus.thresholds.hold + adjustment }
    var onsetConfidence: Double { focus.thresholds.confidence }
}

struct VoiceGate {
    let settings: GateSettings
    private(set) var noiseFloorDb = -65.0
    private(set) var open = false
    private var candidate: Double?
    private var count = 0

    init(_ settings: GateSettings) { self.settings = settings }

    var thresholdDb: Double {
        open ? max(settings.holdGateDb, noiseFloorDb + 6) : max(settings.onsetGateDb, noiseFloorDb + 10)
    }

    mutating func accept(_ frame: Frame, vocalEnergy: Bool) -> Bool {
        guard let hz = frame.hz, frame.db > thresholdDb,
            frame.confidence >= (open ? 0.78 : settings.onsetConfidence), vocalEnergy
        else {
            // Never train on a pending onset or chase a pitched source above
            // the static gate that failed only the SNR check.
            let unvoiced = frame.hz == nil && frame.confidence < 0.78
            if frame.db.isFinite && (unvoiced || frame.db <= settings.onsetGateDb) {
                let background = min(-30, max(-65, frame.db))
                noiseFloorDb += 0.04 * (background - noiseFloorDb)
            }
            open = false
            candidate = nil
            count = 0
            return false
        }
        if !open {
            if let candidate, abs(12 * log2(hz / candidate)) > 0.8 { count = 0 }
            candidate = hz
            count += 1
            open = count >= 3
        }
        return open
    }
}

// Only the microphone opts in. The estimator and the samples used for
// recording, file analysis and NSDF interpolation remain unfiltered.
public final class LivePitchEngine: PitchEngine {
    private let estimator = MPM()
    private var gate: VoiceGate
    public var thresholdDb: Double { gate.thresholdDb }
    public var noiseFloorDb: Double { gate.noiseFloorDb }

    public init(settings: GateSettings = GateSettings()) { gate = VoiceGate(settings) }

    public func reset() {
        estimator.reset()
        gate = VoiceGate(gate.settings)
    }

    public func analyze(_ samples: [Float], rate: Double, time: Double) -> Frame {
        var result = estimator.analyze(samples, rate: rate, time: time)
        let vocal = result.db > gate.thresholdDb && result.hz.map {
            hasVocalEnergy(samples, rate: rate, hz: $0, db: result.db)
        } == true
        if !gate.accept(result, vocalEnergy: vocal) {
            if !vocal && result.hz != nil { estimator.reset() }
            result.hz = nil
        }
        return result
    }

    private func hasVocalEnergy(_ samples: [Float], rate: Double, hz: Double, db: Double) -> Bool {
        if !gate.open {
            // The 60 ms windows overlap. A burst in an older hop cannot
            // independently supply the next 20 ms of onset evidence.
            let hop = Array(samples.suffix(Int((rate / 50).rounded())))
            let recent = vDSP.rootMeanSquare(vDSP.add(-vDSP.mean(hop), hop))
            guard Double(recent) > pow(10, gate.thresholdDb / 20) else { return false }
        }
        // Coherent power in the first four vocal partials. A low bass
        // fundamental can qualify through its harmonics, unlike pure rumble.
        let x = vDSP.add(-vDSP.mean(samples), samples)
        let required = 0.18 * pow(10, db / 10)
        var power = 0.0
        for harmonic in 1...4 {
            let frequency = hz * Double(harmonic)
            guard frequency >= 70, frequency <= min(2500, rate / 2) else { continue }
            let amplitude = MPM.amplitude(x, lag: rate / frequency)
            power += amplitude * amplitude / 2
            if power >= required { return true }
        }
        return false
    }
}
