import SwiftUI
import UniformTypeIdentifiers

@main
struct FourTrackApp: App {
    @StateObject private var store = Store()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .preferredColorScheme(.light)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        VStack(spacing: 0) {
            Header()
            ZStack {
                MixerView().padding(.horizontal, 10).padding(.top, 10)
                if let s = store.sheet {
                    Panel(sheet: s).padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
                }
            }
            .frame(maxHeight: .infinity)
            BottomBar().padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)
        }
        .background(T.bg.ignoresSafeArea())
        .foregroundColor(T.ink)
        .overlay(alignment: .top) {
            if let t = store.toast {
                Text(t).font(T.mono(12)).foregroundColor(T.bg)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(T.ink)
                    .padding(.horizontal, 16).padding(.top, 4)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("toast")
            }
        }
        .sheet(isPresented: Binding(get: { store.shareURLs != nil }, set: { if !$0 { store.shareURLs = nil } })) {
            ShareSheet(items: store.shareURLs ?? [])
        }
        .fileImporter(isPresented: $store.importing, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { store.importAudio(url) }
        }
    }
}

struct Header: View {
    @EnvironmentObject var store: Store
    var body: some View {
        HStack {
            Button { store.toggleSheet(.help) } label: { Text("?").font(T.mono(19)).frame(width: 44, height: 44) }
                .accessibilityIdentifier("help")
            Spacer()
            Button { store.toggleSheet(.songs) } label: {
                Text(store.songName).font(T.mono(17)).lineLimit(1)
                    .padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
            }
                .accessibilityIdentifier("songs")
            Spacer()
            Button { store.toggleSheet(.menu) } label: {
                Image(systemName: "line.3.horizontal").font(.system(size: 19, weight: .medium)).frame(width: 44, height: 44)
            }
            .accessibilityIdentifier("menu")
        }
        .foregroundColor(T.ink)
        .padding(.horizontal, 4)
        .frame(height: 50)
        .overlay(alignment: .bottom) { Rectangle().fill(T.ink).frame(height: 1.5) }
    }
}

// MARK: mixer

struct MixerView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let first = store.song.trackCount == 8 ? store.bank * 4 : 0
        VStack(spacing: 8) {
            if store.song.trackCount == 8 {
                HStack(spacing: 6) {
                    ForEach(0..<2, id: \.self) { b in
                        Button(bankLabel(b)) { store.bank = b }
                            .buttonStyle(BoxStyle(on: store.bank == b))
                            .accessibilityIdentifier("bank\(b)")
                    }
                }
                .frame(height: 30)
            }
            HStack(spacing: 0) {
                ForEach(first..<(first + 4), id: \.self) { i in StripView(i: i) }
            }
        }
    }

    /// "TRACKS 5–8 ●" when the other bank holds the armed track, so it's never out of sight.
    func bankLabel(_ b: Int) -> String {
        let r = (b * 4)..<(b * 4 + 4)
        let armedHere = store.song.armed.map { r.contains($0) } ?? false
        return "TRACKS \(b * 4 + 1)–\(b * 4 + 4)" + (armedHere ? " ●" : "")
    }
}

struct StripView: View {
    @EnvironmentObject var store: Store
    let i: Int

