import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum Page: String, CaseIterable {
    case free = "자유 연습"
    case song = "곡 연습"
    case history = "기록"
    case settings = "설정"
    var icon: String {
        switch self {
        case .free: "waveform"
        case .song: "music.note.list"
        case .history: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }
}

struct WaveDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.wav] }
    var data: Data
    init(_ url: URL) throws { data = try Data(contentsOf: url, options: .mappedIfSafe) }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

func stamp(_ seconds: Double) -> String {
    let s = max(0, Int(seconds))
    return String(format: "%02d:%02d", s / 60, s % 60)
}

@MainActor final class Studio: ObservableObject {
    @Published var importing = false
    @Published var pickMIDI = false
    @Published var deleting: Session?
    @Published var distribution = [(Int, Double)]()
    @Published var page = Page.free
    @Published var notation = Notation(rawValue: UserDefaults.standard.string(forKey: "notation") ?? "") ?? .korean
    {
        didSet { UserDefaults.standard.set(notation.rawValue, forKey: "notation") }
    }
    @Published var flats = UserDefaults.standard.bool(forKey: "flats") {
        didSet { UserDefaults.standard.set(flats, forKey: "flats") }
    }
    @Published var a4 = UserDefaults.standard.object(forKey: "a4") as? Double ?? 440 {
        didSet { UserDefaults.standard.set(a4, forKey: "a4") }
    }
    @Published var speaker = UserDefaults.standard.object(forKey: "speaker") as? Bool ?? true {
        didSet { UserDefaults.standard.set(speaker, forKey: "speaker") }
    }
    @Published var detectHumming = UserDefaults.standard.object(forKey: "detectHumming") as? Bool ?? true {
        didSet { UserDefaults.standard.set(detectHumming, forKey: "detectHumming") }
    }
    var tuning: Tuning { Tuning(notation, flats: flats, a4: a4) }
    @Published var focus = VoiceFocus(rawValue: UserDefaults.standard.string(forKey: "voiceFocus") ?? "") ?? .direct
    {
        didSet { UserDefaults.standard.set(focus.rawValue, forKey: "voiceFocus") }
    }
    @Published var gateAdjustment = UserDefaults.standard.double(forKey: "gateAdjustment") {
        didSet { UserDefaults.standard.set(gateAdjustment, forKey: "gateAdjustment") }
    }
    @Published var displaySpeed =
        DisplaySpeed(rawValue: UserDefaults.standard.string(forKey: "displaySpeed") ?? "") ?? .stable
    {
        didSet { UserDefaults.standard.set(displaySpeed.rawValue, forKey: "displaySpeed") }
    }
    var gate: GateSettings {
        GateSettings(focus: focus, adjustment: gateAdjustment, detectHumming: detectHumming && page == .free)
    }
    @Published var device = ""
    @Published var inputs = [InputChoice]()
    @Published var message: String?
    @Published var busy = false
    @Published var requesting = false
    @Published var running = false
    @Published var recording = false
    @Published var paused = false
    @Published var seconds = 0.0
    @Published var live = [Frame]()
    @Published private(set) var display = DisplayPitchStabilizer()
    @Published private(set) var gateDb: Double?
    @Published var clock = 0.0
    @Published var song = Song.exercise(0)
    @Published var title = Song.exercises[0]
    @Published var track = 0
    @Published var settings = Practice()
    @Published var guide: Float = 0.6 { didSet { levels() } }
    @Published var backing: Float = 0.55 { didSet { levels() } }
    @Published var click = false { didSet { levels() } }
    @Published var lead = true
    @Published var loop = false
    @Published var a = 0.0
    @Published var b = Song.exercise(0).duration
    @Published var plan: Arrangement?
    @Published var result: Report?
    @Published var sessions = [Session]()
    @Published var selected: Session?
    @Published var history = [Frame]()
    @Published var position = 0.0
    @Published var playing = false
    @Published var hasAudio = false
    @Published var export: WaveDocument?
    @Published var exporting = false
    let archive = Archive()
    private var audio: LiveAudio?
    private var player: AVAudioPlayer?
    private var temp: URL?
    private var scored = [Frame]()
    private var pass = 0
    private var origin = 0.0
    private var lastPass = [Frame]()

