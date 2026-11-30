import AVFoundation

/// One track's signal chain: player → EQ (HPF, low, mid, high, CHAR roll-off) → drive → compressor → level/pan.
final class TrackChain {
    let player = AVAudioPlayerNode()
    let eq = AVAudioUnitEQ(numberOfBands: 5)
    let drive = AVAudioUnitDistortion()
    let comp: AVAudioUnitEffect
    let out = AVAudioMixerNode()
    var peak: Float = 0
    var recMuted = false
    private var settings = TrackSettings(index: 0)
    private var audible = true

    init() {
        let desc = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                             componentSubType: kAudioUnitSubType_DynamicsProcessor,
                                             componentManufacturer: kAudioUnitManufacturer_Apple,
                                             componentFlags: 0, componentFlagsMask: 0)
        comp = AVAudioUnitEffect(audioComponentDescription: desc)
        let b = eq.bands
        b[0].filterType = .highPass;   b[0].frequency = 20;    b[0].bypass = true
        b[1].filterType = .lowShelf;   b[1].frequency = 150;   b[1].gain = 0; b[1].bypass = false
        b[2].filterType = .parametric; b[2].frequency = 1000;  b[2].bandwidth = 1.4; b[2].gain = 0; b[2].bypass = false
        b[3].filterType = .highShelf;  b[3].frequency = 7000;  b[3].gain = 0; b[3].bypass = false
        b[4].filterType = .lowPass;    b[4].frequency = 20000; b[4].bypass = true
        drive.loadFactoryPreset(.multiDistortedCubed)
        drive.wetDryMix = 0
        drive.bypass = true
    }

    func attach(to engine: AVAudioEngine, format: AVAudioFormat, destination: AVAudioNode) {
        for n in [player, eq, drive, comp, out] as [AVAudioNode] { engine.attach(n) }
        engine.connect(player, to: eq, format: format)
        engine.connect(eq, to: drive, format: format)
        engine.connect(drive, to: comp, format: format)
        engine.connect(comp, to: out, format: format)
        engine.connect(out, to: destination, format: format)
    }

    func detach(from engine: AVAudioEngine) {
        out.removeTap(onBus: 0)
        for n in [player, eq, drive, comp, out] as [AVAudioNode] where engine.attachedNodes.contains(n) { engine.detach(n) }
    }

    func apply(_ t: TrackSettings, audible a: Bool) {
        settings = t
        audible = a
        let b = eq.bands
        b[0].bypass = t.hpf < 0.005
        b[0].frequency = Float(Fx.hpfHz(t.hpf))
        b[1].gain = Float(t.low * 12)
        b[2].gain = Float(t.mid * 12)
        b[2].frequency = Float(Fx.midHz(t.freq))
        b[3].gain = Float(t.high * 12)
        b[4].bypass = t.char < 0.01
        b[4].frequency = Float(Fx.charHz(t.char))
        let d = max(t.drive, t.char * 0.25)
        drive.bypass = d < 0.01
        drive.wetDryMix = Float(d * 55)
        drive.preGain = Float(-10 + d * 14)
        comp.bypass = t.comp < 0.01
        setParam(kDynamicsProcessorParam_Threshold, Float(-40 * t.comp))
        setParam(kDynamicsProcessorParam_HeadRoom, Float(max(0.5, 30 - 28 * t.comp)))
        setParam(kDynamicsProcessorParam_AttackTime, 0.004)
        setParam(kDynamicsProcessorParam_ReleaseTime, 0.18)
        // Fader level and the compressor's make-up gain go in the EQ's overall gain: it can boost, a mixer can't.
        eq.globalGain = Float(min(24, Fx.faderDb(max(t.vol, 0.02)) + t.comp * 10))
        out.pan = Float(t.pan)
        updateLevel()
    }

    func updateLevel() {
        out.outputVolume = (!audible || recMuted || settings.vol <= 0.01) ? 0 : 1
    }

    private func setParam(_ id: AudioUnitParameterID, _ v: Float) {
        AudioUnitSetParameter(comp.audioUnit, id, kAudioUnitScope_Global, 0, v, 0)
    }
}

