// SPDX-License-Identifier: AGPL-3.0-only
import CoreMedia
import CoreVideo
import Foundation

enum HostClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func now() -> UInt64 { mach_absolute_time() }

    static func seconds(_ ticks: UInt64) -> Double {
        Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }

    static func ticks(seconds: Double) -> UInt64 {
        UInt64(seconds * 1e9 * Double(timebase.denom) / Double(timebase.numer))
    }

    static func milliseconds(from start: UInt64, to end: UInt64) -> Double {
        end >= start ? seconds(end - start) * 1000 : -seconds(start - end) * 1000
    }
}

enum VideoCodecKind: Int, Codable, CaseIterable, Sendable {
    case h264 = 0, hevc = 1

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        switch try container.decode(Int.self) {
        case 0: self = .h264
        case 1, 2: self = .hevc
        default: throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown video codec")
        }
    }

    var label: String {
        switch self {
        case .h264: "H.264"
        case .hevc: "HEVC"
        }
    }
}

enum Upscaler: String, Codable, CaseIterable, Identifiable, Sendable {
    case sharp
    case metalFX
    case appleML

    var id: String { rawValue }
}

struct HUDRegion: Codable, Equatable, Sendable {
    static let limit = 4
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var box: SIMD4<Float>? {
        guard x >= 0, y >= 0, width >= 0.01, height >= 0.01,
            x + width <= 1, y + height <= 1
        else { return nil }
        return SIMD4(Float(x), Float(y), Float(x + width), Float(y + height))
    }
}

struct StreamSettings: Codable, Equatable, Sendable {
    var width: UInt32 = 1920
    var height: UInt32 = 1080
    var streamFPS: UInt32 = 30
    var bitrateKbps: UInt32 = 15000
    var codec: VideoCodecKind = .hevc
    var targetDisplayID: UInt32?
    var fullscreen: Bool = true
    var sceneCutFallback: Bool = true
    var showOverlay: Bool = false
    var protectSubtitles: Bool = true
    var reticleInputProtection: Bool = false
    var hudRegions: [HUDRegion] = []
    var audioOffsetMs: Double = 0
    var sharpness: Double = StreamSettingsLimits.defaultSharpness
    var upscaler: Upscaler = .sharp
}

extension StreamSettings {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = try c.decodeIfPresent(UInt32.self, forKey: .width) ?? width
        height = try c.decodeIfPresent(UInt32.self, forKey: .height) ?? height
        streamFPS = try c.decodeIfPresent(UInt32.self, forKey: .streamFPS) ?? streamFPS
        bitrateKbps = try c.decodeIfPresent(UInt32.self, forKey: .bitrateKbps) ?? bitrateKbps
        codec = try c.decodeIfPresent(VideoCodecKind.self, forKey: .codec) ?? codec
        targetDisplayID = try c.decodeIfPresent(UInt32.self, forKey: .targetDisplayID)
        fullscreen = try c.decodeIfPresent(Bool.self, forKey: .fullscreen) ?? fullscreen
        sceneCutFallback = try c.decodeIfPresent(Bool.self, forKey: .sceneCutFallback) ?? sceneCutFallback
        showOverlay = try c.decodeIfPresent(Bool.self, forKey: .showOverlay) ?? showOverlay
        protectSubtitles = try c.decodeIfPresent(Bool.self, forKey: .protectSubtitles) ?? protectSubtitles
        reticleInputProtection = try c.decodeIfPresent(Bool.self, forKey: .reticleInputProtection) ?? reticleInputProtection
        if let regions = try? c.decode([HUDRegion].self, forKey: .hudRegions) {
            hudRegions = Array(regions.lazy.filter { $0.box != nil }.prefix(HUDRegion.limit))
        }
        audioOffsetMs = try c.decodeIfPresent(Double.self, forKey: .audioOffsetMs) ?? audioOffsetMs
        sharpness = try c.decodeIfPresent(Double.self, forKey: .sharpness) ?? sharpness
        upscaler = (try? c.decodeIfPresent(Upscaler.self, forKey: .upscaler)) ?? upscaler
    }
}

struct EncodedVideoUnit: Sendable {
    var data: Data
    var codec: VideoCodecKind
    var framesLost: Int32
    var recovered: Bool
    var arrivalHostTime: UInt64
}

