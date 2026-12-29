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

    // Fit a local quadratic across a fraction of a cycle. At low pitches a
    // single sample is too small a baseline: noise overwhelms the curvature.
    private static func refine(_ lag: Double, nsdf: [Double], rate: Double) -> Double {
        let k = Int(lag.rounded())
        let radius = min(Int(lag * 0.06), Int(rate / 1800), nsdf.count - k - 1)
        guard radius >= 4 else { return lag }
        var sum = 0.0, xy = 0.0, xxy = 0.0
        for i in -radius...radius {
            let x = Double(i)
            let y = nsdf[k + i]
            sum += y
            xy += x * y
            xxy += x * x * y
        }
        let r = Double(radius)
        let n = 2 * r + 1
        // Symmetry cancels odd moments. These are sums of x² and x⁴.
        let xx = r * (r + 1) * n / 3
        let xxxx = xx * (3 * r * (r + 1) - 1) / 5
        let curvature = (xxy - xx * sum / n) / (xxxx - xx * xx / n)
        guard curvature < 0 else { return lag }
        let shift = -xy / (2 * xx * curvature)
        return abs(shift) <= r ? Double(k) + shift : lag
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
        let lastLag = min(n - 1, hi + 1 + Int(rate / 1800))
        var nsdf = [Double](repeating: 0, count: lastLag + 1)
        // NSDF denominator updates in O(1). vDSP uses contiguous, vectorized dot products.
        x.withUnsafeBufferPointer { buf in
            let p = buf.baseAddress!
            var energy = 2 * rms * rms * Double(n)
            for k in 0...lastLag {
                if k > 0 { energy -= Double(p[k - 1] * p[k - 1] + p[n - k] * p[n - k]) }
                var r: Float = 0
                vDSP_dotpr(p, 1, p + k, 1, &r, vDSP_Length(n - k))
                nsdf[k] = 2 * Double(r) / max(energy, 1e-12)
            }
        }
        var peaks = [(lag: Double, value: Double)]()
        // The lobe at zero delay represents a signal compared with itself.
        guard let valley = nsdf[1...hi].firstIndex(where: { $0 <= 0.60 }) else {
            reset()
            return result
        }
        var newLobe = true
        for k in max(lo, valley)...hi {
            let a = nsdf[k - 1]
            let b = nsdf[k]
            let c = nsdf[k + 1]
            if b <= 0.60 {
                newLobe = true
                continue
            }
            guard a < b, b >= c else { continue }
            let d = 0.5 * (a - c) / (a - 2 * b + c)
            let lag = Double(k) + d
            guard rate / lag >= 49.85, rate / lag <= 1505 else { continue }
            // One candidate per lobe. Otherwise "first close to best" picks
            // a ripple on the rising edge and systematically reads sharp.
            let value = min(1, b + 0.25 * (c - a) * d)
            if newLobe {
                peaks.append((lag, value))
                newLobe = false
            } else if value > peaks[peaks.count - 1].value {
                peaks[peaks.count - 1] = (lag, value)
            }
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
        let lag = peak.value >= 0.9999 ? peak.lag : Self.refine(peak.lag, nsdf: nsdf, rate: rate)
        let f = rate / lag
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
    public let detectHumming: Bool
    public let adjustment: Double
    public static let adjustmentRange = -3.0...3.0

    public init(focus: VoiceFocus = .direct, adjustment: Double = 0, detectHumming: Bool = false) {
        self.detectHumming = detectHumming
        self.focus = focus
        self.adjustment = min(Self.adjustmentRange.upperBound, max(Self.adjustmentRange.lowerBound, adjustment))
    }

    public var onsetGateDb: Double { focus.thresholds.start + adjustment }
    public var holdGateDb: Double { focus.thresholds.hold + adjustment }
    var humOnsetDb: Double { max(-54, onsetGateDb - 12) }
    var humHoldDb: Double { min(holdGateDb, max(-56, holdGateDb - 12)) }
    var onsetConfidence: Double { focus.thresholds.confidence }
}

struct VoiceGate {
    let settings: GateSettings
    private(set) var noiseFloorDb = -65.0
    private(set) var open = false
    private var candidate: Double?
    private var regularCount = 0
    private var quiet = false
    private var humWindow = [(hz: Double, harmonics: Bool)]()

    init(_ settings: GateSettings) { self.settings = settings }

    // Relax the absolute level only. A hum still has to clear the room noise
    // by the same margin as a louder voice.
    private func threshold(hum: Bool) -> Double {
        let onset = hum ? settings.humOnsetDb : settings.onsetGateDb
        let hold = hum ? settings.humHoldDb : settings.holdGateDb
        return open ? max(hold, noiseFloorDb + 6) : max(onset, noiseFloorDb + 10)
    }

    var thresholdDb: Double { threshold(hum: quiet) }

    func canDetectHum(_ frame: Frame) -> Bool {
        guard settings.detectHumming, let hz = frame.hz else { return false }
        return (70...300).contains(hz) && frame.confidence >= (open ? 0.82 : 0.88)
    }

    private mutating func updateBackground(_ frame: Frame) {
        guard frame.db.isFinite else { return }
        // Never learn a softly pitched voice as room noise.
        if frame.hz == nil && frame.confidence < 0.78 {
            let background = min(-30, max(-65, frame.db))
            noiseFloorDb += 0.04 * (background - noiseFloorDb)
        } else if canDetectHum(frame), frame.confidence >= 0.95, frame.db > settings.humOnsetDb,
            frame.db <= noiseFloorDb + 10
        {
            // A loud noise may have stopped just as the singer started.
            // NSDF >= 0.95 implies little nonperiodic energy. Allow a stale
            // floor to fall, never rise, while the clean tone continues.
            let lower = max(-65, frame.db - 12)
            noiseFloorDb += 0.12 * min(0, lower - noiseFloorDb)
        }
    }

    private mutating func confirmHum(_ hz: Double, harmonics: Bool) -> Bool {
        // Count all eligible hops, including those just above the normal gate.
        // Otherwise a level hovering around the threshold never gets confirmed.
        humWindow.append((hz, harmonics))
        if humWindow.count > 6 { humWindow.removeFirst() }
        guard humWindow.count == 6 else { return false }
        let values = humWindow.map(\.hz).sorted()
        let movement = 1200 * log2(values[4] / values[1])
        return movement >= 9 || humWindow.filter(\.harmonics).count >= 3
    }

    mutating func accept(_ frame: Frame, vocalEnergy: Bool, harmonics: Bool = false) -> Bool {
        if let hz = frame.hz, let candidate, abs(12 * log2(hz / candidate)) > 0.8 {
            regularCount = 0
            humWindow.removeAll(keepingCapacity: true)
            // A different quiet tone cannot inherit the previous note's hold gate.
            if frame.db <= threshold(hum: false) { open = false }
        }
        let eligible = canDetectHum(frame)
        quiet = eligible && (frame.db <= settings.onsetGateDb || (open && quiet))
        guard let hz = frame.hz, frame.db > thresholdDb,
            frame.confidence >= (open ? 0.78 : settings.onsetConfidence), vocalEnergy
        else {
            updateBackground(frame)
            open = false
            candidate = nil
            regularCount = 0
            humWindow.removeAll(keepingCapacity: true)
            return false
        }
        candidate = hz
        if !open {
            regularCount = frame.db > threshold(hum: false) ? regularCount + 1 : 0
            if !eligible { humWindow.removeAll(keepingCapacity: true) }
            open = regularCount >= 3 || (eligible && confirmHum(hz, harmonics: harmonics))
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
        var evidence = result
        if !gate.open && result.hz != nil {
            // Overlapping windows must not count an old burst as a fresh onset.
            // Only the gate sees the quieter of the window and its newest hop.
            let hop = Array(samples.suffix(Int((rate / 50).rounded())))
            let recent = vDSP.rootMeanSquare(vDSP.add(-vDSP.mean(hop), hop))
            evidence.db = min(result.db, 20 * log10(max(1e-6, Double(recent))))
        }
        let hum = gate.canDetectHum(evidence)
        var vocal = false
        var harmonics = false
        if let hz = result.hz, evidence.db > (hum ? gate.settings.humHoldDb : gate.settings.holdGateDb) {
            (vocal, harmonics) = vocalEvidence(
                samples, rate: rate, hz: hz, db: result.db, checkPartials: hum && !gate.open)
        }
        if !gate.accept(evidence, vocalEnergy: vocal, harmonics: harmonics) {
            if !vocal && result.hz != nil { estimator.reset() }
            result.hz = nil
        }
        return result
    }

    private func vocalEvidence(_ samples: [Float], rate: Double, hz: Double, db: Double, checkPartials: Bool)
        -> (vocal: Bool, harmonics: Bool)
    {
        // Coherent power in the first four partials. For quiet onsets, also
        // check for upper harmonics to distinguish a hum from a steady sine.
        let x = vDSP.add(-vDSP.mean(samples), samples)
        let total = pow(10, db / 10)
        var power = 0.0
        var upper = 0.0
        for harmonic in 1...4 {
            let frequency = hz * Double(harmonic)
            guard frequency >= 70, frequency <= min(2500, rate / 2) else { continue }
            let amplitude = MPM.amplitude(x, lag: rate / frequency)
            let energy = amplitude * amplitude / 2
            power += energy
            if harmonic > 1 { upper += energy }
            if power >= 0.18 * total && (!checkPartials || upper >= 0.005 * total) { break }
        }
        return (power >= 0.18 * total, upper >= 0.005 * total)
    }
}