/// The audio engine: playback of four tracks, a gapless loop, the click, recording and the bounce.
final class Engine {
    private(set) var engine = AVAudioEngine()
    private(set) var chains: [TrackChain] = []
    private var clickPlayer = AVAudioPlayerNode()
    private var monitorMix = AVAudioMixerNode()
    private var inputTapped = false
    private(set) var sampleRate: Double = 48000
    private(set) var format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    private(set) var hasInput = false
    private(set) var inputRate: Double = 48000
    var inputPeak: Float = 0

    /// Audio of each track: mono samples at `sampleRate`.
    var tracks: [[Float]] = Array(repeating: [], count: maxTracks)
    func duration(_ i: Int) -> Double { Double(tracks[i].count) / sampleRate }
    /// Length of the song: the longest of the tracks the song shows (4 or 8).
    var songDuration: Double { (0..<clock.trackCount).map(duration).max() ?? 0 }

    /// Tempo, click and loop settings the transport reads.
    private(set) var clock = SongSettings()

    // transport
    private(set) var playing = false
    private(set) var looping = false
    private var startHost: UInt64 = 0          // host time the song reaches startPos (after any count-in)
    private var startPos: Double = 0
    private var loopA = 0.0, loopB = 0.0
    private var generation = 0
    private var clickCursor = 0.0
    var head: Double = 0

    static func secs(_ h: UInt64) -> Double { AVAudioTime.seconds(forHostTime: h) }
    static func host(_ s: Double) -> UInt64 { AVAudioTime.hostTime(forSeconds: max(0, s)) }

    // MARK: session and graph

