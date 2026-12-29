import AVFoundation
import Foundation

#if os(macOS)
    import CoreAudio
    import AudioToolbox
#endif

struct InputChoice: Identifiable {
    let id, name: String
}

@MainActor enum Routing {
    static func inputs() -> [InputChoice] {
        #if os(iOS)
            return (AVAudioSession.sharedInstance().availableInputs ?? []).map {
                InputChoice(id: $0.uid, name: $0.portName)
            }
        #else
            var query = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
            var size: UInt32 = 0
            let system = AudioObjectID(kAudioObjectSystemObject)
            guard AudioObjectGetPropertyDataSize(system, &query, 0, nil, &size) == noErr else { return [] }
            var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
            guard AudioObjectGetPropertyData(system, &query, 0, nil, &size, &ids) == noErr else { return [] }
            return ids.compactMap { id in
                var streams = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyStreams,
                    mScope: kAudioDevicePropertyScopeInput, mElement: 0)
                guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr, size > 0 else {
                    return nil
                }
                var address = AudioObjectPropertyAddress(
                    mSelector: kAudioObjectPropertyName,
                    mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
                var name: Unmanaged<CFString>?
                size = UInt32(MemoryLayout.size(ofValue: name))
                guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr,
                    let name
                else { return nil }
                return InputChoice(id: String(id), name: name.takeRetainedValue() as String)
            }
        #endif
    }
    static func prepare(speaker: Bool, device: String) throws {
        #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord, mode: speaker ? .voiceChat : .measurement,
                options: [.defaultToSpeaker, .mixWithOthers])
            try session.setActive(true)
            let port = session.availableInputs?.first { $0.uid == device }
            if !device.isEmpty && port == nil { throw VozError.audio }
            try session.setPreferredInput(port)
        #endif
    }
    static func release() {
        #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}

struct Batch {
    var frames = [Frame]()
    var gateDb: Double?
    var seconds = 0.0
    var error: String?
}

// The worker queue owns the analyzer and file. The lock is used only by the
// worker and the polling UI, never by either AVAudioEngine callback.
final class Capture: @unchecked Sendable {
    let pipe: AudioPipe
    let rate: Double
    private let queue = DispatchQueue(label: "app.vozconmigo.analysis", qos: .userInitiated)
    private let timer: DispatchSourceTimer
    private let lock = NSLock()
    private var pending = Batch()
    private let analyzer: StreamAnalyzer
    private let microphone: LivePitchEngine
    private var lastDrop = 0
    private var consumed = 0
    private var file: AVAudioFile?
    private var paused = false
    private var written = 0
    init(_ pipe: AudioPipe, rate: Double, gate: GateSettings) {
        self.pipe = pipe
        self.rate = rate
        microphone = LivePitchEngine(settings: gate)
        analyzer = StreamAnalyzer(rate: rate, pitch: microphone)
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(8))
        timer.setEventHandler { [weak self] in self?.drain() }
        timer.resume()
    }
    deinit { timer.cancel() }
    func startFile(_ url: URL) throws {
        try queue.sync {
            written = 0
            paused = false
            file = try AudioAnalysis.wave(url, rate: rate)
        }
    }
    func pause(_ value: Bool) { queue.async { self.paused = value } }
    func closeFile() {
        queue.sync {
            drain()
            file = nil
        }
    }
    func take() -> Batch {
        lock.withLock {
            let result = pending
            pending.frames = []
            pending.error = nil
            return result
        }
    }
    private func drain() {
        // Bound each drain even if the input outpaces analysis.
        for _ in 0..<128 {
            guard let block = pipe.pop() else { break }
            let base = block.host - Double(consumed) / rate
            consumed += block.samples.count
            var batch = [Frame]()
            analyzer.push(block.samples) { f in
                var next = f
                next.time += base
                batch.append(next)
            }
            var warning: String?
            if let file, !paused {
                do {
                    try AudioAnalysis.write(block.samples, to: file)
                    written += block.samples.count
                } catch {
                    paused = true
                    warning = error.localizedDescription
                }
            }
            if lastDrop != pipe.drops {
                lastDrop = pipe.drops
                warning = VozError.overflow.localizedDescription
            }
            lock.withLock {
                pending.frames += batch
                pending.gateDb = microphone.thresholdDb
                pending.seconds = Double(written) / rate
                if let warning { pending.error = warning }
            }
        }
    }
}

// Nonisolated factory keeps real-time callbacks outside MainActor isolation.
private func nodes(_ pipe: AudioPipe, inputRate: Double, output: AVAudioFormat) -> (
    AVAudioSinkNode, AVAudioSourceNode
) {
    var scale = mach_timebase_info_data_t()
    mach_timebase_info(&scale)
    let factor = Double(scale.numer) / Double(scale.denom) / 1e9
    let rate = output.sampleRate
    let sink = AVAudioSinkNode { stamp, n, buffers in
        if let ptr = buffers.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self) {
            pipe.input(ptr, count: Int(n), host: Double(stamp.pointee.mHostTime) * factor, rate: inputRate)
        }
        return noErr
    }
    let source = AVAudioSourceNode(format: output) { _, stamp, n, buffers in
        if let ptr = buffers.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self) {
            pipe.output(ptr, count: Int(n), host: Double(stamp.pointee.mHostTime) * factor, rate: rate)
        }
        return noErr
    }
    return (sink, source)
}

@MainActor final class LiveAudio {
    let engine = AVAudioEngine()
    let capture: Capture
    init(
        plan: Arrangement?, speaker: Bool, device: String, guide: Float, backing: Float, click: Bool,
        gate: GateSettings
    ) throws {
        try Routing.prepare(speaker: speaker, device: device)
        let input = engine.inputNode
        if speaker { try input.setVoiceProcessingEnabled(true) }
        #if os(macOS)
            if !device.isEmpty {
                guard var id = AudioDeviceID(device), let unit = input.audioUnit,
                    AudioUnitSetProperty(
                        unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id,
                        UInt32(MemoryLayout.size(ofValue: id))) == noErr
                else { throw VozError.audio }
            }
        #endif
        let format = input.outputFormat(forBus: 0)
        let outputRate = engine.outputNode.inputFormat(forBus: 0).sampleRate
        guard format.channelCount > 0, format.sampleRate > 0, !format.isInterleaved,
            format.commonFormat == .pcmFormatFloat32, outputRate > 0,
            let output = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 1)
        else { throw VozError.audio }
        let pipe = try AudioPipe(plan)
        pipe.levels(guide: guide, backing: backing, click: click)
        let (sink, source) = nodes(pipe, inputRate: format.sampleRate, output: output)
        engine.attach(sink)
        engine.attach(source)
        engine.connect(input, to: sink, format: format)
        engine.connect(source, to: engine.mainMixerNode, format: output)
        capture = Capture(pipe, rate: format.sampleRate, gate: gate)
        engine.prepare()
        try engine.start()
    }
    func stop() { engine.stop() }
}