    var body: some View {
        let t = $store.song.tracks[i]
        VStack(spacing: 10) {
            Button { store.toggleSheet(.track(i)) } label: {
                ZStack(alignment: .topLeading) {
                    Color.clear.frame(height: 34)
                        .overlay(alignment: .top) { Rectangle().fill(T.ink).frame(height: 1.5) }
                        .overlay(alignment: .trailing) { Rectangle().fill(T.ink).frame(width: 1.5) }
                    Text("\(i + 1)").font(T.mono(13, .medium))
                        .frame(minWidth: 26, minHeight: 26)
                        .background(T.bg)
                        .overlay(Rectangle().stroke(T.ink, lineWidth: 1.5))
                        .padding(.leading, 4)
                    if store.hasAudio[i] {
                        Circle().fill(T.ink).frame(width: 7, height: 7)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.top, 7).padding(.trailing, 6)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("track\(i)")
            .padding(.horizontal, -5)

            Knob(value: t.pan, range: -1...1, def: 0, size: 46).accessibilityIdentifier("pan\(i)")

            HStack(spacing: 6) {
                Fader(value: t.vol).accessibilityIdentifier("fader\(i)")
                MeterView(i: i).frame(width: 14).accessibilityIdentifier("meter\(i)")
            }
            .frame(maxHeight: .infinity)

            Text(Fx.faderText(t.wrappedValue.vol)).font(T.mono(10)).foregroundColor(T.dim)

            Button("R") { store.arm(i) }
                .buttonStyle(BoxStyle(on: store.song.armed == i, fill: T.rec, onText: .white))
                .frame(height: 36)
                .accessibilityIdentifier("arm\(i)")
            HStack(spacing: 6) {
                Button("M") { t.wrappedValue.mute.toggle() }.buttonStyle(BoxStyle(on: t.wrappedValue.mute))
                    .accessibilityIdentifier("mute\(i)")
                Button("S") { t.wrappedValue.solo.toggle() }.buttonStyle(BoxStyle(on: t.wrappedValue.solo, fill: T.solo, onText: .white))
                    .accessibilityIdentifier("solo\(i)")
            }
            .frame(height: 40)
        }
        .padding(.horizontal, 5)
        .padding(.bottom, 4)
    }
}

// MARK: bottom bar

struct BottomBar: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {   // four equal buttons
                Button { store.song.click.toggle() } label: { HStack(spacing: 6) { BeatDot(); Text("CLICK") } }
                    .buttonStyle(BoxStyle(on: store.song.click))
                    .accessibilityIdentifier("click")
                Button { store.toggleSheet(.tempo) } label: { Text("♩\(Int(store.song.bpm)) · \(store.song.beats)/4") }
                    .buttonStyle(BoxStyle())
                    .accessibilityIdentifier("tempo")
                Button("LOOP") { store.toggleLoop() }.buttonStyle(BoxStyle(on: store.song.loop.on))
                    .accessibilityIdentifier("loop")
                Button { store.toggleSheet(.input) } label: { Text(store.inputLabel) }
                    .buttonStyle(BoxStyle())
                    .accessibilityIdentifier("input")
            }
            .frame(height: 36)

            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                Text(store.statusText).font(T.mono(11)).foregroundColor(T.dim).lineLimit(1).frame(maxWidth: .infinity)
                    .accessibilityIdentifier("status")
            }

            ScrubRow()

            HStack(spacing: 8) {
                Button("|<") { store.jumpStart() }.buttonStyle(BoxStyle()).frame(width: 52).accessibilityIdentifier("start")
                Button("<<") { store.seek(store.engine.position - 15) }.buttonStyle(BoxStyle()).accessibilityIdentifier("back15")
                PlayButton().accessibilityIdentifier("play")
                Button(">>") { store.seek(store.engine.position + 15) }.buttonStyle(BoxStyle()).accessibilityIdentifier("fwd15")
                RecButton().frame(width: 80).accessibilityIdentifier("record")
            }
            .frame(height: 58)
        }
    }
}

struct BeatDot: View {
    @EnvironmentObject var store: Store
    var body: some View {
        TimelineView(.animation) { _ in
            let e = store.engine
            let on = e.playing && !e.countingIn
                && (e.position / store.song.beatDur).truncatingRemainder(dividingBy: 1) < 0.15
            Circle().stroke(lineWidth: 1.5).background(Circle().fill(on ? Color.primary : Color.clear))
                .frame(width: 8, height: 8)
        }
    }
}

