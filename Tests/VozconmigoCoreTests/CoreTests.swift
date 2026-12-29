import AVFoundation
import Testing

@testable import VozconmigoCore

private struct Signal {
    var seed: UInt64 = 13579
    var phase = 0.0
    mutating func block(
        _ f: Double, rate: Double = 48000, fundamental: Double = 0.6,
        second: Double = 0, noise: Double = 0, vibrato: Bool = false, time: Double = 0
    ) -> [Float] {
        var output = [Float]()
        for i in 0..<Int(rate * 0.06) {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            let random = Double(seed >> 32) / 2_147_483_648 - 1
            let t = time + Double(i) / rate
            phase += 2 * .pi * f * (vibrato ? exp2(0.036 * sin(2 * .pi * 5.7 * t)) : 1) / rate
            output.append(Float(fundamental * sin(phase) + second * sin(2 * phase) + noise * random))
        }
        return output
    }
}

@Test func naming() {
    for (n, k, e) in [
        (43, "0옥타브 솔", "G2"), (48, "1옥타브 도", "C3"), (55, "1옥타브 솔", "G3"),
        (60, "2옥타브 도", "C4"), (67, "2옥타브 솔", "G4"), (69, "2옥타브 라", "A4"), (72, "3옥타브 도", "C5"),
    ] {
        #expect(Tuning().name(n) == k)
        #expect(Tuning(.international).name(n) == e)
        #expect(Tuning(.both).name(n) == k + " · " + e)
    }
    #expect(Tuning(.both, flats: true).name(61) == "2옥타브 레♭ · D♭4")
    #expect(Tuning().name(61) == "2옥타브 도#")
    for a in 432...446 {
        let t = Tuning(a4: Double(a))
        #expect(t.hz(69) == Double(a))
        #expect(abs(t.midi(t.hz(55.4)) - 55.4) < 1e-8)
    }
}

@Test func sweep() throws {
    var s = Signal()
    var worst = 0.0
    let engine = MPM()
    for rate in [44100.0, 48000.0] {
        for n in 50...1500 {
            engine.reset()
            let f = Double(n)
            let frame = engine.analyze(s.block(f, rate: rate), rate: rate, time: 0)
            let hz = try #require(frame.hz, "missing \(f)")
            let cents = abs(1200 * log2(hz / f))
            worst = max(cents, worst)
            try #require(cents <= 5, "Hz \(f), cents \(cents)")
        }
    }
    print("Sweep worst cents", worst)
}

@Test func octaveDefense() throws {
    var s = Signal()
    let m = MPM()
    for f in [196.0, 392.0] {
        m.reset()
        let frame = m.analyze(
            s.block(f, fundamental: f == 196 ? 0.06 : 0.7, second: f == 196 ? 0.8 : 0), rate: 48000, time: 0)
        #expect(abs(1200 * log2(try #require(frame.hz) / f)) < 5)
    }
    var errors = 0
    var voiced = 0
    for i in 0..<1000 {
        let t = Double(i) * 0.06
        let f = (i / 100).isMultiple(of: 2) ? 196.0 : 392.0
        let x = s.block(
            f, fundamental: f == 196 ? 0.09 : 0.6, second: f == 196 ? 0.78 : 0.18,
            noise: 0.11, vibrato: true, time: t)
        if let hz = m.analyze(x, rate: 48000, time: t).hz {
            voiced += 1
            if abs(log2(hz / f)) > 0.5 { errors += 1 }
        }
    }
    print("Vibrato voiced", voiced, "octave errors", errors)
    #expect(voiced >= 980)
    #expect(Double(errors) / Double(voiced) < 0.01)
}

@Test func rejectNoise() {
    var s = Signal()
    let m = MPM()
    for i in 0..<60 {
        let x = s.block(0, fundamental: 0, noise: i == 0 ? 0 : 0.2)
        #expect(m.analyze(x, rate: 48000, time: 0).hz == nil)
    }
}

