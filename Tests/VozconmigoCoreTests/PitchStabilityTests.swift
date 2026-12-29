import Foundation
import Testing

@testable import VozconmigoCore

@Test func vibratoCenterAndNeedleTravel() throws {
    let t = Tuning(a4: 442)
    for hz in [4.0, 5.0, 5.7, 6.5, 7.0] {
        var display = DisplayPitchStabilizer()
        var values = [Double]()
        for hop in 0..<550 {
            let time = Double(hop) / 50
            let pitch = 69.17 + 0.43 * sin(2 * .pi * hz * time)
            let point = display.update(Frame(time, t.hz(pitch)), tuning: t)
            if hop >= 50 {
                let midi = try #require(display.midi)
                #expect(point.hz == t.hz(midi))
                #expect(display.key == 69)
                values.append(100 * (midi - 69))
            }
        }
        let span = try #require(values.max()) - (try #require(values.min()))
        let mean = values.reduce(0, +) / Double(values.count)
        // A consistently sharp singer should still see +17 cents, never an artificial zero.
        #expect(abs(mean - 17) < 0.2)
        #expect(span < 11)
        print("Vibrato Hz", hz, "display span cents", span, "center", mean)
    }
}

@Test func stableStepsAndOctaveSpikes() throws {
    let t = Tuning()
    for direction in [-1.0, 1.0] {
        var display = DisplayPitchStabilizer()
        func feed(_ midi: Double) {
            _ = display.update(Frame(0, t.hz(midi)))
        }
        for _ in 0..<12 { feed(57) }
        for _ in 0..<2 { feed(57 + 12 * direction) }
        #expect(display.key == 57)
        for _ in 0..<12 { feed(57) }
        #expect(abs(try #require(display.midi) - 57) < 0.001)
        let next = 57 + direction
        for _ in 0..<4 { feed(next) }
        #expect(display.key == Int(next))
        for _ in 0..<3 { feed(next + 12 * direction) }
        #expect(display.key == Int(next + 12 * direction))
    }
}

@Test func chartDoesNotChaseSmallPitchChanges() {
    var scale = PitchPlotScale(low: 53.4, high: 53.57)
    let original = scale
    for i in 0..<100 {
        let low = i.isMultiple(of: 2) ? 53.4 : 53.45
        scale = PitchPlotScale(low: low, high: 53.57, previous: scale)
        #expect(scale == original)
    }
    let leap = PitchPlotScale(low: 53.4, high: 72.2, previous: scale)
    #expect(leap.center + leap.extent > 72.2)
    #expect(leap.center - leap.extent < 53.4)
    let settled = PitchPlotScale(low: 72, high: 72.2, previous: leap)
    #expect(settled.center == 72 && settled.extent == 7)
}

// Phase-continuous 20 ms hops with a weak second harmonic, modest pitch
// modulation and deterministic background noise.
private func humming(
    _ levels: [Double], hz: Double, noiseDb: Double = -65,
    second: Double = 0.15, vibrato: Double = 15, rate: Double = 48000
) -> [Float] {
    var phase = 0.0
    var seed: UInt64 = 4343
    let noise = sqrt(3) * pow(10, noiseDb / 20)
    var samples = [Float]()
    for db in levels {
        let level = sqrt(2 / (1 + second * second)) * pow(10, db / 20)
        for _ in 0..<Int(rate / 50) {
            let time = Double(samples.count) / rate
            phase += 2 * .pi * hz * exp2(vibrato / 1200 * sin(2 * .pi * 5.7 * time)) / rate
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            let random = Double(seed >> 32) / 2_147_483_648 - 1
            let sample = level * (sin(phase) + second * sin(2 * phase)) + noise * random
            samples.append(Float(sample))
        }
    }
    return samples
}

private func capture(_ input: [Float], with engine: any PitchEngine, rate: Double = 48000) -> [Frame] {
    var frames = [Frame]()
    StreamAnalyzer(rate: rate, pitch: engine).push(input) { frames.append($0) }
    return frames
}

@Test func quietPitchNeverRaisesTheGate() {
    let mic = LivePitchEngine()
    let weak = capture(humming(Array(repeating: -38, count: 152), hz: 110), with: mic)
    #expect(weak.allSatisfy { $0.hz == nil })
    #expect(mic.noiseFloorDb == -65)
    #expect(mic.thresholdDb == -36)
    let louder = capture(humming(Array(repeating: -32, count: 52), hz: 110), with: mic)
    #expect(louder.compactMap(\.hz).count == 48)
}

