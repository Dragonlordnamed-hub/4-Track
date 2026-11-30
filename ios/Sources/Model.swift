import Foundation

/// One track's mix and tone settings. Knob values are 0...1 or -1...1, like the web version.
struct TrackSettings: Codable, Equatable {
    var name: String
    var vol: Double = Fx.zeroDb
    var pan: Double = 0
    var mute = false
    var solo = false
    var hpf: Double = 0
    var low: Double = 0
    var mid: Double = 0
    var freq: Double = 0.5
    var high: Double = 0
    var drive: Double = 0
    var comp: Double = 0
    var char: Double = 0

    init(index: Int) { name = "Track \(index + 1)" }

    // Read older saves too: any setting missing from the file keeps its default.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Track"
        vol = try c.decodeIfPresent(Double.self, forKey: .vol) ?? Fx.zeroDb
        pan = try c.decodeIfPresent(Double.self, forKey: .pan) ?? 0
        mute = try c.decodeIfPresent(Bool.self, forKey: .mute) ?? false
        solo = try c.decodeIfPresent(Bool.self, forKey: .solo) ?? false
        hpf = try c.decodeIfPresent(Double.self, forKey: .hpf) ?? 0
        low = try c.decodeIfPresent(Double.self, forKey: .low) ?? 0
        mid = try c.decodeIfPresent(Double.self, forKey: .mid) ?? 0
        freq = try c.decodeIfPresent(Double.self, forKey: .freq) ?? 0.5
        high = try c.decodeIfPresent(Double.self, forKey: .high) ?? 0
        drive = try c.decodeIfPresent(Double.self, forKey: .drive) ?? 0
        comp = try c.decodeIfPresent(Double.self, forKey: .comp) ?? 0
        char = try c.decodeIfPresent(Double.self, forKey: .char) ?? 0
    }
}

struct LoopSettings: Codable, Equatable {
    var on = false
    var a: Double = 0
    var b: Double = 0
    var snap = true
    var isSet: Bool { b - a > 0.05 }
}

/// The most tracks a song can have. A song shows 4 or 8 of them (`trackCount`).
let maxTracks = 8

/// Everything about one song except the audio itself (that lives in track-N.caf files next to song.json).
struct SongSettings: Codable, Equatable {
    var tracks: [TrackSettings] = (0..<maxTracks).map { TrackSettings(index: $0) }
    var trackCount = 4
    var armed: Int? = 0
    var bookmark: Double? = nil
    var bpm: Double = 120
    var beats: Int = 4
    var click = false
    var clickVol: Double = 0.7
    var countIn: Int = 1
    var preroll: Double = 2
    var loop = LoopSettings()

    var beatDur: Double { 60 / bpm }
    var barDur: Double { beatDur * Double(beats) }

    init() {}

    // Read older saves too (4-track songs, settings added later): missing values keep their defaults.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        var t = try c.decodeIfPresent([TrackSettings].self, forKey: .tracks) ?? []
        while t.count < maxTracks { t.append(TrackSettings(index: t.count)) }
        tracks = Array(t.prefix(maxTracks))
        trackCount = (try c.decodeIfPresent(Int.self, forKey: .trackCount)) == 8 ? 8 : 4
        armed = try c.decodeIfPresent(Int.self, forKey: .armed)
        bookmark = try c.decodeIfPresent(Double.self, forKey: .bookmark)
        bpm = try c.decodeIfPresent(Double.self, forKey: .bpm) ?? 120
        beats = try c.decodeIfPresent(Int.self, forKey: .beats) ?? 4
        click = try c.decodeIfPresent(Bool.self, forKey: .click) ?? false
        clickVol = try c.decodeIfPresent(Double.self, forKey: .clickVol) ?? 0.7
        countIn = try c.decodeIfPresent(Int.self, forKey: .countIn) ?? 1
        preroll = try c.decodeIfPresent(Double.self, forKey: .preroll) ?? 2
        loop = try c.decodeIfPresent(LoopSettings.self, forKey: .loop) ?? LoopSettings()
        if let a = armed, a >= trackCount { armed = nil }
    }
}

struct SongRef: Codable, Identifiable, Equatable {
    var id: String
    var name: String
}

struct SongIndex: Codable {
    var list: [SongRef]
    var current: String
}

/// Which microphone records.
/// - iphone: the iPhone's own mic; playback stays in AirPods / Bluetooth / wired headphones at full quality.
/// - headset: the headset's mic (AirPods switch to call mode: lower quality both ways).
/// - airpods: the AirPods mic at studio quality (iOS 26, AirPods with the H2 chip); playback stays good too.
enum InputChoice: String, Codable, CaseIterable {
    case iphone, headset, airpods
}

struct DeviceSettings: Codable, Equatable {
    var input: InputChoice = .iphone
    var latencyMs: Double = 0
    var monitor = false
}

/// Number mappings shared by the engine and the knobs.
enum Fx {
    static let zeroDb = 60.0 / 66.0
    static func faderDb(_ p: Double) -> Double { 66 * p - 60 }
    static func faderText(_ p: Double) -> String {
        if p <= 0.01 { return "−∞ dB" }
        let d = faderDb(p)
        return (d > 0.05 ? "+" : "") + String(format: "%.1f dB", d)
    }
    static func hpfHz(_ v: Double) -> Double { 20 * pow(20, v) }
    static func midHz(_ v: Double) -> Double { 200 * pow(25, v) }
    static func charHz(_ v: Double) -> Double { 20000 * pow(0.25, v) }
    static func time(_ t: Double) -> String {
        let t = max(0, t)
        return String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
    }
    static func time1(_ t: Double) -> String {
        let t = max(0, t)
        return time(t) + "." + String(Int((t.truncatingRemainder(dividingBy: 1)) * 10))
    }
}
