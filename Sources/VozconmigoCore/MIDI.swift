import Foundation

public enum VozError: LocalizedError {
    case midi, audio, overflow, missing
    public var errorDescription: String? {
        switch self {
        case .midi: "MIDI를 읽을 수 없습니다. 음표가 있는 SMF 0·1(PPQ) 파일을 선택해 주세요."
        case .audio: "오디오 형식이나 입력 장치를 확인해 주세요."
        case .overflow: "입력이 지연되어 일부 소리가 누락됐습니다. 녹음 상태를 확인해 주세요."
        case .missing: "저장된 분석 파일을 읽을 수 없습니다."
        }
    }
}

public struct Note: Sendable, Equatable {
    public var start, end: Double
    public var pitch: Int
    public var velocity: Int
    public init(_ start: Double, _ end: Double, _ pitch: Int, velocity: Int = 90) {
        self.start = start
        self.end = end
        self.pitch = pitch
        self.velocity = velocity
    }
}

public struct Practice: Sendable {
    public var key = 0, octave = 0
    public var speed = 1.0
    public init() {}
    public func transpose(_ notes: [Note], vocal: Bool) -> [Note] {
        notes.map { Note($0.start, $0.end, $0.pitch + key + (vocal ? 12 * octave : 0), velocity: $0.velocity) }
    }
}

private struct Reader {
    let bytes: [UInt8]
    var index = 0
    mutating func read(_ count: Int = 1) throws -> Int {
        guard index + count <= bytes.count else { throw VozError.midi }
        defer { index += count }
        return bytes[index..<index + count].reduce(0) { $0 << 8 | Int($1) }
    }
    mutating func variable() throws -> Int {
        var value = 0
        for _ in 0..<4 {
            let byte = try read()
            value = (value << 7) | (byte & 127)
            if byte < 128 { return value }
        }
        throw VozError.midi
    }
    mutating func chunk(_ tag: Int) throws -> Reader {
        guard try read(4) == tag else { throw VozError.midi }
        return Reader(bytes: try take(read(4)))
    }
    mutating func take(_ size: Int) throws -> [UInt8] {
        guard index + size <= bytes.count else { throw VozError.midi }
        defer { index += size }
        return Array(bytes[index..<index + size])
    }
}

private func bytes(_ value: Int, _ size: Int) -> [UInt8] {
    (0..<size).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
}
private func variable(_ value: Int) -> [UInt8] {
    var n = value
    var out = [UInt8(n & 127)]
    while n > 127 {
        n >>= 7
        out.insert(UInt8(n & 127) | 128, at: 0)
    }
    return out
}

public struct Song: Sendable {
    public struct Track: Sendable {
        public var name: String
        public var notes: [Note]
    }
    public let tracks: [Track]
    public let bpm: Double
    public let key: String
    public let beats: [Double]
    public let duration: Double
    public let format: Int
    private let raw: Data
    // Preserve all original events, including controllers and lyrics, for lossless export.
    public func data() -> Data { raw }

