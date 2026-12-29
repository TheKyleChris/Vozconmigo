import Foundation
import VozDSP

public struct Arrangement: Sendable {
    public let targets, backing: [Note]
    public let beats: [Double]
    public let start, end, lead, speed, a4: Double
    public let loop: Bool
    public init(song: Song, track: Int, settings: Practice, a4: Double, countIn: Bool, range: Range<Double>? = nil)
    {
        let a = range?.lowerBound ?? 0
        let b = range?.upperBound ?? song.duration
        self.start = a
        self.end = b
        loop = range != nil
        lead = countIn ? 4 * 60 / song.bpm : 0
        speed = max(0.25, settings.speed)
        self.a4 = a4
        func clip(_ notes: [Note]) -> [Note] {
            notes.filter { $0.end > a && $0.start < b }.map {
                Note(max(a, $0.start), min(b, $0.end), $0.pitch, velocity: $0.velocity)
            }
        }
        let line = song.tracks[track].notes
        targets = clip(settings.transpose(line, vocal: true))
        let other = song.tracks.indices.filter { $0 != track }.flatMap { song.tracks[$0].notes }
        backing = clip(settings.transpose(other.isEmpty ? line : other, vocal: false))
        beats = song.beats.filter { $0 >= a && $0 < b }
    }
    public func position(_ elapsed: Double) -> (time: Double, pass: Int) {
        let delta = elapsed * speed - lead
        guard loop, delta >= end - start, end > start else { return (start + delta, 0) }
        return (start + delta.truncatingRemainder(dividingBy: end - start), Int(delta / (end - start)))
    }
}

// C owns fixed buffers and the render-only cursor. Input and worker are the
// sole producer and consumer respectively. Gains and host origin are atomic.
public final class AudioPipe: @unchecked Sendable {
    private let pointer: OpaquePointer
    public init(_ plan: Arrangement? = nil) throws {
        var events = [VoiceEvent]()
        if let p = plan {
            let tuning = Tuning(a4: p.a4)
            for (lane, notes) in [p.targets, p.backing].enumerated() {
                for n in notes {
                    events.append(
                        VoiceEvent(
                            start: n.start, end: n.end, hz: tuning.hz(Double(n.pitch)),
                            volume: 0.26 * Float(n.velocity) / 127, lane: Int32(lane)))
                }
            }
            for beat in p.beats {
                events.append(VoiceEvent(start: beat, end: beat + 0.045 * p.speed, hz: 1200, volume: 0.23, lane: 2))
            }
            if p.lead > 0 {
                for i in 1...4 {
                    let t = p.start - Double(i) * p.lead / 4
                    events.append(
                        VoiceEvent(
                            start: t, end: min(p.start, t + 0.06 * p.speed), hz: i == 4 ? 1500 : 980, volume: 0.25,
                            lane: 3))
                }
            }
            events.sort { $0.start < $1.start }
        }
        guard
            let ptr = vp_create(
                events, Int32(events.count), plan?.start ?? 0, plan?.end ?? 0,
                plan?.lead ?? 0, plan?.speed ?? 1, plan?.loop == true ? 1 : 0)
        else { throw VozError.audio }
        pointer = ptr
    }
    deinit { vp_destroy(pointer) }
    public var origin: Double { vp_origin(pointer) }
    public var drops: Int { Int(vp_drops(pointer)) }
    public func levels(guide: Float, backing: Float, click: Bool) {
        vp_levels(pointer, guide, backing, click ? 0.7 : 0)
    }
    public func input(_ ptr: UnsafePointer<Float>, count: Int, host: Double, rate: Double) {
        vp_push(pointer, ptr, Int32(count), host, rate)
    }
    public func output(_ ptr: UnsafeMutablePointer<Float>, count: Int, host: Double, rate: Double) {
        vp_render(pointer, ptr, Int32(count), host, rate)
    }
    public func pop() -> (samples: [Float], host: Double)? {
        var samples = [Float](repeating: 0, count: 1024)
        var time = 0.0
        let n = vp_pop(pointer, &samples, &time)
        guard n > 0 else { return nil }
        samples.removeLast(1024 - Int(n))
        return (samples, time)
    }
}
