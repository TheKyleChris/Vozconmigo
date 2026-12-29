import SwiftUI

extension Color {
    static let voice = Color(red: 0.02, green: 0.61, blue: 0.56)
}

extension View {
    func panel() -> some View {
        padding(16)
            .frame(maxWidth: .infinity)
            .background(.background, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(.primary.opacity(0.065)))
    }
}

struct PitchPlot: View {
    let frames: [Frame]
    var notes: [Note] = []
    let now: Double
    let tuning: Tuning
    var span = 7.0
    var ahead = 0.15
    @State private var previousScale: PitchPlotScale?
    var body: some View {
        let begin = now - span * (1 - ahead)
        let end = begin + span
        let points = frames.filter { $0.time >= begin && $0.time <= end }
        let guide = notes.filter { $0.end >= begin && $0.start <= end }
        let pitches = points.compactMap { $0.hz.map(tuning.midi) } + guide.map { Double($0.pitch) }
        let minP = pitches.min() ?? 60
        let maxP = pitches.max() ?? 60
        let scale = PitchPlotScale(low: minP, high: maxP, previous: previousScale)
        PlotCanvas(
            points: points, guide: guide, tuning: tuning, now: now, begin: begin, span: span,
            center: scale.center, extent: scale.extent
        )
        .onChange(of: scale, initial: true) { _, next in previousScale = next }
        .animation(.easeOut(duration: 0.28), value: scale)
        .frame(height: 172)
        .accessibilityLabel("음높이 시간 그래프")
    }
}

private struct PlotCanvas: View, Animatable {
    let points: [Frame]
    let guide: [Note]
    let tuning: Tuning
    let now, begin, span: Double
    nonisolated var center, extent: Double

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(center, extent) }
        set { (center, extent) = (newValue.first, newValue.second) }
    }

    var body: some View {
        Canvas { ctx, size in
            let end = begin + span
            let left = min(110, size.width * 0.30)
            let width = size.width - left
            func x(_ t: Double) -> CGFloat { left + (t - begin) / span * width }
            func y(_ midi: Double) -> CGFloat { 12 + (center + extent - midi) / (extent * 2) * (size.height - 24) }
            func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ weight: CGFloat = 1) {
                var path = Path()
                path.move(to: a)
                path.addLine(to: b)
                ctx.stroke(path, with: .color(color), lineWidth: weight)
            }
            let step = Int(ceil(extent / 3))
            for i in -4...4 {
                let m = (Int(center) / step + i) * step
                let h = y(Double(m))
                guard h >= 4, h < size.height - 4 else { continue }
                let name = tuning.name(m)
                ctx.draw(
                    Text(name).font(.system(size: name.count > 9 ? 9 : 11, weight: .medium)).foregroundColor(
                        .secondary),
                    at: CGPoint(x: left - 7, y: h), anchor: .trailing)
                line(CGPoint(x: left, y: h), CGPoint(x: size.width, y: h), .secondary.opacity(0.16))
            }
            for t in stride(from: ceil(begin), through: end, by: 1) {
                line(CGPoint(x: x(t), y: 0), CGPoint(x: x(t), y: size.height), .secondary.opacity(0.09))
            }
            for n in guide {
                let start = max(left, x(n.start))
                let stop = min(size.width, x(n.end))
                let rect = CGRect(x: start, y: y(Double(n.pitch)) - 5, width: max(1, stop - start), height: 10)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(.indigo.opacity(0.35)))
            }
            var path = Path()
            var linked = false
            for f in points {
                guard let hz = f.hz else {
                    linked = false
                    continue
                }
                let pt = CGPoint(x: x(f.time), y: y(tuning.midi(hz)))
                if linked { path.addLine(to: pt) } else { path.move(to: pt) }
                linked = true
            }
            ctx.stroke(
                path, with: .color(.voice), style: StrokeStyle(lineWidth: 2.7, lineCap: .round, lineJoin: .round))
            line(CGPoint(x: x(now), y: 0), CGPoint(x: x(now), y: size.height), .primary.opacity(0.38))
        }
    }
}