    public init(data: Data) throws {
        guard data.count <= 32_000_000 else { throw VozError.midi }
        var file = Reader(bytes: Array(data))
        var header = try file.chunk(0x4d54_6864)
        let type = try header.read(2)
        let count = try header.read(2)
        let ppq = try header.read(2)
        guard type == 0 && count == 1 || type == 1 && count > 0, (1...32767).contains(ppq) else {
            throw VozError.midi
        }
        var tempos: [(tick: Int, us: Int)] = [(0, 500000)]
        var signature: String?
        var parts: [(String, [Note])] = []
        var lastTick = 0
        for i in 0..<count {
            var r = try file.chunk(0x4d54_726b)
            var tick = 0
            var status = 0
            var name = "트랙 \(i+1)"
            var active = [Int: (Int, Int)]()
            var channels = [Int: [Note]]()
            while r.index < r.bytes.count {
                tick += try r.variable()
                let first = try r.read()
                if first >= 128 { status = first } else { r.index -= 1 }
                if status == 255 {
                    let meta = try r.read()
                    let length = try r.variable()
                    let payload = try r.take(length)
                    status = 0
                    if meta == 47 { break }
                    if meta == 3, let s = String(bytes: payload, encoding: .utf8), !s.isEmpty { name = s }
                    if meta == 81, length == 3 {
                        let us = payload.reduce(0) { $0 << 8 | Int($1) }
                        guard us > 0 else { throw VozError.midi }
                        tempos.append((tick, us))
                    }
                    if meta == 89, length == 2, signature == nil {
                        let k = Int(Int8(bitPattern: payload[0])) + 7
                        if (0...14).contains(k) {
                            let majors = [
                                "C♭", "G♭", "D♭", "A♭", "E♭", "B♭", "F", "C", "G", "D", "A", "E", "B", "F#", "C#",
                            ]
                            let minors = [
                                "A♭", "E♭", "B♭", "F", "C", "G", "D", "A", "E", "B", "F#", "C#", "G#", "D#", "A#",
                            ]
                            signature = payload[1] == 1 ? minors[k] + " 단조" : majors[k] + " 장조"
                        }
                    }
                } else if status == 240 || status == 247 {
                    let length = try r.variable()
                    _ = try r.take(length)
                    status = 0
                } else {
                    guard (128...239).contains(status) else { throw VozError.midi }
                    let kind = status >> 4
                    let channel = status & 15
                    let pitch = try r.read()
                    let v = kind == 12 || kind == 13 ? 0 : try r.read()
                    guard pitch < 128, v < 128 else { throw VozError.midi }
                    let id = channel * 128 + pitch
                    if kind == 8 || kind == 9 {
                        if let (start, velocity) = active.removeValue(forKey: id), start < tick {
                            channels[channel, default: []].append(
                                Note(Double(start), Double(tick), pitch, velocity: velocity))
                            lastTick = max(lastTick, tick)
                        }
                        if kind == 9 && v > 0 { active[id] = (tick, v) }
                    }
                }
            }
            // SMF 0 combines all channels in one physical track. Expose
            // those channels separately so a singer can isolate the melody.
            if type == 0 && channels.count > 1 {
                for channel in channels.keys.sorted() {
                    parts.append((name + " · CH " + String(channel + 1), channels[channel] ?? []))
                }
            } else if !channels.isEmpty {
                parts.append((name, channels.values.flatMap { $0 }))
            }
        }
        guard !parts.isEmpty, lastTick / ppq < 100_000 else { throw VozError.midi }
        tempos.sort { $0.tick < $1.tick }
        var map = [(tick: Int, sec: Double, unit: Double)]()
        for t in tempos {
            let prev = map.last ?? (0, 0, 0)
            let s = prev.1 + Double(t.tick - prev.0) * prev.2
            map.append((t.tick, s, Double(t.us) / 1e6 / Double(ppq)))
        }
        func seconds(_ tick: Int) -> Double {
            var l = 0
            var h = map.count
            while l + 1 < h {
                let m = (l + h) / 2
                if map[m].tick <= tick { l = m } else { h = m }
            }
            return map[l].sec + Double(tick - map[l].tick) * map[l].unit
        }
        tracks = parts.map { part in
            Track(
                name: part.0,
                notes: part.1.map {
                    Note(seconds(Int($0.start)), seconds(Int($0.end)), $0.pitch, velocity: $0.velocity)
                }.sorted { $0.start < $1.start })
        }
        beats = stride(from: 0, to: lastTick, by: ppq).map(seconds)
        duration = seconds(lastTick)
        bpm = 60e6 / Double(tempos.last(where: { $0.tick == 0 })!.us)
        key = signature ?? Self.estimateKey(tracks)
        format = type
        raw = data
    }