@Test func midi() throws {
    let line = [Note(0, 0.6, 60), Note(0.6, 1.2, 62)]
    let one = try Song.encode([("보컬", line)])
    let single = try Song(data: one)
    #expect(single.format == 0)
    #expect(single.tracks[0].notes == line)
    #expect(single.data() == one)
    let song = Song.exercise(0)
    #expect(song.format == 1)
    #expect(song.tracks.count == 2)
    #expect(song.key == "C 장조")
    #expect(song.bpm == 100)
    #expect(throws: VozError.self) { try Song(data: one.dropLast()) }
    var p = Practice()
    p.key = -3
    p.octave = -1
    #expect(p.transpose(line, vocal: false)[0].pitch == 57)
    #expect(p.transpose(line, vocal: true)[0].pitch == 45)
}

@Test func scores() {
    let notes = [Note(0, 1, 60), Note(1, 2, 64), Note(2, 3, 67)]
    func run(_ flat: Double, _ delay: Int) -> Report {
        let frames = (0..<150).map { i -> Frame in
            let t = Double(i) / 50
            let n = max(0, (i - delay) / 50)
            var pitch = Double(notes[n].pitch) + flat + 0.65 * sin(t * 10 * .pi)
            if i < 4 || i >= 146 { pitch -= 3 }
            return Frame(t, Tuning().hz(pitch))
        }
        return Scoring.evaluate(notes, frames: frames)
    }
    let good = run(0, 0)
    #expect(good.pitch == 100)
    #expect(good.weak.isEmpty)
    #expect(good.rhythm == 100)
    let flat = run(-0.85, 0)
    #expect((flat.bias ?? 0) < -60)
    #expect(flat.weak.count == 3)
    let legato = run(0, 3)
    #expect(legato.rhythm == 100)
    #expect(abs((legato.timing ?? 0) - 60) < 1)
    #expect(run(0, 8).rhythm < 50)
    #expect(run(-12, 0).octave == 0)
}

@Test func waveRoundtrip() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let archive = Archive(root: dir.appending(path: "records"))
    let url = dir.appending(path: "input.wav")
    var s = Signal()
    do {
        let file = try AudioAnalysis.wave(url, rate: 48000)
        for _ in 0..<20 { try AudioAnalysis.write(s.block(196), to: file) }
    }
    let item = try archive.importFile(url)
    #expect(try archive.list().first?.id == item.id)
    let frames = try archive.load(item)
    #expect(frames.count == 58)
    #expect(frames.allSatisfy { abs(($0.hz ?? 0) - 196) < 0.5 })
    #expect(try AVAudioFile(forReading: archive.audio(item)).length == 57600)
    try archive.delete(item)
    #expect(try archive.list().isEmpty)
}

@Test func renderAndCapture() throws {
    let song = try Song(data: Song.encode([("Guide", [Note(0, 1, 64)]), ("Bass", [Note(0, 1, 48)])]))
    var settings = Practice()
    settings.key = -3
    settings.octave = -1
    settings.speed = 0.75
    let plan = Arrangement(song: song, track: 0, settings: settings, a4: 440, countIn: false, range: 0..<0.375)
    let pipe = try AudioPipe(plan)
    func render(_ n: Int) -> [Float] {
        var x = [Float](repeating: 0, count: n)
        pipe.output(&x, count: n, host: 20, rate: 48000)
        return x
    }
    pipe.levels(guide: 1, backing: 0, click: false)
    _ = render(1000)
    let signal = render(2880)
    let hz = try #require(MPM().analyze(signal, rate: 48000, time: 0).hz)
    #expect(abs(Tuning().midi(hz) - 49) < 0.05)
    #expect(pipe.origin == 20)
    pipe.levels(guide: 0, backing: 1, click: false)
    let bass = render(2880)
    let bassHz = try #require(MPM().analyze(bass, rate: 48000, time: 0).hz)
    #expect(abs(Tuning().midi(bassHz) - 45) < 0.05)
    pipe.levels(guide: 0, backing: 0, click: false)
    #expect(render(500).allSatisfy { $0 == 0 })
    pipe.levels(guide: 0, backing: 0, click: true)
    let after = render(20000)
    #expect(after.suffix(3000).contains { abs($0) > 0.05 })
    #expect(plan.position(1.1).pass == 2)
    #expect(abs(plan.position(1.1).time - 0.075) < 1e-7)
    pipe.input(signal, count: signal.count, host: 22, rate: 48000)
    var recovered = [Float]()
    while let block = pipe.pop() {
        #expect(abs(block.host - 22 - Double(recovered.count) / 48000) < 1e-6)
        recovered += block.samples
    }
    #expect(signal == recovered)
    #expect(pipe.drops == 0)
    let lead = Arrangement(song: song, track: 0, settings: settings, a4: 440, countIn: true)
    let intro = try AudioPipe(lead)
    var ticks = [Float](repeating: 0, count: 4800)
    intro.output(&ticks, count: ticks.count, host: 14, rate: 48000)
    #expect(ticks.contains { $0 > 0.05 })
    #expect(lead.position(0).time < 0)
}