struct PlayButton: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Text(store.playing ? "STOP" : "PLAY")
            .font(T.mono(13, .semibold))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundColor(store.playing ? T.bg : T.ink)
            .background(store.playing ? T.ink : T.bg)
            .overlay(Rectangle().stroke(T.ink, lineWidth: 1.5))
            .contentShape(Rectangle())
            .onTapGesture { store.togglePlay() }
            .onLongPressGesture(minimumDuration: 0.55) { store.setBookmark() }
            .accessibilityAddTraits(.isButton)
    }
}

struct RecButton: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Button { store.toggleRecord() } label: {
            TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                let rate = store.engine.countingIn ? 4.0 : 2.0
                let blink = store.recording && Int(ctx.date.timeIntervalSinceReferenceDate * rate) % 2 == 1
                Rectangle().fill(T.rec).opacity(blink ? 0.3 : 1).padding(7)
            }
        }
        .buttonStyle(BoxStyle())
        .accessibilityLabel("Record")
    }
}

/// Time readouts and the scrub bar. Drag the bar to move the playhead, or drag a loop end to move it.
struct ScrubRow: View {
    @EnvironmentObject var store: Store
    enum Drag { case seek(Double), a, b }
    @State private var drag: Drag? = nil
    @State private var frozenSpan: Double? = nil

    var body: some View {
        TimelineView(.animation) { _ in
            let pos = store.engine.position
            let dur = store.engine.songDuration
            let loop = store.song.loop
            let span = frozenSpan ?? max(dur * 1.08, pos, loop.b * 1.15, 10)
            let shown: Double = { if case .seek(let t)? = drag { return t } else { return pos } }()
            HStack(spacing: 8) {
                Text(Fx.time(shown)).frame(width: 44, alignment: .leading)
                GeometryReader { g in
                    let w = g.size.width
                    let x = { (t: Double) -> CGFloat in CGFloat(t / span) * w }
                    ZStack(alignment: .leading) {
                        Rectangle().fill(T.ink).frame(height: 1.5)
                        if loop.isSet {
                            Rectangle().fill(T.hl).opacity(loop.on ? 1 : 0.45)
                                .frame(width: max(1, x(loop.b) - x(loop.a)), height: 10)
                                .offset(x: x(loop.a))
                            Rectangle().fill(T.ink).frame(width: 6, height: 22).offset(x: x(loop.a) - 3)
                            Rectangle().fill(T.ink).frame(width: 6, height: 22).offset(x: x(loop.b) - 3)
                        }
                        if let bm = store.song.bookmark {
                            Triangle().fill(T.solo).frame(width: 10, height: 7).offset(x: x(bm) - 5, y: -13)
                        }
                        Rectangle().fill(T.ink).frame(width: 1.5, height: 24).offset(x: x(shown) - 0.75)
                    }
                    .frame(width: w, height: g.size.height)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("scrub")
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            let t = min(span, max(0, Double(v.location.x / max(w, 1)) * span))
                            if drag == nil {
                                let sx = v.startLocation.x
                                if loop.isSet && abs(sx - x(loop.b)) < 22 { drag = .b; frozenSpan = span }
                                else if loop.isSet && abs(sx - x(loop.a)) < 22 { drag = .a; frozenSpan = span }
                                else { drag = .seek(t) }
                            }
                            switch drag {
                            case .a?: store.moveLoop(a: t)
                            case .b?: store.moveLoop(b: t)
                            case .seek?:
                                drag = .seek(t)
                                if !store.playing { store.engine.head = t }
                            case nil: break
                            }
                        }
                        .onEnded { _ in
                            if case .seek(let t)? = drag { store.seek(t) } else { store.loopChanged() }
                            drag = nil
                            frozenSpan = nil
                        })
                }
                .frame(height: 34)
                Text("-" + Fx.time(max(0, dur - shown))).frame(width: 50, alignment: .trailing)
            }
            .font(T.mono(12))
        }
    }
}

// MARK: panels

