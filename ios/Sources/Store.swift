import SwiftUI
import AVFoundation

enum Sheet: Equatable {
    case track(Int), tempo, loop, songs, input, menu, help
}

/// The app's state: the open song, the engine, saving to Files (On My iPhone › 4-Track › Songs).
final class Store: ObservableObject {
    let engine = Engine()

    @Published var song = SongSettings() {
        didSet { if song != oldValue { engine.apply(song); scheduleSave() } }
    }
    @Published var index = SongIndex(list: [SongRef(id: "s1", name: "Song 1")], current: "s1")
    @Published var device = DeviceSettings() { didSet { saveDevice() } }
    @Published var sheet: Sheet? = nil
    @Published var playing = false
    @Published var recording = false
    @Published var hasAudio = Array(repeating: false, count: maxTracks)
    @Published var bank = 0                 // with 8 tracks: 0 shows 1–4, 1 shows 5–8
    @Published var toast: String? = nil
    @Published var micAllowed = true
    @Published var undoTrack: Int? = nil
    @Published var shareURLs: [URL]? = nil
    @Published var importing = false

    private var undoData: [Float] = []
    // Loop takes: every full pass of the last loop recording, so an earlier one can be picked instead.
    @Published var loopTakes: [[Float]] = []
    @Published var loopTakeChosen = 0
    private var loopTakeTrack = 0
    private var loopTakeStart = 0
    private var loopTakeBase: [Float] = []
    @Published var micTestResult = ""
    private var saveWork: DispatchWorkItem?
    private var toastWork: DispatchWorkItem?
    private var timer: Timer?
    private var restarts: [Date] = []
    private var taps: [Date] = []

    var songName: String { index.list.first { $0.id == index.current }?.name ?? "Song" }