@Test func softHumAcrossLevelsAndRates() {
    for rate in [44100.0, 48000.0] {
        for hz in [82.41, 110, 146.83, 196, 246.94] {
            let mic = LivePitchEngine(settings: GateSettings(detectHumming: true))
            let input = humming(Array(repeating: -46, count: 52), hz: hz, noiseDb: -62, rate: rate)
            let frames = capture(input, with: mic, rate: rate)
            #expect(frames.prefix(5).allSatisfy { $0.hz == nil })
            #expect(frames.compactMap(\.hz).count >= 43)
            #expect(frames.compactMap(\.hz).allSatisfy { abs(1200 * log2($0 / hz)) < 25 })
            #expect(mic.noiseFloorDb == -65)
        }
    }
    for level in [-36.0, -38, -44] {
        let mic = LivePitchEngine(settings: GateSettings(detectHumming: true))
        let input = humming(Array(repeating: level, count: 52), hz: 110, vibrato: 0)
        #expect(capture(input, with: mic).compactMap(\.hz).count >= 43)
    }
    // Weak, nearly sinusoidal humming with pitch motion but no 2nd partial.
    let mic = LivePitchEngine(settings: GateSettings(detectHumming: true))
    let input = humming(Array(repeating: -44, count: 52), hz: 110, second: 0)
    #expect(capture(input, with: mic).compactMap(\.hz).count >= 40)
}

@Test func noisyBassHasNoSharpBias() throws {
    for hz in [82.41, 110, 196] {
        let tone = humming(Array(repeating: -44, count: 52), hz: hz, noiseDb: -56, second: 0, vibrato: 0)
        let errors = capture(tone, with: MPM()).compactMap(\.hz).map { 1200 * log2($0 / hz) }
        try #require(errors.count == 50)
        #expect(abs(errors.reduce(0, +) / Double(errors.count)) < 2)
        #expect(errors.allSatisfy { abs($0) < 10 })
    }
}

@Test func humDetectionRejectsBackgroundAndShortBursts() {
    for hz in [60.0, 82.41, 110, 200, 400] {
        let mic = LivePitchEngine(settings: GateSettings(detectHumming: true))
        let input = humming(Array(repeating: -44, count: 102), hz: hz, noiseDb: -56, second: 0, vibrato: 0)
        #expect(capture(input, with: mic).allSatisfy { $0.hz == nil })
    }
    let mic = LivePitchEngine(settings: GateSettings(detectHumming: true))
    let silence = Array(repeating: -120.0, count: 10)
    let short = humming(silence + [-44, -44, -44, -44] + silence, hz: 110)
    #expect(capture(short, with: mic).allSatisfy { $0.hz == nil })
}

@Test func humRecoversWhenBackgroundStops() {
    let mic = LivePitchEngine(settings: GateSettings(detectHumming: true))
    let noise = humming(Array(repeating: -120, count: 120), hz: 110, noiseDb: -38)
    let quiet = humming(Array(repeating: -44, count: 52), hz: 110)
    let frames = capture(noise + quiet, with: mic)
    #expect(frames.prefix(118).allSatisfy { $0.hz == nil })
    #expect(frames.suffix(20).allSatisfy { $0.hz != nil })
}

@Test func humHoldAndRelease() {
    for focus in VoiceFocus.allCases {
        for adjustment in [-3.0, 0, 3] {
            let settings = GateSettings(focus: focus, adjustment: adjustment, detectHumming: true)
            #expect(settings.humOnsetDb <= settings.onsetGateDb)
            #expect(settings.humHoldDb <= settings.holdGateDb)
        }
    }
    let mic = LivePitchEngine(settings: GateSettings(detectHumming: true))
    let levels = (0..<60).map { i in -35 - 16 * Double(i) / 59 }
    let fade = humming(levels + Array(repeating: -51, count: 20), hz: 110, noiseDb: -70)
    let frames = capture(fade + Array(repeating: Float(0), count: 9600), with: mic)
    #expect(frames[8..<78].allSatisfy { $0.hz != nil })
    #expect(frames.suffix(8).allSatisfy { $0.hz == nil })
    mic.reset()
    #expect(mic.thresholdDb == -36)
}