struct Keyboard: View {
    let key: Int?
    let base: Int
    var body: some View {
        Canvas { ctx, size in
            let w = size.width / 21
            for i in 0..<21 {
                let midi = base + i / 7 * 12 + [0, 2, 4, 5, 7, 9, 11][i % 7]
                let r = CGRect(x: CGFloat(i) * w + 0.5, y: 1, width: w - 1, height: size.height - 2)
                let shape = Path(roundedRect: r, cornerRadius: 3)
                ctx.fill(shape, with: .color(key == midi ? .voice : .white))
                ctx.stroke(shape, with: .color(.gray.opacity(0.4)), lineWidth: 0.7)
                if midi % 12 == 0 {
                    ctx.draw(
                        Text("도").font(.system(size: 9)).foregroundColor(.black),
                        at: CGPoint(x: r.midX, y: r.maxY - 9))
                }
            }
            for i in 0..<21 where [0, 1, 3, 4, 5].contains(i % 7) {
                let midi = base + i / 7 * 12 + [1, 3, 0, 6, 8, 10, 0][i % 7]
                let r = CGRect(x: (CGFloat(i) + 0.68) * w, y: 0, width: w * 0.64, height: size.height * 0.6)
                ctx.fill(
                    Path(roundedRect: r, cornerRadius: 2), with: .color(midi == key ? .voice : Color(white: 0.14)))
            }
        }.frame(height: 64).accessibilityLabel("피아노 건반")
    }
}

struct Meter: View {
    let cents: Double?
    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text("♭  −50")
                Spacer()
                Text(cents.map { String(format: "%+.0f ¢", $0) } ?? "— ¢").font(.headline).foregroundStyle(.primary)
                Spacer()
                Text("+50  ♯")
            }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
            GeometryReader { proxy in
                let w = proxy.size.width - 14
                ZStack {
                    Capsule().fill(.secondary.opacity(0.15)).frame(height: 7)
                    Capsule().fill(Color.voice.opacity(0.28)).frame(width: w * 0.3, height: 7)
                    Rectangle().fill(Color.voice).frame(width: 2, height: 15)
                    if let cents {
                        Circle().fill(abs(cents) < 15 ? Color.voice : .orange).frame(width: 14, height: 14)
                            .offset(x: w * min(50, max(-50, cents)) / 100)
                    }
                }.frame(maxWidth: .infinity)
            }.frame(height: 16)
        }
    }
}

struct Readout: View {
    @ObservedObject var studio: Studio
    var songMode = false
    var body: some View {
        let t = studio.tuning
        let f = studio.running ? studio.live.last : nil
        let display = studio.display
        let midi = studio.running ? display.midi : nil
        let key = studio.running ? display.key : nil
        let threshold = studio.gateDb ?? studio.gate.onsetGateDb
        let belowGate = f.map { $0.confidence >= 0.78 && $0.db <= threshold } ?? false
        let waiting = belowGate ? "입력 작음" : "판정 보류"
        let cents = (studio.target?.pitch ?? key).flatMap { note in midi.map { ($0 - Double(note)) * 100 } }
        VStack(spacing: 13) {
            HStack {
                Label(
                    studio.running ? (key == nil ? waiting : "발성 중") : "대기 중",
                    systemImage: studio.running ? "waveform" : "mic.slash"
                )
                .foregroundStyle(studio.running ? Color.voice : .secondary)
                Spacer()
                Text(midi.map { String(format: "%.1f Hz", t.hz($0)) } ?? "— Hz").monospacedDigit()
            }.font(.subheadline)
            if songMode {
                Text(studio.target.map { "목표  " + t.name($0.pitch) } ?? "목표  —").foregroundStyle(.indigo).bold()
            }
            Text(key.map(t.name) ?? "—")
                .font(.system(size: 56, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.42)
            Meter(cents: cents)
            PitchPlot(
                frames: studio.live, notes: studio.plan?.targets ?? [], now: studio.clock, tuning: t,
                span: songMode ? 6 : 7, ahead: songMode ? 0.5 : 0.12)
            if !songMode { Keyboard(key: key, base: display.keyboardBase) }
            HStack {
                stat("최저음", display.low.map { t.name(Int(t.midi($0).rounded())) } ?? "—")
                stat("최고음", display.high.map { t.name(Int(t.midi($0).rounded())) } ?? "—")
                stat("입력", f.map { String(format: "%.0f dBFS", $0.db) } ?? "—")
            }
            if !songMode {
                InputLevel(db: f?.db, gate: studio.running ? threshold : studio.gate.onsetGateDb)
            }
        }.panel()
    }
    func stat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.bold()).minimumScaleFactor(0.6).lineLimit(1)
        }.frame(maxWidth: .infinity)
    }
}

private struct InputLevel: View {
    let db: Double?
    let gate: Double
    var body: some View {
        HStack(spacing: 10) {
            GeometryReader { proxy in
                let width = proxy.size.width
                let level = db ?? -70
                ZStack(alignment: .leading) {
                    Capsule().fill(.secondary.opacity(0.16)).frame(height: 7)
                    Capsule().fill(level > gate ? Color.voice : .secondary)
                        .frame(width: width * min(1, max(0, (level + 70) / 70)), height: 7)
                    Rectangle().fill(.primary).frame(width: 2, height: 15)
                        .offset(x: width * (gate + 70) / 70 - 1)
                }
            }.frame(height: 15)
            Text(String(format: "차단 기준 %.0f dBFS", gate)).font(.caption.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }
}