    init() {
        loadIndex()
        loadDevice()
        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] n in
            guard let self, (n.object as AnyObject?) === self.engine.engine else { return }   // only the live engine
            self.audioChanged()
        }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .began { self.stop() } else { self.startAudio() }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.objectWillChange.send()
        }
        AVAudioSession.sharedInstance().requestRecordPermission { ok in
            DispatchQueue.main.async {
                self.micAllowed = ok
                let crashedLastTime = FileManager.default.fileExists(atPath: self.startingFlag.path)
                self.startAudio(useMic: !crashedLastTime)
                self.loadSong(self.index.current)
                if crashedLastTime {
                    self.device.monitor = false
                    self.show("4-Track closed last time while opening the mic, so it started with the mic off. Tap IN › Reset audio to turn it on.")
                }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
    }

    // MARK: audio

    /// A file that exists only while the audio is starting. If it's still there at the next launch,
    /// the last start closed the app, so that launch starts with the mic off instead of crashing again.
    var startingFlag: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("audio-starting")
    }

    /// Starts the audio. iOS takes a moment to switch to the iPhone mic; an engine built before the switch
    /// settles reports "running" but gets no mic audio at all. So: set up the session, wait until the route
    /// shows the chosen mic, build the engine, then check mic audio really arrives, and rebuild (up to 3 tries,
    /// waiting longer each time) if it doesn't.
    private var startGen = 0

    /// Remembered per phone: the iPhone mic only reaches the app through the capture route.
    private var preferCapture: Bool {
        get { UserDefaults.standard.bool(forKey: "preferCapture") }
        set { UserDefaults.standard.set(newValue, forKey: "preferCapture") }
    }

    func startAudio(useMic: Bool = true, attempt: Int = 1, done: (() -> Void)? = nil) {
        startGen += 1
        let gen = startGen                                  // a newer start makes this one stand down
        let flag = startingFlag
        try? Data().write(to: flag)
        engine.stop()
        playing = false
        Engine.configureSession(device.input)
        waitForRoute(until: Date().addingTimeInterval(1.5), settle: 0.3 * Double(attempt)) { [weak self] in
            guard let self, self.startGen == gen else { return }
            // The capture route is tried when the engine's own input stayed silent (or did last time).
            let viaCapture = useMic && self.device.input == .iphone && (attempt >= 3 || (attempt == 1 && self.preferCapture))
            self.engine.start(input: self.device.input, monitor: self.device.monitor, useMic: useMic && !viaCapture, configure: false)
            if viaCapture && !self.engine.startCapture() { self.preferCapture = false }
            self.engine.apply(self.song)
            self.playing = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { try? FileManager.default.removeItem(at: flag) }
            guard useMic, self.engine.hasInput else { done?(); return }
            let blocks0 = self.engine.inputBlocks
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, self.startGen == gen else { return }
                if self.engine.inputBlocks == blocks0 && !self.recording {
                    if self.engine.usingCapture && attempt == 1 { self.preferCapture = false }   // remembered route failed: start over
                    if attempt < 4 { self.startAudio(useMic: true, attempt: attempt + 1, done: done); return }
                    self.micStuck = true
                    self.show("iOS isn't sending the \(self.routeInput) to the app. Tap IN › Headset mic, or plug in wired earphones.")
                } else {
                    self.micStuck = false
                    if self.device.input == .iphone { self.preferCapture = self.engine.usingCapture }
                }
                done?()
            }
        }
    }

    /// True when the last start got no mic audio even after retrying.
    @Published var micStuck = false

    private func waitForRoute(until: Date, settle: Double, then: @escaping () -> Void) {
        let s = AVAudioSession.sharedInstance()
        let wantBuiltIn = device.input == .iphone && (s.availableInputs ?? []).contains { $0.portType == .builtInMic }
        let ready = !wantBuiltIn || s.currentRoute.inputs.contains { $0.portType == .builtInMic }
        if ready || Date() > until {
            DispatchQueue.main.asyncAfter(deadline: .now() + settle, execute: then)   // let the switch finish
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.waitForRoute(until: until, settle: settle, then: then) }
        }
    }

    /// iOS stops the engine when headphones or mics change. Rebuild it (but never more than a few times in a row).
    private func audioChanged() {
        restarts = restarts.filter { $0.timeIntervalSinceNow > -4 } + [Date()]
        guard restarts.count <= 3 else { return }
        if recording { finishRecording() }
        engine.stop()
        playing = false
        startAudio()
    }

    func resetAudio() {
        restarts = []
        if recording { finishRecording() }
        engine.stop()
        startAudio { [weak self] in
            guard let self, !self.micStuck else { return }
            self.show("Audio reset. Recording from \(self.routeInput).")
        }
    }

    var routeInput: String { AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "no mic" }
    var routeOutput: String { AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portName).joined(separator: ", ") }
    var inputLabel: String {
        let name = [InputChoice.iphone: "IN: iPhone", .headset: "IN: Headset", .airpods: "IN: AirPods HQ"][device.input] ?? "IN"
        return name + (device.monitor ? " ◉" : "")
    }

    func setInput(_ c: InputChoice) {
        device.input = c
        restarts = []
        if recording { finishRecording() }
        engine.stop()
        startAudio { [weak self] in
            guard let self, !self.micStuck else { return }
            self.show("Recording from \(self.routeInput), playing to \(self.routeOutput).")
        }
    }

    func setMonitor(_ on: Bool) {
        device.monitor = on
        engine.setMonitor(on)
        if on { show("Monitoring on. Use headphones, or it will feed back.") }
    }

    private var shownDb = [Double](repeating: -60, count: maxTracks)
    private var shownAt = [Date](repeating: .distantPast, count: maxTracks)

    /// Meter reading in dB for drawing: jumps up straight away and falls back at 30 dB a second, like a desk
    /// meter, so it moves smoothly even though iOS hands over the audio in bursts.
    func meterDb(_ i: Int, at now: Date) -> Double {
        let pk = Double(level(i))
        let target = pk > 0 ? max(-60, 20 * log10(pk)) : -60
        let dt = min(0.1, max(0, now.timeIntervalSince(shownAt[i])))
        shownAt[i] = now
        shownDb[i] = target >= shownDb[i] ? target : max(target, shownDb[i] - 30 * dt)
        return shownDb[i]
    }

    /// Meter level: the mic on the armed track, otherwise what each track is playing.
    func level(_ i: Int) -> Float {
        if song.armed == i && engine.hasInput { return engine.inputPeak }
        guard engine.playing, i < engine.chains.count else { return 0 }
        return engine.chains[i].peak
    }

    private func tick() {
        if recording, let u = engine.recordUntil, engine.position >= u + 0.1 {      // a loop take is done
            finishRecording()
            engine.stop()
            engine.head = song.loop.a
            playing = false
            return
        }
        if playing && !recording && !engine.looping && !engine.countingIn && engine.position >= engine.songDuration + 0.05 {
            engine.stop()
            engine.head = engine.songDuration
        }
        if playing != engine.playing { playing = engine.playing }
    }

    // MARK: transport

    func togglePlay() {
        if playing { stop() } else { engine.play(from: engine.head); playing = engine.playing }
    }

    func stop() {
        if recording { finishRecording() }
        engine.stop()
        playing = false
    }

    func seek(_ t: Double) {
        let t = max(0, t)
        if recording { finishRecording() }
        if playing { engine.play(from: t) } else { engine.head = t }
        objectWillChange.send()
    }

    func jumpStart() {
        let t = engine.position
        if let b = song.bookmark, t > b + 0.3 { seek(b) } else { seek(0) }
    }

    func setBookmark() {
        song.bookmark = engine.position
        show("Bookmark at \(Fx.time(engine.position)).")
    }

    func restartIfPlaying() { if playing && !recording { engine.play(from: engine.position) } }

    // MARK: recording

    func setTrackCount(_ n: Int) {
        guard n != song.trackCount else { return }
        stop()
        song.trackCount = n
        if let a = song.armed, a >= n { song.armed = nil }
        bank = 0
        if n == 4 && (4..<maxTracks).contains(where: { hasAudio[$0] }) {
            show("Tracks 5–8 are hidden and silent. Switch back to 8 to hear them.")
        }
    }

    func arm(_ i: Int) {
        if recording { show("Punch out before changing the armed track."); return }
        song.armed = song.armed == i ? nil : i
    }

    func toggleRecord() {
        if recording {
            finishRecording()
            if playing { engine.play(from: engine.position) }
            return
        }
        guard micAllowed else { show("Microphone access is off. Turn it on in Settings › 4-Track."); return }
        guard engine.hasInput, engine.isRunning else { show("No microphone right now. Tap IN › Reset audio."); return }
        guard let a = song.armed else { show("Arm a track first: tap R on a strip."); return }
        var from: Double
        var until: Double? = nil
        if song.loop.on && song.loop.isSet {
            // Loop recording: keep going round, recording every pass, until ■ is tapped.
            let l = (a: song.loop.a, b: song.loop.b)
            if playing && engine.looping {
                from = engine.position
            } else {
                engine.head = l.a
                from = l.a
                engine.play(from: l.a, allowLoop: true, countInBars: song.countIn)
            }
            engine.beginRecording(track: a, from: from, until: nil, loop: l)
            recording = true
            playing = engine.playing
            return
        }
        if playing {
            from = engine.position
            if engine.looping {
                if from < song.loop.b { until = song.loop.b }
                engine.play(from: from, delay: 0.03, allowLoop: false)
            }
        } else {
            if song.loop.on && song.loop.isSet { engine.head = song.loop.a; until = song.loop.b }
            from = engine.head
            if song.countIn > 0 {
                engine.play(from: from, allowLoop: false, countInBars: song.countIn)
            } else {
                engine.play(from: max(0, from - song.preroll), allowLoop: false)
            }
        }
        engine.beginRecording(track: a, from: from, until: until)
        recording = true
        playing = engine.playing
    }

    func finishRecording() {
        guard recording else { return }
        recording = false
        let r = engine.endRecording(latencyMs: device.latencyMs)
        guard let take = r.take else {
            show("Nothing saved: \(r.why). Tap IN › TEST MIC to check the mic.")
            return
        }
        undoData = engine.write(take)
        undoTrack = take.track
        hasAudio[take.track] = true
        saveTrack(take.track)
        if r.passes.count > 1 {
            loopTakes = Array(r.passes.suffix(12))                  // keep the last 12 passes
            loopTakeChosen = loopTakes.count - 1
            loopTakeTrack = take.track
            loopTakeStart = r.passStart
            loopTakeBase = undoData
            show("Kept pass \(r.passes.count) of \(r.passes.count). ☰ › Loop takes to pick another.")
        } else {
            loopTakes = []
            show("Take saved on \(song.tracks[take.track].name).")
        }
    }

    /// Swap the last loop recording for another of its passes.
    func chooseLoopTake(_ k: Int) {
        guard loopTakes.indices.contains(k) else { return }
        stop()
        engine.tracks[loopTakeTrack] = loopTakeBase
        engine.write(Engine.Take(track: loopTakeTrack, samples: loopTakes[k], start: loopTakeStart))
        hasAudio[loopTakeTrack] = true
        saveTrack(loopTakeTrack)
        loopTakeChosen = k
        show("Using pass \(k + 1).")
    }

    /// Listens to the mic for 3 seconds and reports what iOS is sending.
    func testMic() {
        guard engine.hasInput else {
            micTestResult = "No mic is open (\(engine.inputFormatText)). Tap RESET AUDIO, then test again."
            return
        }
        micTestResult = "Listening for 3 seconds: say something…"
        let blocks0 = engine.inputBlocks
        var loudest: Float = 0
        let t = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            if let p = self?.engine.inputPeak, p > loudest { loudest = p }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            t.invalidate()
            guard let self else { return }
            let blocks = self.engine.inputBlocks &- blocks0
            let db = loudest > 0 ? Int((20 * log10(Double(loudest))).rounded()) : -999
            let route = self.engine.usingCapture ? " (via the capture route; Hear yourself is off on this route)" : ""
            let verdict = blocks == 0 ? "iOS sent no audio at all."
                : loudest < 1e-5 ? "iOS sent audio, but it was pure silence."
                : db < -50 ? "Very quiet: is the right mic chosen?"
                : "The mic works."
            let s = AVAudioSession.sharedInstance()
            self.micTestResult = "Mic: \(self.routeInput) · \(self.engine.inputFormatText) (iOS \(Int(s.sampleRate)) Hz)\n"
                + "Playing to: \(self.routeOutput)\n"
                + "\(blocks) blocks in 3 s · loudest \(db == -999 ? "silent" : "\(db) dB")\n"
                + verdict + route
        }
    }

    func undo() {
        guard let i = undoTrack else { return }
        stop()
        engine.tracks[i] = undoData
        hasAudio[i] = !undoData.isEmpty
        saveTrack(i)
        undoTrack = nil
        undoData = []
        show("Last take removed.")
    }

    func eraseArmed() {
        guard let a = song.armed, hasAudio[a] else { return }
        stop()
        undoData = engine.tracks[a]
        undoTrack = a
        engine.tracks[a] = []
        hasAudio[a] = false
        saveTrack(a)
        show("\(song.tracks[a].name) erased. Undo is in the menu.")
    }

    // MARK: loop and tempo

    func barOf(_ t: Double) -> Int { Int((t / song.barDur).rounded()) + 1 }
    func snap(_ t: Double) -> Double { song.loop.snap ? max(0, (t / song.barDur).rounded() * song.barDur) : max(0, t) }
    var minLoop: Double { song.loop.snap ? song.barDur : 0.25 }
    var loopLabel: String {
        let first = barOf(song.loop.a), last = barOf(song.loop.b) - 1
        return song.loop.snap ? (first >= last ? "bar \(first)" : "bars \(first)–\(last)")
                       : "\(Fx.time1(song.loop.a))–\(Fx.time1(song.loop.b))"
    }

    func toggleLoop() {
        if !song.loop.on && !song.loop.isSet {
            let bar = song.barDur
            let a = floor(engine.position / bar) * bar
            song.loop = LoopSettings(on: false, a: a, b: a + 4 * bar, snap: true)
        }
        song.loop.on.toggle()
        restartIfPlaying()
        if song.loop.on { show("Looping \(loopLabel). Drag the ends on the bar to change it.") }
    }

    func moveLoop(a t: Double) { song.loop.a = min(snap(t), song.loop.b - minLoop) }
    func moveLoop(b t: Double) { song.loop.b = max(snap(t), song.loop.a + minLoop) }
    func loopChanged() { restartIfPlaying() }

    func setLoopLength(bars: Int) {
        song.loop.b = song.loop.a + Double(bars) * song.barDur
        restartIfPlaying()
    }

    func setBpm(_ v: Double) {
        let old = song.barDur
        song.bpm = min(300, max(30, v.rounded()))
        if song.loop.snap && song.loop.isSet {
            let k = song.barDur / old
            song.loop.a *= k
            song.loop.b *= k
        }
        restartIfPlaying()
    }

    func tapTempo() {
        let now = Date()
        taps = taps.filter { now.timeIntervalSince($0) < 2.5 } + [now]
        guard taps.count >= 2 else { return }
        let gaps = zip(taps.dropFirst(), taps).map { $0.timeIntervalSince($1) }
        setBpm(60 / (gaps.reduce(0, +) / Double(gaps.count)))
    }

    // MARK: songs and files

    private var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private func songDir(_ id: String) -> URL { docs.appendingPathComponent("Songs/\(id)", isDirectory: true) }
    private func trackURL(_ id: String, _ i: Int) -> URL { songDir(id).appendingPathComponent("track-\(i + 1).caf") }
    private var deviceURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("device.json")
    }

    private func loadIndex() {
        if let d = try? Data(contentsOf: docs.appendingPathComponent("songs.json")),
           let i = try? JSONDecoder().decode(SongIndex.self, from: d), !i.list.isEmpty { index = i }
    }
    private func saveIndex() { try? JSONEncoder().encode(index).write(to: docs.appendingPathComponent("songs.json")) }

    private func loadDevice() {
        if let d = try? Data(contentsOf: deviceURL), let s = try? JSONDecoder().decode(DeviceSettings.self, from: d) { device = s }
    }
    private func saveDevice() {
        try? FileManager.default.createDirectory(at: deviceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(device).write(to: deviceURL)
    }

    private var loaded = false

    func loadSong(_ id: String) {
        stop()
        if loaded { saveSongNow() }          // never save the blank start-up song over a real one
        loaded = true
        index.current = id
        saveIndex()
        let dir = songDir(id)
        if let d = try? Data(contentsOf: dir.appendingPathComponent("song.json")),
           let s = try? JSONDecoder().decode(SongSettings.self, from: d) { song = s } else { song = SongSettings() }
        bank = 0
        for i in 0..<maxTracks {
            engine.tracks[i] = Engine.readFile(trackURL(id, i), rate: engine.sampleRate) ?? []
            hasAudio[i] = !engine.tracks[i].isEmpty
        }
        engine.head = 0
        undoTrack = nil
        undoData = []
        loopTakes = []
        engine.apply(song)
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveSongNow() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    private func saveSongNow() {
        let dir = songDir(index.current)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(song).write(to: dir.appendingPathComponent("song.json"))
    }

    private func saveTrack(_ i: Int) {
        let url = trackURL(index.current, i)
        try? FileManager.default.createDirectory(at: songDir(index.current), withIntermediateDirectories: true)
        if engine.tracks[i].isEmpty { try? FileManager.default.removeItem(at: url) }
        else { try? Engine.writeFile(engine.tracks[i], rate: engine.sampleRate, to: url, wav: false) }
    }

    func newSong() {
        var n = index.list.count + 1
        while index.list.contains(where: { $0.name == "Song \(n)" }) { n += 1 }
        let id = "s\(Int(Date().timeIntervalSince1970))"
        index.list.append(SongRef(id: id, name: "Song \(n)"))
        loadSong(id)
        show("New song started. Tap its name to rename it.")
    }

    func renameSong(_ id: String, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, let k = index.list.firstIndex(where: { $0.id == id }) else { return }
        index.list[k].name = n
        saveIndex()
    }

    func deleteSong(_ id: String) {
        guard index.list.count > 1 else { show("Keep at least one song."); return }
        if id == index.current { stop() }
        try? FileManager.default.removeItem(at: songDir(id))
        index.list.removeAll { $0.id == id }
        if id == index.current {
            loaded = false                      // the deleted song must not be saved over the next one
            loadSong(index.list[0].id)
        }
        saveIndex()
    }

    func importAudio(_ url: URL) {
        guard let a = song.armed else { show("Arm a track first, then import."); return }
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        guard let x = Engine.readFile(url, rate: engine.sampleRate), !x.isEmpty else { show("That file couldn't be read."); return }
        stop()
        undoData = engine.write(Engine.Take(track: a, samples: x, start: Int(engine.head * engine.sampleRate)))
        undoTrack = a
        hasAudio[a] = true
        saveTrack(a)
        sheet = nil
        show("Imported into \(song.tracks[a].name) at \(Fx.time(engine.head)).")
    }

    func bounce() {
        stop()
        guard engine.songDuration > 0 else { show("Nothing to bounce yet."); return }
        let safe = String(songName.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }).trimmingCharacters(in: .whitespaces)
        let name = safe.isEmpty ? "Song" : safe
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Bounce-\(Int(Date().timeIntervalSince1970))")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let mix = dir.appendingPathComponent("\(name) - mix.wav")
            try engine.bounce(song: song, to: mix)
            var urls = [mix]
            for i in 0..<song.trackCount where !engine.tracks[i].isEmpty {
                let u = dir.appendingPathComponent("\(name) - \(i + 1) dry.wav")
                try Engine.writeFile(engine.tracks[i], rate: engine.sampleRate, to: u, wav: true)
                urls.append(u)
            }
            sheet = nil
            shareURLs = urls
        } catch {
            show("The bounce didn't finish: \(error.localizedDescription)")
        }
    }

    // MARK: messages

    func toggleSheet(_ s: Sheet) { sheet = sheet == s ? nil : s }

    func show(_ msg: String) {
        toast = msg
        toastWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: w)
    }

    var statusText: String {
        if recording && engine.countingIn { return "Count-in…" }
        if recording && engine.recLoop != nil {
            return "Loop recording \(song.tracks[engine.recTrack].name) · pass \(engine.loopPass) · ■ keeps the last full pass"
        }
        if recording {
            return "Recording \(song.tracks[engine.recTrack].name)" + (engine.recordUntil != nil ? " · stops at the loop end" : " · tap ■ to punch out")
        }
        let loopNote = song.loop.on ? " · loop \(loopLabel)" : ""          // 3. always say when the loop is on
        guard let a = song.armed else { return "Tap R on a strip to arm it" + loopNote }
        if engine.songDuration == 0 && !song.loop.on { return "\(song.tracks[a].name) armed · tap the red square to record" }
        return "\(song.tracks[a].name) armed" + loopNote
    }
}