struct Panel: View {
    @EnvironmentObject var store: Store
    let sheet: Sheet

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Done") { store.sheet = nil }.buttonStyle(BoxStyle()).frame(width: 90, height: 38)
                    .accessibilityIdentifier("done")
                Spacer()
                Text(title).font(T.mono(15)).lineLimit(1)
                Spacer()
                Color.clear.frame(width: 90, height: 1)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(T.ink).frame(height: 1.5) }
            ScrollView {
                content.padding(14)
            }
            .scrollOnlyIfNeeded()
        }
        .background(T.bg)
        .overlay(Rectangle().stroke(T.ink, lineWidth: 1.5))
    }

    var title: String {
        switch sheet {
        case .track(let i): return store.song.tracks[i].name
        case .tempo: return "Metronome"
        case .loop: return "Loop"
        case .songs: return "Songs"
        case .input: return "Input"
        case .menu: return "Menu"
        case .help: return "Help"
        }
    }

    @ViewBuilder var content: some View {
        switch sheet {
        case .track(let i): TrackPanel(i: i)
        case .tempo: TempoPanel()
        case .loop: LoopPanel()
        case .songs: SongsPanel()
        case .input: InputPanel()
        case .menu: MenuPanel()
        case .help: HelpPanel()
        }
    }
}

struct KnobCell: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let def: Double
    let text: (Double) -> String
    var body: some View {
        VStack(spacing: 4) {
            Knob(value: $value, range: range, def: def, size: 62)
            Text(label).font(T.mono(12, .semibold))
            Text(text(value)).font(T.mono(11)).foregroundColor(T.dim)
        }
        .frame(maxWidth: .infinity)
    }
}

struct TrackPanel: View {
    @EnvironmentObject var store: Store
    let i: Int
    var body: some View {
        let t = $store.song.tracks[i]
        let db: (Double) -> String = { (($0 > 0) ? "+" : "") + String(format: "%.1f dB", $0 * 12) }
        VStack(spacing: 18) {
            TextField("Track name", text: t.name)
                .font(T.mono(15)).multilineTextAlignment(.center)
                .padding(8)
                .overlay(Rectangle().stroke(T.soft, style: StrokeStyle(lineWidth: 1.5, dash: [4])))
            HStack {
                KnobCell(label: "PAN", value: t.pan, range: -1...1, def: 0) { abs($0) < 0.02 ? "C" : ($0 < 0 ? "L" : "R") + "\(Int(abs($0) * 100))" }
                KnobCell(label: "COMP", value: t.comp, range: 0...1, def: 0) { $0 < 0.01 ? "off" : String(format: "%.1f:1", 1 + 7 * $0) }
            }
            HStack {
                KnobCell(label: "HPF", value: t.hpf, range: 0...1, def: 0) { $0 < 0.005 ? "off" : "\(Int(Fx.hpfHz($0))) Hz" }
                KnobCell(label: "LO", value: t.low, range: -1...1, def: 0, text: db)
            }
            HStack {
                KnobCell(label: "MID", value: t.mid, range: -1...1, def: 0, text: db)
                KnobCell(label: "FRQ", value: t.freq, range: 0...1, def: 0.5) { let h = Fx.midHz($0); return h >= 1000 ? String(format: "%.1f kHz", h / 1000) : "\(Int(h)) Hz" }
                KnobCell(label: "HI", value: t.high, range: -1...1, def: 0, text: db)
            }
            HStack {
                KnobCell(label: "DRIVE", value: t.drive, range: 0...1, def: 0) { "\(Int($0 * 100))%" }
                KnobCell(label: "CHAR", value: t.char, range: 0...1, def: 0) { $0 < 0.01 ? "clean" : "\(Int($0 * 100))% tape" }
            }
            Text("Double-tap a knob to reset it.").font(T.mono(11)).foregroundColor(T.dim)
        }
    }
}

