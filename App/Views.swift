import AVFoundation
import SwiftUI

struct FreeView: View {
    @ObservedObject var studio: Studio
    let pick: () -> Void
    var body: some View {
        Readout(studio: studio)
        VStack(spacing: 12) {
            if studio.recording {
                Label((studio.paused ? "일시정지  " : "녹음 중  ") + stamp(studio.seconds), systemImage: "record.circle")
                    .foregroundStyle(.red).monospacedDigit()
                HStack {
                    Button(
                        studio.paused ? "계속 녹음" : "일시정지", systemImage: studio.paused ? "play.fill" : "pause.fill"
                    ) { studio.pause() }
                    Button("종료 및 저장", systemImage: "stop.fill") { studio.finishRecording() }.buttonStyle(
                        .borderedProminent)
                }
            } else {
                HStack {
                    Button(
                        studio.running ? "마이크 끄기" : "마이크 켜기", systemImage: studio.running ? "mic.slash" : "mic.fill"
                    ) {
                        if studio.running { studio.stop() } else { Task { await studio.start() } }
                    }.buttonStyle(.borderedProminent)
                    Button("녹음", systemImage: "record.circle") {
                        if studio.running {
                            studio.startRecording()
                        } else {
                            Task { await studio.start(record: true) }
                        }
                    }.tint(.red)
                }
                Button("녹음 파일 불러오기", systemImage: "square.and.arrow.down", action: pick)
                if studio.busy { Text("분석과 저장을 진행하고 있어요.").font(.caption) }
            }
        }.buttonStyle(.bordered).controlSize(.large).disabled(studio.busy || studio.requesting).panel()
        if let latest = studio.sessions.first, latest.report == nil && !studio.recording {
            Button("최근 녹음 열기 · " + stamp(latest.duration), systemImage: "clock.arrow.circlepath") {
                studio.page = .history
                studio.open(latest)
            }.buttonStyle(.plain).foregroundStyle(Color.voice)
        }
        Text("마이크를 켜고 한 음을 길게 불러 보세요. 녹음을 종료하면 기록에서 다시 들을 수 있어요.")
            .font(.subheadline).foregroundStyle(.secondary)
    }
}

struct SongView: View {
    @ObservedObject var studio: Studio
    let pick: () -> Void
    var body: some View {
        if !studio.running {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Menu("내장 연습곡", systemImage: "music.note") {
                        ForEach(Song.exercises.indices, id: \.self) { i in
                            Button(Song.exercises[i]) { studio.setSong(Song.exercise(i), name: Song.exercises[i]) }
                        }
                    }.fixedSize()
                    Spacer()
                    Button("MIDI 열기", systemImage: "folder", action: pick)
                }.buttonStyle(.bordered)
                Text(studio.title).font(.title2.bold())
                Picker("보컬 트랙", selection: $studio.track) {
                    ForEach(studio.song.tracks.indices, id: \.self) { i in
                        Text(studio.song.tracks[i].name).tag(i)
                    }
                }.pickerStyle(.menu)
                let pitches = studio.targets.map(\.pitch)
                let t = studio.tuning
                let original = studio.song.tracks[studio.track].notes.map(\.pitch)
                LabeledContent("원곡 음역", value: t.name(original.min() ?? 60) + " – " + t.name(original.max() ?? 60))
                LabeledContent("목표 음역", value: t.name(pitches.min() ?? 60) + " – " + t.name(pitches.max() ?? 60))
                LabeledContent("원곡", value: studio.song.key + " · " + String(format: "%.1f BPM", studio.song.bpm))
                Divider()
                Stepper(
                    "반주 키  \(studio.settings.key.formatted(.number.sign(strategy: .always())))",
                    value: $studio.settings.key, in: -12...12)
                Stepper(
                    "목표 옥타브  \(studio.settings.octave.formatted(.number.sign(strategy: .always())))",
                    value: $studio.settings.octave, in: -2...2)
                LabeledContent("속도", value: String(format: "%.0f%%", studio.settings.speed * 100))
                Slider(value: $studio.settings.speed, in: 0.5...1.5, step: 0.05)
                Toggle("4박 카운트인", isOn: $studio.lead)
                Toggle("A–B 구간 반복", isOn: $studio.loop)
                if studio.loop {
                    HStack {
                        Text("A  " + stamp(studio.a))
                        Slider(value: $studio.a, in: 0...studio.song.duration)
                    }
                    HStack {
                        Text("B  " + stamp(studio.b))
                        Slider(value: $studio.b, in: 0...studio.song.duration)
                    }
                }
            }.panel().disabled(studio.busy || studio.requesting)
        } else {
            HStack {
                Text(studio.title).bold()
                Spacer()
                if let p = studio.plan, studio.clock < p.start {
                    Text("준비  \(Int(ceil((p.start-studio.clock)/p.speed)))초")
                } else {
                    Text(stamp(studio.clock) + " / " + stamp(studio.plan?.end ?? 0)).monospacedDigit()
                }
            }
            Readout(studio: studio, songMode: true)
        }
        VStack(spacing: 13) {
            Button(studio.running ? "종료 및 평가" : "연습 시작", systemImage: studio.running ? "stop.fill" : "play.fill") {
                if studio.running { studio.stop() } else { Task { await studio.start(songMode: true) } }
            }.controlSize(.large).buttonStyle(.borderedProminent).disabled(studio.requesting || studio.busy)
            HStack {
                Text("가이드")
                Slider(value: $studio.guide)
            }
            HStack {
                Text("반주")
                Slider(value: $studio.backing)
            }
            Toggle("메트로놈", isOn: $studio.click)
        }.panel()
        if let report = studio.result { ResultView(report: report) }
        Text("곡 연습은 음정과 평가만 기록해요. 보라색은 목표 음, 청록색은 내 목소리예요. 보컬 트랙만 있는 파일은 같은 선율을 반주로도 재생해요. 채점에는 단선율 트랙을 권장해요.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

struct ResultView: View {
    let report: Report
    func pct(_ x: Double?) -> String { x.map { String(format: "%.0f%%", $0) } ?? "—" }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("연습 결과", systemImage: "chart.bar.fill").font(.title3.bold())
            Text(report.feedback).foregroundStyle(.secondary)
            Divider()
            LabeledContent("음정 정확도", value: pct(report.pitch))
            LabeledContent("박자 정확도", value: pct(report.rhythm))
            LabeledContent("음표 유지율", value: pct(report.sustain))
            LabeledContent("완창률", value: pct(report.completion))
            LabeledContent("옥타브 일치율", value: pct(report.octave))
            LabeledContent("저음 · 중음 · 고음", value: report.bands.map(pct).joined(separator: " / "))
            LabeledContent("전체 키 차이", value: report.keyOffset.map { String(format: "%+.2f 반음", $0) } ?? "—")
            LabeledContent("음정 경향", value: report.bias.map { String(format: "%+.0f ¢", $0) } ?? "—")
            LabeledContent("박자 경향", value: report.timing.map { String(format: "%+.0f ms", $0) } ?? "—")
            if !report.weak.isEmpty {
                Divider()
                Text("다시 연습할 구간 · 원곡 시간").font(.headline)
                ForEach(report.weak.indices.prefix(10), id: \.self) { i in
                    let spot = report.weak[i]
                    LabeledContent(String(format: "%.2f – %.2f초", spot.start, spot.end), value: spot.reason)
                }
            }
        }.monospacedDigit().panel()
    }
}

