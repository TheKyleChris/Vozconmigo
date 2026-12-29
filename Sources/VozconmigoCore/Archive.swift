import AVFoundation
import Foundation

public struct Session: Codable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let date: Date
    public let duration: Double
    public let report: Report?
    public let a4: Double
    public init(title: String, duration: Double, a4: Double, report: Report? = nil) {
        self.id = UUID()
        self.date = Date()
        self.title = title
        self.duration = duration
        self.report = report
        self.a4 = a4
    }
}

public struct Archive: Sendable {
    public let root: URL
    public init(root: URL = URL.applicationSupportDirectory.appending(path: "Vozconmigo/Sessions")) {
        self.root = root
    }
    private func folder(_ item: Session) -> URL { root.appending(path: item.id.uuidString) }
    public func audio(_ item: Session) -> URL { folder(item).appending(path: "voice.wav") }
    public func list() throws -> [Session] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )
        .compactMap {
            try? JSONDecoder().decode(Session.self, from: Data(contentsOf: $0.appending(path: "info.json")))
        }
        .sorted { $0.date > $1.date }
    }
    public func delete(_ item: Session) throws { try FileManager.default.removeItem(at: folder(item)) }
    public func save(_ item: Session, frames: [Frame], wav: URL? = nil) throws {
        let fm = FileManager.default
        let temp = root.appending(path: "." + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        do {
            // Session data stays local even on devices with cloud backup enabled.
            var local = root
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try local.setResourceValues(flags)
            if let wav { try fm.copyItem(at: wav, to: temp.appending(path: "voice.wav")) }
            var data = Data("VZP1".utf8)
            data.reserveCapacity(4 + frames.count * 16)
            for f in frames {
                for value in [f.time, f.hz ?? 0, f.confidence, f.db] {
                    withUnsafeBytes(of: Float(value).bitPattern.littleEndian) { data.append(contentsOf: $0) }
                }
            }
            try data.write(to: temp.appending(path: "pitch.vzp"))
            try JSONEncoder().encode(item).write(to: temp.appending(path: "info.json"))
            try fm.moveItem(at: temp, to: folder(item))
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }
    public func load(_ item: Session) throws -> [Frame] {
        let d = try Data(contentsOf: folder(item).appending(path: "pitch.vzp"))
        guard d.prefix(4) == Data("VZP1".utf8), d.count % 16 == 4 else { throw VozError.missing }
        return try d.withUnsafeBytes { raw in
            func value(_ offset: Int) -> Double {
                Double(
                    Float(
                        bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                    ))
            }
            return try stride(from: 4, to: d.count, by: 16).map { i in
                let hz = value(i + 4)
                guard value(i).isFinite, (0...1501).contains(hz), value(i + 12).isFinite else {
                    throw VozError.missing
                }
                return Frame(value(i), hz > 0 ? hz : nil, confidence: value(i + 8), db: value(i + 12))
            }
        }
    }
    public func importFile(_ url: URL, a4: Double = 440) throws -> Session {
        let tmp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let (frames, seconds) = try AudioAnalysis.convert(url, to: tmp)
        let item = Session(title: url.deletingPathExtension().lastPathComponent, duration: seconds, a4: a4)
        try save(item, frames: frames, wav: tmp)
        return item
    }
}

public final class StreamAnalyzer {
    private let pitch: any PitchEngine
    private var buffer = [Float]()
    private let rate: Double
    private let hop: Int
    private var offset = 0
    public init(rate: Double, pitch: any PitchEngine = MPM()) {
        self.pitch = pitch
        self.rate = rate
        hop = max(1, Int((rate / 50).rounded()))
    }
    public func push(_ samples: [Float], emit: (Frame) -> Void) {
        buffer.append(contentsOf: samples)
        while buffer.count >= hop * 3 {
            emit(
                pitch.analyze(
                    Array(buffer.prefix(hop * 3)), rate: rate, time: (Double(offset) + Double(hop) * 1.5) / rate))
            buffer.removeFirst(hop)
            offset += hop
        }
    }
}

public enum AudioAnalysis {
    public static func wave(_ url: URL, rate: Double) throws -> AVAudioFile {
        try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ])
    }
    public static func write(_ samples: [Float], to file: AVAudioFile) throws {
        guard let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(samples.count)),
            let dest = b.floatChannelData?[0]
        else { throw VozError.audio }
        b.frameLength = b.frameCapacity
        samples.withUnsafeBufferPointer { src in dest.update(from: src.baseAddress!, count: src.count) }
        try file.write(from: b)
    }
    public static func convert(_ url: URL, to wav: URL? = nil) throws -> ([Frame], Double) {
        let input = try AVAudioFile(forReading: url)
        let format = input.processingFormat
        let rate = format.sampleRate
        guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096),
            format.channelCount > 0, rate >= 4000
        else { throw VozError.audio }
        let file = try wav.map { try wave($0, rate: rate) }
        var frames = [Frame]()
        var total = 0
        let analyzer = StreamAnalyzer(rate: rate)
        while input.framePosition < input.length {
            let remaining = input.length - input.framePosition
            try input.read(into: b, frameCount: UInt32(min(remaining, 4096)))
            guard b.frameLength > 0 else { break }
            guard let channels = b.floatChannelData else { throw VozError.audio }
            let n = Int(b.frameLength)
            var mono = [Float](repeating: 0, count: n)
            for ch in 0..<Int(format.channelCount) {
                for i in 0..<n { mono[i] += channels[ch][i] / Float(format.channelCount) }
            }
            if let file { try write(mono, to: file) }
            analyzer.push(mono) { frames.append($0) }
            total += n
        }
        guard total > 0 else { throw VozError.audio }
        return (frames, Double(total) / rate)
    }
}