struct TempoPanel: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Button("−") { store.setBpm(store.song.bpm - 1) }.buttonStyle(BoxStyle()).frame(width: 64, height: 56)
                VStack(spacing: 2) {
                    Text("\(Int(store.song.bpm))").font(T.mono(42, .medium))
                    Text("BPM").font(T.mono(11)).foregroundColor(T.dim)
                }
                .frame(maxWidth: .infinity)
                Button("+") { store.setBpm(store.song.bpm + 1) }.buttonStyle(BoxStyle()).frame(width: 64, height: 56)
            }
            Button("TAP TEMPO") { store.tapTempo() }.buttonStyle(BoxStyle()).frame(height: 44)
            VStack(spacing: 0) {
                Row(label: "Beats") { Seg(values: [2, 3, 4, 6], label: { "\($0)/4" }, selection: $store.song.beats) }
                Row(label: "Count-in") { Seg(values: [0, 1, 2], label: { $0 == 0 ? "Off" : "\($0) bar" }, selection: $store.song.countIn) }
                Row(label: "Pre-roll") { Seg(values: [0.0, 2.0, 4.0], label: { $0 == 0 ? "Off" : "\(Int($0)) s" }, selection: $store.song.preroll) }
                Row(label: "Click volume") { Slider(value: $store.song.clickVol, in: 0...1).tint(T.ink).frame(maxWidth: 170) }
            }
            Text("Count-in clicks before recording from a stop. Pre-roll plays a few seconds before the playhead, then records from the playhead. The click is never recorded or bounced.")
                .font(T.mono(11)).foregroundColor(T.dim)
        }
    }
}

struct LoopPanel: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let loop = store.song.loop
        VStack(spacing: 0) {
            Row(label: "Loop playback") {
                Button(loop.on ? "ON" : "OFF") { store.toggleLoop() }.buttonStyle(BoxStyle(on: loop.on)).frame(width: 80, height: 40)
            }
            Row(label: "Start \(Fx.time1(loop.a))") {
                Button("SET TO PLAYHEAD") {
                    store.moveLoop(a: store.engine.position)
                    if !store.song.loop.isSet { store.song.loop.b = store.song.loop.a + 4 * store.song.barDur }
                    store.loopChanged()
                }.buttonStyle(BoxStyle()).frame(width: 170, height: 40)
            }
            Row(label: "End \(Fx.time1(loop.b))") {
                Button("SET TO PLAYHEAD") { store.moveLoop(b: store.engine.position); store.loopChanged() }
                    .buttonStyle(BoxStyle()).frame(width: 170, height: 40)
            }
            Row(label: "Length in bars") {
                HStack(spacing: 6) {
                    ForEach([1, 2, 4, 8], id: \.self) { n in
                        Button("\(n)") { store.setLoopLength(bars: n) }.buttonStyle(BoxStyle()).frame(width: 40, height: 38)
                    }
                }
            }
            Row(label: "Snap to bars") {
                Button(loop.snap ? "ON" : "OFF") { store.song.loop.snap.toggle() }.buttonStyle(BoxStyle(on: loop.snap)).frame(width: 80, height: 40)
            }
            Text("Quickest way: tap LOOP, then drag the two ends on the bar. With the loop on, the red square records just the loop and stops at its end.")
                .font(T.mono(11)).foregroundColor(T.dim).padding(.top, 12)
        }
    }
}