struct HistoryView: View {
    @ObservedObject var studio: Studio
    var body: some View {
        if let item = studio.selected {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(item.title).font(.title3.bold())
                    Spacer()
                    Button("닫기") {
                        studio.stopPlayer()
                        studio.selected = nil
                    }
                }
                let t = Tuning(studio.notation, flats: studio.flats, a4: item.a4)
                let index = studio.historyIndex
                let hz =
                    studio.history.indices.contains(index)
                        && abs(studio.history[index].time - studio.position) < 0.055
                    ? studio.history[index].hz : nil
                LabeledContent(
                    stamp(studio.position) + " / " + stamp(item.duration),
                    value: hz.map { t.name(Int(t.midi($0).rounded())) + String(format: " · %.1f Hz", $0) }
                        ?? "판정 보류"
                )
                .monospacedDigit()
                let window = studio.history.dropFirst(max(0, index - 310)).prefix(620)
                PitchPlot(frames: Array(window), now: studio.position, tuning: t, span: 12, ahead: 0.5)
                Slider(
                    value: Binding(get: { studio.position }, set: studio.seek), in: 0...max(0.001, item.duration))
                if studio.hasAudio {
                    HStack {
                        Button(
                            studio.playing ? "일시정지" : "다시 듣기",
                            systemImage: studio.playing ? "pause.fill" : "play.fill"
                        ) {
                            studio.togglePlayer()
                        }.buttonStyle(.borderedProminent)
                        Spacer()
                        Button("WAV 내보내기", systemImage: "square.and.arrow.up") { studio.share(item) }
                    }
                }
                if !studio.distribution.isEmpty {
                    Divider()
                    Text("음역별 발성 시간").bold()
                    ForEach(studio.distribution.indices, id: \.self) { i in
                        let bin = studio.distribution[i]
                        LabeledContent(
                            t.name(bin.0) + " – " + t.name(bin.0 + 11), value: String(format: "%.1f초", bin.1))
                        ProgressView(value: min(1, bin.1 / max(0.01, item.duration)))
                    }
                }
            }.panel()
            if let report = item.report { ResultView(report: report) }
        }
        if studio.sessions.isEmpty {
            ContentUnavailableView(
                "아직 연습 기록이 없어요", systemImage: "waveform",
                description: Text("자유 연습에서 녹음하거나 오디오 파일을 불러오세요."))
        } else {
            LazyVStack(spacing: 10) {
                ForEach(studio.sessions) { item in
                    HStack {
                        Button {
                            studio.open(item)
                        } label: {
                            HStack {
                                Image(systemName: item.report == nil ? "waveform" : "music.note").foregroundStyle(
                                    Color.voice)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.title).bold()
                                    Text(
                                        item.date.formatted(date: .abbreviated, time: .shortened) + " · "
                                            + stamp(item.duration)
                                    )
                                    .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Button("삭제", systemImage: "trash", role: .destructive) {
                            studio.deleting = item
                        }.labelStyle(.iconOnly)
                    }.panel()
                }
            }.confirmationDialog(
                "이 연습 기록을 삭제할까요?",
                isPresented: Binding(get: { studio.deleting != nil }, set: { if !$0 { studio.deleting = nil } }),
                titleVisibility: .visible, presenting: studio.deleting
            ) { item in
                Button("삭제", role: .destructive) { studio.remove(item) }
            }
        }
    }
}