@Test func runningStatusAndTempo() throws {
    let events: [UInt8] = [
        0, 255, 81, 3, 7, 161, 32, 0, 144, 60, 90,
        96, 60, 0, 0, 255, 81, 3, 15, 66, 64, 0, 144, 62, 70, 96, 62, 0, 0, 255, 47, 0,
    ]
    let header: [UInt8] = [
        77, 84, 104, 100, 0, 0, 0, 6, 0, 0, 0, 1, 0, 96, 77, 84, 114, 107, 0, 0, 0, UInt8(events.count),
    ]
    let song = try Song(data: Data(header + events))
    #expect(song.beats == [0, 0.5])
    #expect(song.duration == 1.5)
    #expect(song.tracks[0].notes.last?.velocity == 70)
    for i in 0..<(header.count + events.count) {
        #expect(throws: VozError.self) { try Song(data: Data((header + events).prefix(i))) }
    }
}

@Test func memoM4A() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "memo.m4a")
    do {
        // Minimal CI environments can expose PCM in M4A without an AAC encoder.
        let aac = AVAudioFormat(settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1,
        ])
        let pcm = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let canEncode = aac.map { AVAudioConverter(from: pcm, to: $0) != nil } ?? false
        print("M4A test codec", canEncode ? "AAC" : "PCM")
        let out =
            try canEncode
            ? AVAudioFile(
                forWriting: url,
                settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 96000,
                ]) : AudioAnalysis.wave(url, rate: 44100)
        var s = Signal()
        for _ in 0..<20 { try AudioAnalysis.write(s.block(220, rate: 44100), to: out) }
    }
    let contents = try Data(contentsOf: url)
    #expect(String(decoding: contents[4..<8], as: UTF8.self) == "ftyp")
    let archive = Archive(root: dir.appending(path: "sessions"))
    let item = try archive.importFile(url)
    let frames = try archive.load(item)
    #expect(frames.filter { abs(($0.hz ?? 0) - 220) < 1 }.count >= 54)
    #expect(item.duration > 1.1)
}

@Test func channelSelectionAndKey() throws {
    let events: [UInt8] = [0, 144, 60, 90, 0, 145, 48, 80, 96, 144, 60, 0, 0, 145, 48, 0, 0, 255, 47, 0]
    let header: [UInt8] = [
        77, 84, 104, 100, 0, 0, 0, 6, 0, 0, 0, 1, 0, 96, 77, 84, 114, 107, 0, 0, 0, UInt8(events.count),
    ]
    let song = try Song(data: Data(header + events))
    #expect(song.tracks.count == 2)
    #expect(song.tracks[1].notes[0].pitch == 48)
    let triad = try Song(data: Song.encode([("test", [Note(0, 1, 60), Note(1, 2, 64), Note(2, 3, 67)])]))
    #expect(triad.key == "C 장조 (추정)")
}