struct InputPanel: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(spacing: 12) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(spacing: 0) {
                    Row(label: "Recording from") { Text(store.routeInput).font(T.mono(13, .semibold)).lineLimit(1) }
                    Row(label: "Playing to") { Text(store.routeOutput).font(T.mono(13, .semibold)).lineLimit(1) }
                }
            }
            Button { store.setInput(.iphone) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("iPhone mic").font(T.mono(14, .semibold))
                    Text("Listen in AirPods, Bluetooth or wired headphones at full quality").font(T.mono(11))
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(BoxStyle(on: store.device.input == .iphone)).frame(height: 70)
            Button { store.setInput(.headset) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Headset mic").font(T.mono(14, .semibold))
                    Text("AirPods or a wired headset's mic. AirPods switch to call quality").font(T.mono(11))
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(BoxStyle(on: store.device.input == .headset)).frame(height: 70)
            Button { store.setInput(.airpods) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("AirPods mic, studio quality").font(T.mono(14, .semibold))
                    Text("iOS 26 with AirPods Pro 2 or newer. Good sound both ways").font(T.mono(11))
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(BoxStyle(on: store.device.input == .airpods)).frame(height: 70)
            .accessibilityIdentifier("inputAirpodsHQ")
            VStack(spacing: 0) {
                Row(label: "Hear yourself") {
                    Button(store.device.monitor ? "ON" : "OFF") { store.setMonitor(!store.device.monitor) }
                        .buttonStyle(BoxStyle(on: store.device.monitor)).frame(width: 80, height: 40)
                }
                Row(label: "Overdub timing \(Int(store.device.latencyMs)) ms") {
                    Slider(value: $store.device.latencyMs, in: -200...300, step: 5).tint(T.ink).frame(maxWidth: 150)
                }
                Row(label: "Is the mic working?") {
                    Button("TEST MIC") { store.testMic() }.buttonStyle(BoxStyle()).frame(width: 140, height: 40)
                        .accessibilityIdentifier("testMic")
                }
                if !store.micTestResult.isEmpty {
                    Text(store.micTestResult).font(T.mono(12)).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10).overlay(Rectangle().stroke(T.ink, lineWidth: 1.5)).padding(.vertical, 8)
                        .accessibilityIdentifier("micResult")
                }
                Row(label: "No sound?") {
                    Button("RESET AUDIO") { store.resetAudio() }.buttonStyle(BoxStyle()).frame(width: 140, height: 40)
                }
            }
            Text("Overdub timing: if new takes land late against earlier tracks, slide right; early, slide left. Bluetooth headphones add delay, so check it once with AirPods in.")
                .font(T.mono(11)).foregroundColor(T.dim)
        }
    }
}

struct SongsPanel: View {
    @EnvironmentObject var store: Store
    @State private var editing: String? = nil
    @State private var name = ""
    @State private var deleting: String? = nil
    var body: some View {
        VStack(spacing: 8) {
            ForEach(store.index.list) { s in
                HStack(spacing: 8) {
                    if editing == s.id {
                        TextField("Song name", text: $name, onCommit: { store.renameSong(s.id, name); editing = nil })
                            .font(T.mono(14)).padding(.horizontal, 12).frame(height: 48)
                            .overlay(Rectangle().stroke(T.ink, lineWidth: 1.5))
                    } else {
                        Button {
                            if s.id == store.index.current { name = s.name; editing = s.id } else { store.loadSong(s.id); store.sheet = nil }
                        } label: { Text(s.name).padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading) }
                            .buttonStyle(BoxStyle(on: s.id == store.index.current)).frame(height: 48)
                    }
                    Button(deleting == s.id ? "DELETE" : "✕") {
                        if deleting == s.id { store.deleteSong(s.id); deleting = nil } else { deleting = s.id }
                    }
                    .buttonStyle(BoxStyle(on: deleting == s.id, fill: T.rec, onText: .white))
                    .frame(width: deleting == s.id ? 90 : 48, height: 48)
                }
            }
            Button("+ NEW SONG") { store.newSong(); store.sheet = nil }.buttonStyle(BoxStyle()).frame(height: 44)
            Text("Tap the open song to rename it. Songs are in the Files app: On My iPhone › 4-Track › Songs.")
                .font(T.mono(11)).foregroundColor(T.dim)
        }
    }
}