struct Options: View {
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("마이크 감도", systemImage: "mic").font(.headline)
            Picker("목소리 감지", selection: $studio.focus) {
                ForEach(VoiceFocus.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.menu)
            Stepper(
                String(format: "차단 기준 조정  %+.0f dB", studio.gateAdjustment),
                value: $studio.gateAdjustment, in: GateSettings.adjustmentRange, step: 1)
            Text(String(format: "일반 시작 %.0f dBFS  ·  유지 %.0f dBFS", studio.gate.onsetGateDb, studio.gate.holdGateDb))
                .font(.subheadline.monospacedDigit())
            Text("주변 소리가 잡히면 기준을 높이고, 작은 목소리가 잘 안 잡히면 낮춰 보세요. 시끄러운 곳에서는 기준이 자동으로 올라가요.")
                .foregroundStyle(.secondary)
            Toggle("자유 연습에서 작은 허밍 감지", isOn: $studio.detectHumming)
            if studio.detectHumming {
                Text(String(format: "허밍 시작 %.0f dBFS  ·  유지 %.0f dBFS", studio.gate.humOnsetDb, studio.gate.humHoldDb))
                    .font(.subheadline.monospacedDigit())
                Text("중저음이 일정하게 이어지면 더 작은 소리도 인식해요. 주변 기계음까지 잡히면 꺼 보세요.")
                    .foregroundStyle(.secondary)
            }
            Divider()
            Label("화면 반응 속도", systemImage: "speedometer").font(.headline)
            Picker("화면 반응 속도", selection: $studio.displaySpeed) {
                ForEach(DisplaySpeed.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Text("‘안정’은 떨림을 줄여 중심 음정을 보여줘요. 비브라토를 자세히 보려면 ‘빠름’을 선택하세요. 채점과 녹음에는 영향을 주지 않아요.")
                .foregroundStyle(.secondary)
        }.panel()
        VStack(alignment: .leading, spacing: 16) {
            Label("음이름", systemImage: "music.quarternote.3").font(.headline)
            Picker("표기", selection: $studio.notation) {
                ForEach(Notation.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Picker("임시표", selection: $studio.flats) {
                Text("샵 #").tag(false)
                Text("플랫 ♭").tag(true)
            }.pickerStyle(.segmented)
            Stepper("A4 = \(Int(studio.a4)) Hz", value: $studio.a4, in: 432...446)
            LabeledContent("표시 예시", value: studio.tuning.name(67))
            Text("한국식 옥타브는 국제식보다 두 단계 낮아요. 가온 도(C4)는 2옥타브 도예요.")
                .foregroundStyle(.secondary)
        }.panel()
        VStack(alignment: .leading, spacing: 16) {
            Label("오디오", systemImage: "speaker.wave.2").font(.headline)
            Text("자유 연습은 허밍과 긴 음을 보존하기 위해 정밀 측정을 사용해요. 반주가 있는 곡 연습의 모드를 선택하세요.")
                .foregroundStyle(.secondary)
            Picker("곡 연습 오디오 모드", selection: $studio.speaker) {
                Text("스피커 연습").tag(true)
                Text("정밀 측정").tag(false)
            }.pickerStyle(.segmented)
            Text(
                studio.speaker
                    ? "스피커 반주가 마이크로 되돌아오는 소리를 줄여요. 음성 처리 과정에서 롱톤이나 고음이 약해질 수 있어요."
                    : "에코 제거를 끄고 마이크 신호를 분석해요. 반주가 섞이지 않게 유선 이어폰을 권장해요."
            )
            .foregroundStyle(.secondary)
            Divider()
            Picker("마이크 입력", selection: $studio.device) {
                Text("시스템 기본").tag("")
                ForEach(studio.inputs) { Text($0.name).tag($0.id) }
            }.pickerStyle(.menu)
            Button("입력 장치 새로고침", systemImage: "arrow.clockwise") { Task { await studio.refreshDevices() } }
        }.panel()
        Label("녹음과 분석 결과는 이 기기에만 저장됩니다. 다른 앱의 소리가 섞이면 음정 판정에 영향을 줄 수 있어요.", systemImage: "lock.shield")
            .font(.subheadline).foregroundStyle(.secondary)
    }
}