@Test func continuousVibrato() throws {
    // 60 ms windows at the actual streaming hop, including a weak fundamental,
    // DC, broadband noise and a low-level third partial.
    let analyzer = StreamAnalyzer(rate: 44100)
    let mic = StreamAnalyzer(rate: 44100, pitch: LivePitchEngine())
    var live = [Frame]()
    var frames = [Frame]()
    var s = Signal()
    for block in 0..<200 {
        let time = Double(block) * 0.06
        let hz = block < 100 ? 196.0 : 392.0
        var x = s.block(
            hz, rate: 44100, fundamental: block < 100 ? 0.055 : 0.75,
            second: block < 100 ? 0.78 : 0.12, noise: 0.085, vibrato: true, time: time)
        for i in x.indices {
            x[i] += 0.03 + 0.01 * Float(sin(6 * .pi * hz * (time + Double(i) / 44100)))
        }
        analyzer.push(x) { frames.append($0) }
        mic.push(x) { live.append($0) }
    }
    let voiced = frames.filter { $0.hz != nil }
    let errors = voiced.filter { abs(log2(($0.hz ?? 1) / ($0.time < 6 ? 196 : 392))) > 0.5 }
    print("Streaming:", frames.count, "voiced", voiced.count, "octave errors", errors.count)
    let accepted = live.filter { $0.hz != nil }
    let liveErrors = accepted.filter { abs(log2(($0.hz ?? 1) / ($0.time < 6 ? 196 : 392))) > 0.5 }
    print("Live:", live.count, "voiced", accepted.count, "octave errors", liveErrors.count)
    #expect(accepted.count > 580)
    #expect(Double(liveErrors.count) / Double(accepted.count) < 0.01)
    #expect(frames.count == 598)
    #expect(voiced.count > 580)
    #expect(Double(errors.count) / Double(voiced.count) < 0.01)
}

@Test func archiveReport() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = Archive(root: root)
    let frames = (0..<50).map { Frame(Double($0) / 50, $0 < 30 ? 440 : nil) }
    let report = Scoring.evaluate([Note(0, 0.5, 69), Note(0.5, 1, 72)], frames: frames)
    let item = Session(title: "연습", duration: 1, a4: 440, report: report)
    try store.save(item, frames: frames)
    let entry = try #require(try store.list().first)
    #expect(entry.report?.weak.count == 1)
    #expect(entry.report?.pitch == 50)
    #expect(try store.load(item).last?.hz == nil)
    #expect(!FileManager.default.fileExists(atPath: store.audio(item).path))
    let excluded = try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    #if os(macOS)
        // In sandboxed tests under /tmp the backup service may be unavailable
        // even though Foundation has persisted the exclusion on disk.
        let marker = getxattr(root.path, "com.apple.metadata:com_apple_backup_excludeItem", nil, 0, 0, 0)
        #expect(excluded || marker > 0)
    #else
        #expect(excluded)
    #endif
}

// One 48 kHz stream hop. Levels are RMS dBFS, including for white noise.
private func hops(_ count: Int, db: Double, hz: Double = 200, noiseDb: Double? = nil) -> [Float] {
    let amplitude = pow(10, db / 20) * sqrt(2)
    let noise = noiseDb.map { pow(10, $0 / 20) * sqrt(3) } ?? 0
    var seed = UInt64(43)
    return (0..<(960 * count)).map { i in
        seed = seed &* 6_364_136_223_846_793_005 &+ 1
        let random = Double(seed >> 32) / 2_147_483_648 - 1
        return Float(amplitude * sin(2 * .pi * hz * Double(i) / 48000) + noise * random)
    }
}

private func stream(_ input: [Float], pitch: any PitchEngine = LivePitchEngine()) -> [Frame] {
    var frames = [Frame]()
    let analyzer = StreamAnalyzer(rate: 48000, pitch: pitch)
    for i in stride(from: 0, to: input.count, by: 1024) {
        analyzer.push(Array(input[i..<min(input.count, i + 1024)])) { frames.append($0) }
    }
    return frames
}