    // Duration-weighted pitch classes, emphasizing the triad. Never override
    // an explicit key signature, and label estimates so they remain distinct.
    private static func estimateKey(_ tracks: [Track]) -> String {
        var weights = [Double](repeating: 0, count: 12)
        for track in tracks {
            for note in track.notes { weights[note.pitch % 12] += note.end - note.start }
        }
        guard weights.filter({ $0 > 0 }).count >= 3 else { return "조성 미지정" }
        let names = ["C", "C#", "D", "E♭", "E", "F", "F#", "G", "A♭", "A", "B♭", "B"]
        var best = -Double.infinity
        var name = ""
        for root in 0..<12 {
            for minor in [false, true] {
                let scale = minor ? [0, 2, 3, 5, 7, 8, 10] : [0, 2, 4, 5, 7, 9, 11]
                var score = 0.0
                for interval in 0..<12 {
                    let factor: Double =
                        switch interval {
                        case 0: 3
                        case 7: 2
                        case scale[2]: 1.8
                        default: scale.contains(interval) ? 1 : -1
                        }
                    score += factor * weights[(root + interval) % 12]
                }
                if score > best {
                    best = score
                    name = names[root] + (minor ? " 단조" : " 장조")
                }
            }
        }
        return name + " (추정)"
    }

    // Encode a constant-tempo score. A single part becomes SMF 0, multiple parts SMF 1.
    public static func encode(_ parts: [(String, [Note])], bpm: Int = 100, cMajor: Bool = false) throws -> Data {
        guard (1...1024).contains(parts.count), (4...500).contains(bpm) else { throw VozError.midi }
        let us = 60_000_000 / bpm
        var output = Array("MThd".utf8) + [0, 0, 0, 6, 0, UInt8(parts.count == 1 ? 0 : 1)]
        output += bytes(parts.count, 2) + bytes(480, 2)
        for (i, part) in parts.enumerated() {
            let name = Array(part.0.utf8)
            var body = [UInt8](arrayLiteral: 0, 255, 3) + variable(name.count) + name
            if i == 0 { body += [0, 255, 81, 3] + bytes(us, 3) }
            if i == 0 && cMajor { body += [0, 255, 89, 2, 0, 0] }
            var events = [(tick: Int, on: Int, note: Note)]()
            for n in part.1 {
                guard n.start >= 0, n.end > n.start, n.end < 36000,
                    (0...127).contains(n.pitch), (1...127).contains(n.velocity)
                else { throw VozError.midi }
                let start = Int((n.start * 480e6 / Double(us)).rounded())
                let end = Int((n.end * 480e6 / Double(us)).rounded())
                events.append((start, 1, n))
                events.append((max(end, start + 1), 0, n))
            }
            events.sort { ($0.tick, $0.on) < ($1.tick, $1.on) }
            var last = 0
            for e in events {
                body += variable(e.tick - last)
                body += [UInt8((e.on == 1 ? 144 : 128) + i % 16), UInt8(e.note.pitch), UInt8(e.note.velocity)]
                last = e.tick
            }
            body += [0, 255, 47, 0]
            output += Array("MTrk".utf8) + bytes(body.count, 4) + body
        }
        return Data(output)
    }

    public static let exercises: [String] = ["장음계", "아르페지오", "롱톤", "옥타브 도약"]
    public static func exercise(_ i: Int) -> Song {
        let pitches = [
            [60, 62, 64, 65, 67, 69, 71, 72, 71, 69, 67, 65, 64, 62, 60],
            [60, 64, 67, 72, 67, 64, 60], [60, 64, 67], [55, 67, 55, 67, 60, 72, 60],
        ][i]
        let step = i == 2 ? 4.8 : 1.2
        let melody = pitches.enumerated().map { idx, p in
            Note(Double(idx) * step, Double(idx + 1) * step - 0.1, p)
        }
        let bass = melody.map { Note($0.start, $0.end, 48, velocity: 60) }
        return try! Song(data: encode([("가이드", melody), ("반주", bass)], cMajor: true))
    }
}
