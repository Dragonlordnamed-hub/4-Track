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
}

struct LoopSettings: Codable, Equatable {
    var on = false
    var a: Double = 0
    var b: Double = 0
    var snap = true
    var isSet: Bool { b - a > 0.05 }
}

/// Everything about one song except the audio itself (that lives in track-N.caf files next to song.json).
struct SongSettings: Codable, Equatable {
    var tracks: [TrackSettings] = (0..<4).map { TrackSettings(index: $0) }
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
enum InputChoice: String, Codable, CaseIterable {
    case iphone, headset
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