@Test func microphoneGate() {
    let ambient = hops(50, db: -44)
    let offline = stream(ambient, pitch: MPM())
    #expect(offline.allSatisfy { $0.hz != nil })
    let background = stream(ambient + hops(50, db: -120, noiseDb: -44))
    #expect(background.allSatisfy { $0.hz == nil })
    for length in 1...2 {
        for offset in [0, 240, 480, 720] {
            var clicks = [Float](repeating: 0, count: 960 * length)
            clicks[0] = 0.9
            clicks[clicks.count - 1] = -0.9
            for burst in [
                clicks, hops(length, db: -12, noiseDb: -15), hops(length, db: -20), hops(length, db: -20, hz: 800),
            ] {
                var input = ambient
                input.replaceSubrange((9600 + offset)..<(9600 + offset + burst.count), with: burst)
                #expect(stream(input).allSatisfy { $0.hz == nil }, "burst \(length) hops offset \(offset)")
            }
        }
    }
    let voice = hops(50, db: -20, hz: 250)
    let direct = stream(voice)
    let original = stream(voice, pitch: MPM())
    #expect(direct.prefix(2).allSatisfy { $0.hz == nil })
    #expect(direct.dropFirst(2).elementsEqual(original.dropFirst(2)))
    #expect(direct.compactMap(\.hz).count == 46)
    print("Mic -44 dBFS voiced", background.compactMap(\.hz).count, "/", background.count,
          "-20 dBFS voiced", direct.compactMap(\.hz).count, "/", direct.count)
}

@Test func adaptiveNoiseFloor() {
    let mic = LivePitchEngine()
    let background = stream(hops(150, db: -120, noiseDb: -38), pitch: mic)
    #expect(background.allSatisfy { $0.hz == nil })
    let floor = mic.noiseFloorDb
    #expect(abs(floor + 38) < 0.3)
    #expect(abs(mic.thresholdDb - floor - 10) < 1e-6)
    // Strong enough to clear -36 dBFS and the NSDF test, only 9 dB above ambient.
    let near = hops(30, db: -29, noiseDb: -38)
    let quietRoom = stream(near)
    #expect(quietRoom.contains { $0.hz != nil })
    #expect(quietRoom.allSatisfy { $0.db > -36 && $0.db < mic.thresholdDb && $0.confidence >= 0.85 })
    let weak = stream(near, pitch: mic)
    #expect(weak.allSatisfy { $0.hz == nil })
    #expect(mic.noiseFloorDb == floor)
    let direct = stream(hops(50, db: -18, noiseDb: -38), pitch: mic)
    #expect(direct.compactMap(\.hz).count == 46)
    #expect(abs(mic.thresholdDb - floor - 6) < 1e-6)
    #expect(mic.noiseFloorDb == floor)
    print("Floor", floor, "onset", floor + 10, "hold", mic.thresholdDb,
          "weak voiced", weak.compactMap(\.hz).count, "/", weak.count,
          "direct voiced", direct.compactMap(\.hz).count, "/", direct.count)
    mic.reset()
    #expect(mic.noiseFloorDb == -65)
    #expect(mic.thresholdDb == -36)
}

@Test func presetsAndOnsetContinuity() {
    for (mode, start, hold, confidence) in [
        (VoiceFocus.direct, -36.0, -42.0, 0.85), (.normal, -42, -48, 0.82), (.sensitive, -50, -55, 0.78),
    ] {
        let settings = GateSettings(focus: mode, adjustment: 1)
        var gate = VoiceGate(settings)
        #expect(gate.thresholdDb == start + 1)
        func feed(_ hz: Double, _ db: Double, _ nsdf: Double) -> Bool {
            gate.accept(Frame(0, hz, confidence: nsdf, db: db), vocalEnergy: true)
        }
        #expect(!feed(200, -20, confidence - 0.001))
        #expect(!feed(200, -20, confidence))
        #expect(!feed(200, -20, confidence))
        #expect(!feed(300, -20, confidence))
        #expect(!feed(300, -20, confidence))
        #expect(feed(300, -20, confidence))
        #expect(gate.thresholdDb == hold + 1)
        #expect(feed(300, hold + 2, 0.78))
        #expect(!feed(300, hold + 1, 0.78))
        #expect(!feed(300, hold + 2, 1))
        #expect(gate.thresholdDb == start + 1)
    }
}