struct MenuPanel: View {
    @EnvironmentObject var store: Store
    @State private var confirmErase = false
    var body: some View {
        VStack(spacing: 0) {
            Row(label: "Bounce mix + tracks") {
                Button("BOUNCE") { store.bounce() }.buttonStyle(BoxStyle()).frame(width: 110, height: 40)
            }
            Row(label: "Import into armed track") {
                Button("IMPORT") { store.importing = true }.buttonStyle(BoxStyle()).frame(width: 110, height: 40)
            }
            if store.loopTakes.count > 1 {
                Row(label: "Loop takes") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(store.loopTakes.indices, id: \.self) { k in
                                Button("\(k + 1)") { store.chooseLoopTake(k) }
                                    .buttonStyle(BoxStyle(on: store.loopTakeChosen == k)).frame(width: 40, height: 38)
                            }
                        }
                    }
                    .frame(maxWidth: 200)
                }
            }
            Row(label: "Undo last take") {
                Button("UNDO") { store.undo() }.buttonStyle(BoxStyle()).frame(width: 110, height: 40)
                    .disabled(store.undoTrack == nil).opacity(store.undoTrack == nil ? 0.35 : 1)
            }
            Row(label: "Erase armed track") {
                Button(confirmErase ? "SURE?" : "ERASE") {
                    if confirmErase { store.eraseArmed(); confirmErase = false } else { confirmErase = true }
                }
                .buttonStyle(BoxStyle(on: confirmErase, fill: T.rec, onText: .white)).frame(width: 110, height: 40)
            }
            Row(label: "Tracks in this song") {
                HStack(spacing: 6) {
                    ForEach([4, 8], id: \.self) { n in
                        Button("\(n)") { store.setTrackCount(n) }
                            .buttonStyle(BoxStyle(on: store.song.trackCount == n))
                            .frame(width: 50, height: 38)
                            .accessibilityIdentifier("tracks\(n)")
                    }
                }
            }
            Row(label: "Microphone and input") {
                Button("INPUT") { store.sheet = .input }.buttonStyle(BoxStyle()).frame(width: 110, height: 40)
            }
            Row(label: "Loop settings") {
                Button("LOOP") { store.sheet = .loop }.buttonStyle(BoxStyle()).frame(width: 110, height: 40)
            }
            Text("Bounce renders every track through its knobs, fader and pan, plus a dry WAV per track, and opens the share sheet.")
                .font(T.mono(11)).foregroundColor(T.dim).padding(.top, 12)
        }
    }
}

struct HelpPanel: View {
    let rows: [(String, String)] = [
        ("1", "Tap top of strip: tone, comp, drive, name"),
        ("( )", "Pan – double-tap to centre"),
        ("▭", "Fader – double-tap for 0 dB"),
        ("R", "Arm for recording (meter shows the mic)"),
        ("M  S", "Mute / Solo"),
        ("1–4 5–8", "With 8 tracks: switch between the two banks (☰ › Tracks)"),
        ("CLICK", "Metronome on or off"),
        ("♩120", "Tempo, tap tempo, count-in, pre-roll"),
        ("LOOP", "Loop on/off – drag its ends on the bar. With it on, ■ records pass after pass until you stop; ☰ › Loop takes picks a pass"),
        ("IN", "iPhone mic or headset mic, hear yourself"),
        ("|<", "Jump to bookmark, or to 0:00"),
        ("<<  >>", "Back / forward 15 seconds"),
        ("PLAY", "Tap: play/stop – hold: bookmark"),
        ("■", "Record – or punch in while playing"),
        ("Title", "Songs: open, add, rename, delete"),
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(rows.indices, id: \.self) { k in
                let r = rows[k]
                HStack(alignment: .top, spacing: 12) {
                    Text(r.0).font(T.mono(11, .semibold)).frame(width: 64)
                        .padding(.vertical, 4).overlay(Rectangle().stroke(T.ink, lineWidth: 1.5))
                    Text(r.1).font(T.mono(12)).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

extension View {
    /// Don't scroll a panel that already fits, so dragging a knob turns it instead of moving the page.
    @ViewBuilder func scrollOnlyIfNeeded() -> some View {
        if #available(iOS 16.4, *) { self.scrollBounceBehavior(.basedOnSize) } else { self }
    }
}