    /// Record from the iPhone mic while playback stays in AirPods (A2DP), or use the headset's own mic (HFP).
    static func configureSession(_ input: InputChoice) {
        let s = AVAudioSession.sharedInstance()
        var opts: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP]
        if input == .headset { opts.insert(.allowBluetooth) }
        if input == .airpods {
            if #available(iOS 26.0, *) { opts.insert(.bluetoothHighQualityRecording) } else { opts.insert(.allowBluetooth) }
        }
        do {
            try s.setCategory(.playAndRecord, mode: .default, options: opts)
            // Very short buffers suit the speaker and wired headphones; Bluetooth needs iOS to choose its own.
            let bluetoothOut = s.currentRoute.outputs.contains { [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP].contains($0.portType) }
            if !bluetoothOut { try? s.setPreferredIOBufferDuration(0.005) }
            try s.setActive(true)
        } catch {
            print("Audio session:", error)
        }
        let inputs = s.availableInputs ?? []
        if input == .iphone, let mic = inputs.first(where: { $0.portType == .builtInMic }) {
            try? s.setPreferredInput(mic)
        } else if input != .iphone, let hs = inputs.first(where: { $0.portType != .builtInMic }) {
            try? s.setPreferredInput(hs)
        }
    }

    /// Builds the audio engine. `useMic: false` starts without the microphone (used after a failed start).
    func start(input: InputChoice, monitor: Bool, useMic: Bool = true, configure: Bool = true) {
        stop()
        teardown()
        if configure { Engine.configureSession(input) }
        // A brand-new engine every time, made after the session is set up, so it sees the mic's real
        // format. (Reusing the old one after a mic change gave it a stale sample rate, and iOS closes
        // the app when a recording tap doesn't match the hardware.)
        engine = AVAudioEngine()
        clickPlayer = AVAudioPlayerNode()
        monitorMix = AVAudioMixerNode()
        let outFmt = engine.outputNode.outputFormat(forBus: 0)
        let newRate = outFmt.sampleRate > 0 ? outFmt.sampleRate : AVAudioSession.sharedInstance().sampleRate
        if newRate != sampleRate && newRate > 0 {
            tracks = tracks.map { Engine.resample($0, from: sampleRate, to: newRate) }
            sampleRate = newRate
        }
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        chains = (0..<maxTracks).map { _ in TrackChain() }
        for c in chains {
            c.attach(to: engine, format: format, destination: engine.mainMixerNode)
            c.out.installTap(onBus: 0, bufferSize: 512, format: nil) { [weak c] buf, _ in c?.peak = Engine.peak(buf) }
        }
        engine.attach(clickPlayer)
        engine.connect(clickPlayer, to: engine.mainMixerNode, format: format)
        hasInput = false
        inputFormatText = useMic ? "no mic found" : "mic off"
        if useMic {
            let hw = engine.inputNode.inputFormat(forBus: 0)        // the mic's format right now
            if hw.sampleRate > 0 && hw.channelCount > 0 {
                inputRate = hw.sampleRate
                engine.attach(monitorMix)
                engine.connect(engine.inputNode, to: monitorMix, format: hw)
                engine.connect(monitorMix, to: engine.mainMixerNode, format: nil)
                monitorMix.outputVolume = monitor ? 1 : 0
                engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: hw) { [weak self] buf, when in
                    self?.input(buf, when)
                }
                inputTapped = true
                hasInput = true
                inputFormatText = "\(Int(hw.sampleRate)) Hz, \(hw.channelCount) ch"
            }
        }
        apply(clock)
        engine.prepare()
        do { try engine.start() } catch { print("Engine start:", error) }
    }

    private func teardown() {
        stopCapture()
        engine.stop()
        if inputTapped { engine.inputNode.removeTap(onBus: 0); inputTapped = false }
        for c in chains { c.detach(from: engine) }
        chains = []
        for n in [clickPlayer, monitorMix] as [AVAudioNode] where engine.attachedNodes.contains(n) { engine.detach(n) }
    }

    var isRunning: Bool { engine.isRunning }

    func apply(_ song: SongSettings) {
        clock = song
        let solo = song.tracks.prefix(song.trackCount).contains { $0.solo }
        for (i, c) in chains.enumerated() {
            let t = song.tracks[i]
            c.apply(t, audible: i < song.trackCount && !(t.mute || (solo && !t.solo)))   // hidden tracks stay silent
        }
        if !countingIn { clickPlayer.volume = song.click ? Float(song.clickVol) : 0 }
    }

    func setMonitor(_ on: Bool) { monitorMix.outputVolume = on ? 1 : 0 }

    static func peak(_ b: AVAudioPCMBuffer) -> Float {
        guard let d = b.floatChannelData else { return 0 }
        let n = Int(b.frameLength)
        var p: Float = 0
        var i = 0
        while i < n { let v = abs(d[0][i]); if v > p { p = v }; i += 2 }
        return p
    }

    // MARK: transport

    var position: Double {
        guard playing else { return head }
        let now = mach_absolute_time()
        if now < startHost { return startPos }
        var p = startPos + Engine.secs(now - startHost)
        if looping && p >= loopB { p = loopA + (p - loopB).truncatingRemainder(dividingBy: loopB - loopA) }
        return p
    }

    var countingIn: Bool { playing && mach_absolute_time() < startHost }

    /// Song time of a host time, without wrapping (recording always runs straight through).
    func songTime(ofHost h: UInt64) -> Double {
        h >= startHost ? startPos + Engine.secs(h - startHost) : startPos - Engine.secs(startHost - h)
    }

    func play(from pos: Double, delay: Double = 0.08, allowLoop: Bool = true, countInBars: Int = 0) {
        stopPlayers()
        guard engine.isRunning else { return }
        let gen = generation
        let c = clock
        looping = allowLoop && c.loop.on && c.loop.isSet
        loopA = c.loop.a
        loopB = c.loop.b
        var p0 = max(0, pos)
        if looping && p0 >= loopB { p0 = loopA }
        startPos = p0
        let countDur = Double(countInBars) * c.barDur
        let clickStart = mach_absolute_time() + Engine.host(delay)
        startHost = clickStart + Engine.host(countDur)
        let at = AVAudioTime(hostTime: startHost)

        for i in 0..<c.trackCount {
            let pl = chains[i].player
            if looping {
                if let first = segment(i, p0, loopB) { pl.scheduleBuffer(first, at: nil, options: [], completionHandler: nil) }
                if let pass = segment(i, loopA, loopB) {
                    scheduleRepeating(pl, pass, gen)
                    scheduleRepeating(pl, pass, gen)
                }
            } else if let seg = segment(i, p0, duration(i)) {
                pl.scheduleBuffer(seg, at: nil, options: [], completionHandler: nil)
            }
            pl.play(at: at)
        }

        // click: count-in first, then the song's own grid
        if countInBars > 0, let ci = clickBuffer(from: p0 - countDur, to: p0, origin: p0 - countDur) {
            clickPlayer.scheduleBuffer(ci, at: nil, options: [], completionHandler: nil)
            clickPlayer.volume = Float(c.clickVol)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + countDur) { [weak self] in
                guard let self, self.generation == gen else { return }
                self.clickPlayer.volume = self.clock.click ? Float(self.clock.clickVol) : 0
            }
        } else {
            clickPlayer.volume = c.click ? Float(c.clickVol) : 0
        }
        if looping {
            if let first = clickBuffer(from: p0, to: loopB, origin: 0) { clickPlayer.scheduleBuffer(first, at: nil, options: [], completionHandler: nil) }
            if let pass = clickBuffer(from: loopA, to: loopB, origin: 0) {
                scheduleRepeating(clickPlayer, pass, gen)
                scheduleRepeating(clickPlayer, pass, gen)
            }
        } else {
            clickCursor = p0
            queueClickBar(gen)
            queueClickBar(gen)
        }
        clickPlayer.play(at: AVAudioTime(hostTime: clickStart))
        playing = true
    }

    func stop() {
        guard playing else { return }
        head = position
        stopPlayers()
        playing = false
        looping = false
    }

    private func stopPlayers() {
        generation += 1
        for c in chains { c.player.stop() }
        clickPlayer.stop()
    }

    /// Queue the same buffer again each time one finishes, so a loop repeats with no gap.
    private func scheduleRepeating(_ pl: AVAudioPlayerNode, _ buf: AVAudioPCMBuffer, _ gen: Int) {
        pl.scheduleBuffer(buf, at: nil, options: [], completionCallbackType: .dataConsumed) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == gen, self.playing else { return }
                self.scheduleRepeating(pl, buf, gen)
            }
        }
    }

    private func queueClickBar(_ gen: Int) {
        let bar = clock.barDur
        let end = (floor(clickCursor / bar + 1e-6) + 1) * bar
        guard let b = clickBuffer(from: clickCursor, to: end, origin: 0) else { return }
        clickCursor = end
        clickPlayer.scheduleBuffer(b, at: nil, options: [], completionCallbackType: .dataConsumed) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == gen, self.playing else { return }
                self.queueClickBar(gen)
            }
        }
    }

    /// A track's audio from `from` to `to` seconds, padded with silence so every track stays in step.
    private func segment(_ i: Int, _ from: Double, _ to: Double) -> AVAudioPCMBuffer? {
        let src = tracks[i]
        guard !src.isEmpty else { return nil }
        let a = Int((from * sampleRate).rounded())
        let n = Int(((to - from) * sampleRate).rounded())
        guard n > 0, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { return nil }
        b.frameLength = AVAudioFrameCount(n)
        let d = b.floatChannelData![0]
        d.initialize(repeating: 0, count: n)
        let lo = max(0, a), hi = min(src.count, a + n)
        if hi > lo {
            src.withUnsafeBufferPointer { p in (d + (lo - a)).update(from: p.baseAddress! + lo, count: hi - lo) }
        }
        return b
    }

    private func clickBuffer(from s: Double, to e: Double, origin o: Double) -> AVAudioPCMBuffer? {
        let n = Int(max(0, (e - s) * sampleRate).rounded())
        guard n > 0, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { return nil }
        b.frameLength = AVAudioFrameCount(n)
        let d = b.floatChannelData![0]
        d.initialize(repeating: 0, count: n)
        let bd = clock.beatDur, beats = clock.beats
        var k = Int(ceil((s - o) / bd - 1e-6))
        while true {
            let t = o + Double(k) * bd
            if t >= e { break }
            Engine.blip(into: d, at: Int(((t - s) * sampleRate).rounded()), count: n, rate: sampleRate,
                        accent: ((k % beats) + beats) % beats == 0)
            k += 1
        }
        return b
    }

    private static func blip(into d: UnsafeMutablePointer<Float>, at start: Int, count: Int, rate: Double, accent: Bool) {
        let f = accent ? 1760.0 : 1100.0
        let amp: Float = accent ? 0.5 : 0.32
        let len = Int(0.035 * rate)
        for j in 0..<len {
            let i = start + j
            if i < 0 || i >= count { continue }
            let env = Float(exp(-Double(j) / (0.008 * rate)))
            let sq: Float = sin(2 * Double.pi * f * Double(j) / rate) >= 0 ? 1 : -1
            d[i] += sq * amp * env
        }
    }

    // MARK: recording

    struct Take {
        let track: Int
        let samples: [Float]
        let start: Int
    }

    private let recLock = NSLock()
    private var recBuf: [Float] = []
    private var recFirstHost: UInt64? = nil
    private var recording = false
    private(set) var recTrack = 0
    private var recFrom = 0.0
    private(set) var recordUntil: Double? = nil
    private(set) var recLoop: (a: Double, b: Double)? = nil      // set while loop-recording
    /// Mic blocks received so far, for the mic test: 0 means iOS is sending the app nothing.
    private(set) var inputBlocks = 0
    var inputFormatText = "not open"

    private func input(_ b: AVAudioPCMBuffer, _ when: AVAudioTime) {
        guard let d = b.floatChannelData else { return }
        let n = Int(b.frameLength)
        let host = when.isHostTimeValid ? when.hostTime : mach_absolute_time() - Engine.host(Double(n) / inputRate)
        ingest(d[0], n, host)
    }

    /// Mic audio from either route (the engine's input or the capture route) ends up here.
    private func ingest(_ p: UnsafePointer<Float>, _ n: Int, _ host: UInt64) {
        var pk: Float = 0
        var i = 0
        while i < n { let v = abs(p[i]); if v > pk { pk = v }; i += 2 }
        inputPeak = pk
        inputBlocks &+= 1
        recLock.lock()
        defer { recLock.unlock() }
        guard recording else { return }
        if recFirstHost == nil { recFirstHost = host }
        recBuf.append(contentsOf: UnsafeBufferPointer(start: p, count: n))
    }

    // MARK: capture route

    private var capture: CaptureMic?
    private(set) var usingCapture = false

    /// Hear the mic through AVCaptureSession instead of the engine's input. Call after start(useMic: false).
    func startCapture() -> Bool {
        capture?.stop()
        let c = CaptureMic()
        c.onAudio = { [weak self] p, n, rate, host in
            guard let self else { return }
            if rate > 0 && rate != self.inputRate { self.recLock.lock(); self.inputRate = rate; self.recLock.unlock() }
            self.ingest(p, n, host)
        }
        guard c.start() else { return false }
        capture = c
        usingCapture = true
        hasInput = true
        inputFormatText = "capture route"
        return true
    }

    private func stopCapture() {
        capture?.stop()
        capture = nil
        usingCapture = false
    }

    /// Which pass of the loop is playing while loop-recording (1, 2, 3…).
    var loopPass: Int {
        guard let l = recLoop, playing, mach_absolute_time() >= startHost else { return 1 }
        return Int(floor((songTime(ofHost: mach_absolute_time()) - startPos) / (l.b - l.a))) + 1
    }

    func beginRecording(track: Int, from: Double, until: Double?, loop: (a: Double, b: Double)? = nil) {
        recLock.lock()
        recBuf = []
        recBuf.reserveCapacity(Int(inputRate * 120))
        recFirstHost = nil
        recording = true
        recLock.unlock()
        recTrack = track
        recFrom = from
        recordUntil = until
        recLoop = loop
        // The armed track goes quiet from the punch-in point, like tape being recorded over.
        let punch = from >= startPos ? startHost + Engine.host(from - startPos) : startHost
        let wait = Engine.secs(punch > mach_absolute_time() ? punch - mach_absolute_time() : 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.recording else { return }
            self.chains[track].recMuted = true
            self.chains[track].updateLevel()
        }
    }

    struct Result {
        var take: Take?
        var why = ""                 // when there's no take: what went wrong, in plain words
        var passes: [[Float]] = []   // loop recording: every full pass, oldest first
        var passStart = 0
    }

    /// Stops recording and returns the take cut to the recorded section.
    func endRecording(latencyMs: Double) -> Result {
        recLock.lock()
        recording = false
        let raw = recBuf
        let first = recFirstHost
        recBuf = []
        recLock.unlock()
        let loop = recLoop
        recLoop = nil
        if recTrack < chains.count { chains[recTrack].recMuted = false; chains[recTrack].updateLevel() }
        guard let first, !raw.isEmpty else { return Result(take: nil, why: "the mic sent no sound at all") }
        var rawPeak: Float = 0
        for v in raw where abs(v) > rawPeak { rawPeak = abs(v) }
        if rawPeak < 1e-5 { return Result(take: nil, why: "the mic sent only silence (\(raw.count) samples of zero)") }
        let s = AVAudioSession.sharedInstance()
        let lat = s.inputLatency + s.outputLatency + latencyMs / 1000
        let place = songTime(ofHost: first) - lat
        let pcm = Engine.resample(raw, from: inputRate, to: sampleRate)
        let sr = sampleRate
        let isLoud = { (x: ArraySlice<Float>) -> Bool in x.contains { abs($0) > 1e-5 } }

        if let l = loop {
            // Loop recording: cut the recording into passes of the loop and keep every full one.
            let len = l.b - l.a
            var passes: [[Float]] = []
            var k = 0
            while true {
                let u0 = startPos + Double(k) * len               // unwrapped song time this pass starts
                let i0 = Int(((u0 - place) * sr).rounded()), i1 = i0 + Int((len * sr).rounded())
                if i1 > pcm.count { break }
                let whole = startPos <= l.a + 0.01 || k > 0       // a pass that began mid-loop isn't whole
                if i0 >= 0 && whole && isLoud(pcm[i0..<i1]) { passes.append(Array(pcm[i0..<i1])) }
                k += 1
            }
            let start = Int((l.a * sr).rounded())
            if let last = passes.last {
                return Result(take: Take(track: recTrack, samples: last, start: start), passes: passes, passStart: start)
            }
            // Stopped before one full pass: keep what there is, from the start of the pass it was in.
            let u0 = startPos + Double(max(0, k)) * len
            let i0 = max(0, Int(((u0 - place) * sr).rounded()))
            if i0 < pcm.count, pcm.count - i0 > Int(sr * 0.05), isLoud(pcm[i0...]) {
                let at = Int(((startPos > l.a + 0.01 && k == 0 ? startPos : l.a) * sr).rounded())
                return Result(take: Take(track: recTrack, samples: Array(pcm[i0...]), start: at))
            }
            return Result(take: nil, why: "stopped before the loop came round, so there was nothing to keep")
        }

        var take = pcm[...]
        var start = Int((place * sr).rounded())
        let skip = Int(((recFrom - place) * sr).rounded())          // drop count-in and pre-roll
        if skip > 0 { take = take.dropFirst(min(skip, take.count)); start = Int((recFrom * sr).rounded()) }
        if start < 0 { take = take.dropFirst(min(-start, take.count)); start = 0 }
        if let u = recordUntil {                                    // stop at the loop end
            let maxN = Int((u * sr).rounded()) - start
            if maxN > 0 && take.count > maxN { take = take.prefix(maxN) }
        }
        if take.count <= Int(sr * 0.05) { return Result(take: nil, why: "it stopped during the count-in, before recording began") }
        if !isLoud(take) { return Result(take: nil, why: "the sound came before the recording point (try Overdub timing)") }
        return Result(take: Take(track: recTrack, samples: Array(take), start: start))
    }

    /// Writes a take into its track and returns what the track held before (for undo).
    @discardableResult
    func write(_ t: Take) -> [Float] {
        let old = tracks[t.track]
        var out = old
        let end = t.start + t.samples.count
        if out.count < end { out += [Float](repeating: 0, count: end - out.count) }
        out.replaceSubrange(t.start..<end, with: t.samples)
        tracks[t.track] = out
        return old
    }

    // MARK: files

    static func resample(_ x: [Float], from: Double, to: Double) -> [Float] {
        guard from != to, from > 0, to > 0, !x.isEmpty else { return x }
        let n = Int((Double(x.count) * to / from).rounded())
        let r = from / to
        var y = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let p = Double(i) * r
            let j = Int(p)
            let f = Float(p - Double(j))
            let a = j < x.count ? x[j] : 0
            let b = j + 1 < x.count ? x[j + 1] : 0
            y[i] = a * (1 - f) + b * f
        }
        return y
    }

    /// Mono file: CAF (32-bit float) for storage, or 16-bit WAV to share.
    static func writeFile(_ x: [Float], rate: Double, to url: URL, wav: Bool) throws {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let settings: [String: Any] = wav
            ? [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
               AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
               AVLinearPCMIsNonInterleaved: false]
            : fmt.settings
        try? FileManager.default.removeItem(at: url)
        let f = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk = 65536
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(chunk)) else { return }
        var i = 0
        while i < x.count {
            let n = min(chunk, x.count - i)
            x.withUnsafeBufferPointer { p in buf.floatChannelData![0].update(from: p.baseAddress! + i, count: n) }
            buf.frameLength = AVAudioFrameCount(n)
            try f.write(from: buf)
            i += n
        }
    }

    /// Reads any audio file as mono samples at `rate`.
    static func readFile(_ url: URL, rate: Double) -> [Float]? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let fmt = f.processingFormat
        let n = AVAudioFrameCount(f.length)
        guard n > 0, let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n) else { return nil }
        do { try f.read(into: b) } catch { return nil }
        guard let data = b.floatChannelData else { return nil }
        let ch = Int(fmt.channelCount), len = Int(b.frameLength)
        var m = [Float](repeating: 0, count: len)
        for c in 0..<ch { for i in 0..<len { m[i] += data[c][i] / Float(ch) } }
        return resample(m, from: fmt.sampleRate, to: rate)
    }

    /// Renders the mix (every track through its chain, fader and pan) to a stereo 16-bit WAV.
    func bounce(song: SongSettings, to url: URL) throws {
        let dur = songDuration
        guard dur > 0 else { return }
        let e = AVAudioEngine()
        let stereo = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        try e.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: 4096)
        let solo = song.tracks.prefix(song.trackCount).contains { $0.solo }
        var keep: [TrackChain] = []
        for i in 0..<song.trackCount {
            guard let seg = segment(i, 0, duration(i)) else { continue }
            let c = TrackChain()
            c.attach(to: e, format: format, destination: e.mainMixerNode)
            let t = song.tracks[i]
            c.apply(t, audible: !(t.mute || (solo && !t.solo)))
            c.player.scheduleBuffer(seg, at: nil, options: [], completionHandler: nil)
            keep.append(c)
        }
        try e.start()
        keep.forEach { $0.player.play() }
        let total = AVAudioFramePosition((dur + 0.5) * sampleRate)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
                                       AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                                       AVLinearPCMIsNonInterleaved: false]
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buf = AVAudioPCMBuffer(pcmFormat: e.manualRenderingFormat, frameCapacity: e.manualRenderingMaximumFrameCount) else { return }
        while e.manualRenderingSampleTime < total {
            let n = AVAudioFrameCount(min(AVAudioFramePosition(buf.frameCapacity), total - e.manualRenderingSampleTime))
            let status = try e.renderOffline(n, to: buf)
            if status == .success { try file.write(from: buf) } else if status == .error { break }
        }
        keep.forEach { $0.player.stop() }
        e.stop()
    }
}