@Test func harmonicGate() {
    for f in [60.0, 3000, 4000] {
        let signal = hops(15, db: -20, hz: f)
        #expect(stream(signal).allSatisfy { $0.hz == nil })
    }
    let bass = zip(hops(15, db: -20, hz: 60), hops(15, db: -22, hz: 120)).map(+)
    #expect(stream(bass).dropFirst(2).allSatisfy { abs(($0.hz ?? 0) - 60) < 1 })
}

@Test func displayHysteresisAndGrace() {
    let tuning = Tuning(a4: 442)
    for speed in DisplaySpeed.allCases {
        var display = DisplayPitchStabilizer()
        func feed(_ midi: Double?) -> Frame {
            display.update(Frame(0, midi.map(tuning.hz)), tuning: tuning, speed: speed)
        }
        _ = feed(69)
        for i in 0..<100 {
            _ = feed(i.isMultiple(of: 2) ? 69.45 : 69.55)
            #expect(display.key == 69)
        }
        for _ in 0..<30 { _ = feed(69.68) }
        #expect(display.key == 70)
        for _ in 0..<30 { _ = feed(69.42) }
        #expect(display.key == 70)
        for _ in 0..<9 {
            #expect(feed(nil).hz == nil)
            #expect(display.key == 70)
        }
        _ = feed(nil)
        #expect(display.key == nil)
        #expect(display.midi == nil)
    }
}

@Test func displayJumpAndExtrema() throws {
    var display = DisplayPitchStabilizer()
    let t = Tuning()
    func feed(_ midi: Double, confidence: Double = 1) {
        _ = display.update(Frame(0, t.hz(midi), confidence: confidence))
    }
    for _ in 0..<5 { feed(69) }
    #expect(display.low == nil && display.high == nil)
    feed(69)
    #expect(display.low == 440 && display.high == 440)
    let base = display.keyboardBase
    for spike in [52.0, 88] {
        feed(spike)
        #expect(display.key == 69)
        for _ in 0..<8 { feed(69) }
    }
    feed(76)
    #expect(display.key == 69)
    feed(76)
    #expect(display.key == 76)
    #expect(display.keyboardBase == base)
    for _ in 0..<8 { feed(76, confidence: 0.84) }
    #expect(display.low == 440 && display.high == 440)
    for _ in 0..<6 { feed(76, confidence: 0.85) }
    #expect(abs(try #require(display.high) - t.hz(76)) < 0.001)
    feed(86)
    feed(86)
    #expect(display.keyboardBase != base)
    #expect((display.keyboardBase..<(display.keyboardBase + 36)).contains(86))
}

@Test func displaySpeedAndRawPitch() throws {
    let tuning = Tuning()
    var responses = [Double]()
    for speed in DisplaySpeed.allCases {
        var display = DisplayPitchStabilizer()
        for i in 0..<6 { _ = display.update(Frame(Double(i) / 50, 440), speed: speed) }
        let input = Frame(0.12, tuning.hz(69.4), confidence: 0.95, db: -20)
        var output = input
        for _ in 0..<3 { output = display.update(input, speed: speed) }
        #expect(input.hz == tuning.hz(69.4))
        #expect(output.time == input.time && output.confidence == input.confidence && output.db == input.db)
        let cents = (tuning.midi(try #require(output.hz)) - 69) * 100
        #expect(cents > 0 && cents < 40)
        responses.append(cents)
    }
    #expect(responses[0] < responses[1] && responses[1] < responses[2])
    print("Display after 3 hops of +40 cents", responses)
}