struct PCMChunk: Sendable {
    var samples: [Int16]
    var channels: UInt32
    var sampleRate: UInt32
    var firstSample: UInt64 = 0
    var arrivalHostTime: UInt64 = 0
    var discontinuity: Bool = false
}

struct DecodedFrame: @unchecked Sendable {
    var pixelBuffer: CVPixelBuffer
    var sequence: UInt64
    var arrivalHostTime: UInt64
    var decodedHostTime: UInt64
    /// True after loss, IDR recovery or decoder reset: never interpolate across it.
    var discontinuity: Bool
    var colourTags: ColourTags = .untagged
}

protocol FrameSink: AnyObject {
    func submit(_ frame: DecodedFrame)
    func reset()
}

struct ControllerSnapshot: Equatable, Sendable {
    struct Buttons: OptionSet, Sendable {
        let rawValue: UInt32
        static let cross = Buttons(rawValue: 1 << 0), circle = Buttons(rawValue: 1 << 1)
        static let square = Buttons(rawValue: 1 << 2), triangle = Buttons(rawValue: 1 << 3)
        static let left = Buttons(rawValue: 1 << 4), right = Buttons(rawValue: 1 << 5)
        static let up = Buttons(rawValue: 1 << 6), down = Buttons(rawValue: 1 << 7)
        static let l1 = Buttons(rawValue: 1 << 8), r1 = Buttons(rawValue: 1 << 9)
        static let l3 = Buttons(rawValue: 1 << 10), r3 = Buttons(rawValue: 1 << 11)
        static let options = Buttons(rawValue: 1 << 12), share = Buttons(rawValue: 1 << 13)
        static let touchpad = Buttons(rawValue: 1 << 14), ps = Buttons(rawValue: 1 << 15)
    }
    struct Touch: Equatable, Sendable {
        var id: Int8 = -1
        var x: UInt16 = 0  // 0...1919
        var y: UInt16 = 0  // 0...1079
    }
    var buttons: Buttons = []
    var leftX: Int16 = 0, leftY: Int16 = 0, rightX: Int16 = 0, rightY: Int16 = 0
    var l2: UInt8 = 0, r2: UInt8 = 0
    var touches: [Touch] = [Touch(), Touch()]
    var motionValid = false
    var gyro: SIMD3<Float> = .zero
    var accel: SIMD3<Float> = SIMD3(0, 1, 0)
    var motionTimestampUs: UInt64 = 0
}

protocol ControllerSink: AnyObject {
    func send(_ state: ControllerSnapshot)
}

enum ControllerEffectIntensity: Int32, Sendable {
    case off = 0, strong = 1, medium = 2, weak = 3

    var scale: Float {
        switch self {
        case .off: 0
        case .strong: 1
        case .medium: 0.5
        case .weak: 0.33
        }
    }
}

enum ControllerFeedbackEvent: Sendable {
    case rumble(left: UInt8, right: UInt8)
    case triggers(typeLeft: UInt8, left: [UInt8], typeRight: UInt8, right: [UInt8])
    case haptics([Int16])
    case motionReset
    case hapticIntensity(ControllerEffectIntensity)
    case triggerIntensity(ControllerEffectIntensity)
}

final class Telemetry: @unchecked Sendable {
    struct Snapshot: Sendable {
        var sourceFPS: Double = 0
        var displayedFPS: Double = 0
        var generatedFPS: Double = 0
        var displayHz: Double = 0
        var decodeMsP50: Double = 0
        var interpolateMsP50: Double = 0
        var interpolateMsP99: Double = 0
        var arrivalToPresentMsP50: Double = 0
        var droppedFrames: UInt64 = 0
        var repeatedFrames: UInt64 = 0
        var fallbackFrames: UInt64 = 0
        var packetsLost: UInt64 = 0
        var bitrateKbps: Double = 0
        var targetBitrateBps: Int64 = -1
        var interpolationBackend: String = "off"
    }

    static let shared = Telemetry()
    private let lock = NSLock()
    private var value = Snapshot()

    func update(_ body: (inout Snapshot) -> Void) {
        lock.lock(); defer { lock.unlock() }
        body(&value)
    }

    var snapshot: Snapshot {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}