    var targets: [Note] { settings.transpose(song.tracks[track].notes, vocal: true) }
    var target: Note? { plan?.targets.last { $0.start <= clock && clock < $0.end } }
    func levels() { audio?.capture.pipe.levels(guide: guide, backing: backing, click: click) }
    func clear() {
        live = []
        display = DisplayPitchStabilizer()
        gateDb = nil
    }
    func setSong(_ new: Song, name: String) {
        song = new
        title = name
        a = 0
        b = new.duration
        track = 0
        loop = false
        result = nil
        clock = 0
        clear()
    }
    func start(songMode: Bool = false, record: Bool = false) async {
        guard !requesting, !busy, !running else { return }
        requesting = true
        defer { requesting = false }
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard allowed else {
            message = "시스템 설정에서 마이크 접근을 허용해 주세요."
            return
        }
        guard page == (songMode ? .song : .free) else { return }
        do {
            stopPlayer()
            if songMode {
                guard !loop || b - a >= 0.15 else {
                    message = "A와 B 사이를 0.15초 이상으로 설정해 주세요."
                    return
                }
                let arrangement = Arrangement(
                    song: song, track: track, settings: settings, a4: a4, countIn: lead, range: loop ? a..<b : nil)
                guard !arrangement.targets.isEmpty else {
                    message = "구간 안에 목표 음표가 없어요."
                    return
                }
                plan = arrangement
                result = nil
            }
            origin = 0
            lastPass = []
            pass = 0
            scored = []
            clock = (plan?.start ?? 0) - (plan?.lead ?? 0)
            clear()
            // Free practice has no backing track to cancel. Speech processing
            // can suppress a sustained hum before it even reaches the detector.
            audio = try LiveAudio(
                plan: plan, speaker: songMode && speaker, device: device, guide: guide, backing: backing, click: click,
                gate: gate)
            running = true
            inputs = Routing.inputs()
            if record { startRecording() }
        } catch {
            plan = nil
            Routing.release()
            message = error.localizedDescription + "\n입력 장치 또는 정밀 측정 모드를 확인해 주세요."
        }
    }
    func startRecording() {
        guard let audio, !recording, plan == nil else { return }
        do {
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
            try audio.capture.startFile(url)
            temp = url
            recording = true
            seconds = 0
            paused = false
            clear()
        } catch { message = error.localizedDescription }
    }
    func pause() {
        paused.toggle()
        audio?.capture.pause(paused)
    }
    func finishRecording() {
        guard let temp, recording else { return }
        audio?.capture.closeFile()
        self.temp = nil
        recording = false
        paused = false
        importURL(temp, midi: false, recorded: true)
    }
    func stop() {
        if recording { finishRecording() }
        audio?.stop()
        audio = nil
        if running { Routing.release() }
        running = false
        if let plan, plan.loop && !lastPass.isEmpty {
            // Save the last complete take instead of grading the partial
            // next pass that was in progress when the user pressed stop.
            scored = lastPass
            clock = plan.end
        }
        lastPass = []
        if let plan, !scored.isEmpty {
            let evaluation = Scoring.evaluate(plan.targets, frames: scored, tuning: tuning, speed: plan.speed)
            result = evaluation
            let item = Session(
                title: title, duration: max(0, clock - plan.start) / plan.speed, a4: a4, report: evaluation)
            let points = scored.map { f in
                var point = f
                point.time = (f.time - plan.start) / plan.speed
                return point
            }
            do {
                try archive.save(item, frames: points)
                reload()
            } catch { message = error.localizedDescription }
        }
        plan = nil
        scored = []
    }
    func tick() {
        if playing, let player {
            position = player.currentTime
            if !player.isPlaying {
                playing = false
                position = player.duration
            }
        }
        guard let audio, running else { return }
        guard audio.engine.isRunning else {
            stop()
            message = "오디오 경로가 변경됐습니다. 마이크를 다시 시작해 주세요."
            return
        }
        let batch = audio.capture.take()
        if let error = batch.error { message = error }
        if recording && seconds != batch.seconds { seconds = batch.seconds }
        if origin == 0 {
            origin = audio.capture.pipe.origin
            if origin == 0 && plan == nil { origin = batch.frames.first?.time ?? 0 }
        }
        guard origin > 0 else { return }
        for var f in batch.frames {
            let elapsed = f.time - origin
            if let plan {
                let pos = plan.position(elapsed)
                if pos.pass != pass {
                    if !scored.isEmpty {
                        result = Scoring.evaluate(plan.targets, frames: scored, tuning: tuning, speed: plan.speed)
                    }
                    lastPass = scored
                    pass = pos.pass
                    scored = []
                    clear()
                }
                f.time = pos.time
                if pos.time >= plan.start && pos.time < plan.end { scored.append(f) }
            } else {
                f.time = elapsed
            }
            // Scoring and persistence above consume only the unsmoothed estimate.
            live.append(display.update(f, tuning: tuning, speed: displaySpeed))
        }
        if !batch.frames.isEmpty { gateDb = batch.gateDb }
        if live.count > 650 { live.removeFirst(live.count - 650) }
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time()) - origin
        if let plan {
            clock = plan.position(now).time
            if !plan.loop && now * plan.speed - plan.lead >= plan.end - plan.start + 0.15 {
                clock = plan.end
                stop()
            }
        } else if !batch.frames.isEmpty {
            clock = now
        }
    }
    func reload() {
        do { sessions = try archive.list() } catch { message = error.localizedDescription }
    }
    func importURL(_ url: URL, midi: Bool, recorded: Bool = false) {
        let store = archive
        let reference = a4
        busy = true
        Task {
            defer { busy = false }
            let scope = url.startAccessingSecurityScopedResource()
            defer { if scope { url.stopAccessingSecurityScopedResource() } }
            do {
                if midi {
                    let new = try await Task.detached(priority: .userInitiated) {
                        try Song(data: Data(contentsOf: url, options: .mappedIfSafe))
                    }.value
                    setSong(new, name: url.deletingPathExtension().lastPathComponent)
                } else {
                    let item = try await Task.detached(priority: .userInitiated) {
                        if !recorded { return try store.importFile(url, a4: reference) }
                        let (frames, duration) = try AudioAnalysis.convert(url)
                        let item = Session(title: "자유 연습", duration: duration, a4: reference)
                        try store.save(item, frames: frames, wav: url)
                        try? FileManager.default.removeItem(at: url)
                        return item
                    }.value
                    reload()
                    if !recorded {
                        page = .history
                        open(item)
                    }
                }
            } catch { message = error.localizedDescription }
        }
    }
    func open(_ item: Session) {
        stopPlayer()
        do {
            history = try archive.load(item)
            let t = Tuning(a4: item.a4)
            var bins = [Int: Double]()
            for f in history {
                if let hz = f.hz { bins[Int(t.midi(hz).rounded()) / 12 * 12, default: 0] += 0.02 }
            }
            distribution = bins.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            selected = item
            position = 0
            hasAudio = FileManager.default.fileExists(atPath: archive.audio(item).path)
        } catch { message = error.localizedDescription }
    }
    var historyIndex: Int {
        var lower = 0
        var upper = history.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if history[mid].time < position { lower = mid + 1 } else { upper = mid }
        }
        if lower > 0
            && (lower == history.count || position - history[lower - 1].time <= history[lower].time - position)
        {
            return lower - 1
        }
        return lower
    }
    func togglePlayer() {
        guard let selected else { return }
        if playing {
            player?.pause()
            playing = false
            return
        }
        do {
            #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, options: .mixWithOthers)
                try session.setActive(true)
            #endif
            if player == nil { player = try AVAudioPlayer(contentsOf: archive.audio(selected)) }
            if position >= selected.duration - 0.01 { position = 0 }
            player?.currentTime = position
            playing = player?.play() == true
            if !playing { throw VozError.audio }
        } catch { message = error.localizedDescription }
    }
    func seek(_ t: Double) {
        position = t
        player?.currentTime = t
    }
    func stopPlayer() {
        player?.stop()
        if player != nil { Routing.release() }
        player = nil
        playing = false
    }
    func refreshDevices() async {
        #if os(iOS)
            guard await AVAudioApplication.requestRecordPermission() else {
                message = "설정에서 마이크 권한을 허용해 주세요."
                return
            }
            guard page == .settings else { return }
            do { try Routing.prepare(speaker: speaker, device: "") } catch {
                message = error.localizedDescription
                return
            }
            defer { Routing.release() }
        #endif
        inputs = Routing.inputs()
        if !inputs.contains(where: { $0.id == device }) { device = "" }
    }
    func remove(_ item: Session) {
        if selected?.id == item.id {
            stopPlayer()
            selected = nil
            history = []
        }
        do {
            try archive.delete(item)
            reload()
        } catch { message = error.localizedDescription }
    }
    func share(_ item: Session) {
        do {
            export = try WaveDocument(archive.audio(item))
            exporting = true
        } catch { message = error.localizedDescription }
    }
}
