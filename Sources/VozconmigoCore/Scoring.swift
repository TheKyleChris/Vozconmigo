import Foundation

public struct WeakSpot: Codable, Sendable {
    public let start, end: Double
    public let reason: String
}

public struct Report: Codable, Sendable {
    public let pitch, rhythm, sustain, completion, octave: Double
    public let keyOffset, bias, timing: Double?
    public let bands: [Double?]
    public let weak: [WeakSpot]
    public var feedback: String {
        guard let bias, let timing else { return "평가할 발성이 부족해요. 입력 음량과 가이드 음을 확인해 보세요." }
        var lines = [String]()
        if completion < 85 { lines.append("빠진 음표를 짧은 구간으로 나눠 불러 보세요.") }
        if octave < 75 { lines.append("목표 옥타브를 편한 음역에 맞춰 보세요.") }
        if abs(bias) > 15 { lines.append(bias < 0 ? "플랫 경향이 있어요. 중심음을 조금 올려 보세요." : "샵 경향이 있어요. 중심음을 조금 내려 보세요.") }
        if abs(timing) > 60 {
            lines.append(timing > 0 ? "박자가 늦어요. 메트로놈에 맞춰 조금 일찍 시작해 보세요." : "박자가 빨라요. 클릭을 기다렸다 시작해 보세요.")
        }
        if sustain < 75 { lines.append("한 호흡으로 음 끝까지 유지해 보세요.") }
        if lines.isEmpty { return pitch >= 85 ? "중심 음정이 안정적이에요. 같은 감각으로 속도를 올려 보세요." : "취약 구간을 느리게 반복해 보세요." }
        return lines.joined(separator: " ")
    }
}

extension Array where Element == Double {
    fileprivate var median: Double? {
        guard !isEmpty else { return nil }
        let s = sorted()
        return (s[count / 2] + s[(count - 1) / 2]) / 2
    }
    fileprivate var average: Double? { isEmpty ? nil : reduce(0, +) / Double(count) }
}

public enum Scoring {
    public static func evaluate(_ notes: [Note], frames: [Frame], tuning: Tuning = Tuning(), speed: Double = 1)
        -> Report
    {
        let sorted = frames.sorted { $0.time < $1.time }
        let rate = max(0.1, speed)
        let voiced = sorted.compactMap { f -> (t: Double, p: Double)? in
            guard let hz = f.hz, hz > 0, f.confidence >= 0.75 else { return nil }
            return (f.time, tuning.midi(hz))
        }
        let hop = zip(sorted, sorted.dropFirst()).map { $1.time - $0.time }.filter { $0 > 0 }.median ?? 0.02 * rate
        let low = notes.map(\.pitch).min() ?? 0
        let high = notes.map(\.pitch).max() ?? 0
        var hits = 0.0
        var oct = 0.0
        var rhythm = 0.0
        var sustain = 0.0
        var shifts = [Double]()
        var timing = [Double]()
        var weak = [WeakSpot]()
        var groups = [[Double]](repeating: [], count: 3)
        var cursor = 0
        for (i, n) in notes.enumerated() {
            let p = Double(n.pitch)
            let length = max(n.end - n.start, 0.001)
            let grace = min(0.1 * rate, length * 0.2)
            let before = min(0.20 * rate, length * 0.35)
            while cursor < voiced.count && voiced[cursor].t < n.start - before { cursor += 1 }
            let previous = i == 0 ? nil : notes[i - 1]
            let legato = previous.map { abs($0.end - n.start) < 0.06 * rate } ?? false
            var central = [Double]()
            var onset: Double?
            for f in voiced[cursor...] {
                if f.t >= n.end { break }
                let distance = abs(f.p - p)
                if f.t >= n.start + grace && f.t < n.end - grace { central.append(f.p - p) }
                if onset != nil { continue }
                if legato, let previous {
                    if previous.pitch == n.pitch {
                        if f.t < n.start { continue }
                    } else if abs(f.p - Double(previous.pitch)) <= distance
                        && abs(f.p - Double(previous.pitch)) < 0.8
                    {
                        continue
                    }
                }
                if f.t < n.start && distance > 0.85 { continue }
                onset = (f.t - n.start) / rate * 1000
            }
            let band = min(2, (n.pitch - low) * 3 / max(1, high - low + 1))
            let held = min(1, Double(central.count) * min(hop, 0.05 * rate) / (length - 2 * grace))
            sustain += held
            guard let delta = central.median, held >= 0.2 else {
                weak.append(WeakSpot(start: n.start, end: n.end, reason: "발성 부족"))
                groups[band].append(0)
                continue
            }
            shifts.append(delta)
            if abs(delta) < 6 { oct += 1 }
            let ok = abs(delta) <= 0.5
            groups[band].append(ok ? 100 : 0)
            if ok { hits += 1 }
            if let onset {
                timing.append(onset)
                if abs(onset) <= 110 { rhythm += 1 }
            }
            if !ok || held < 0.7 || abs(onset ?? 999) > 110 {
                let reason = !ok ? (delta < 0 ? "낮음" : "높음") : held < 0.7 ? "유지 부족" : "박자"
                weak.append(WeakSpot(start: n.start, end: n.end, reason: reason))
            }
        }
        let unit = 100 / Double(max(1, notes.count))
        return Report(
            pitch: hits * unit, rhythm: rhythm * unit, sustain: sustain * unit,
            completion: Double(shifts.count) * unit, octave: oct * unit,
            keyOffset: shifts.median, bias: shifts.map { ($0 - 12 * ($0 / 12).rounded()) * 100 }.median,
            timing: timing.median, bands: groups.map(\.average), weak: weak)
    }
}
