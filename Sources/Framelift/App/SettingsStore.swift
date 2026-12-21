// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

enum StreamPreset: String, CaseIterable, Identifiable {
    case p1080fps30, p1080fps60, p720fps30, p720fps60

    var id: String { rawValue }
    var width: UInt32 { is1080 ? 1920 : 1280 }
    var height: UInt32 { is1080 ? 1080 : 720 }
    var fps: UInt32 { self == .p720fps30 || self == .p1080fps30 ? 30 : 60 }
    var title: String { "\(height)p · \(fps == 30 ? "30 → 60" : "60") fps" }

    private var is1080: Bool { self == .p1080fps30 || self == .p1080fps60 }

    init?(settings: StreamSettings) {
        guard
            let match = Self.allCases.first(where: {
                $0.width == settings.width && $0.height == settings.height && $0.fps == settings.streamFPS
            })
        else { return nil }
        self = match
    }

    func apply(to settings: inout StreamSettings) {
        settings.width = width
        settings.height = height
        settings.streamFPS = fps
        let range = StreamSettingsLimits.bitrateRangeKbps(fps: fps)
        settings.bitrateKbps = min(max(settings.bitrateKbps, range.lowerBound), range.upperBound)
    }
}

enum StreamSettingsLimits {
    static func bitrateRangeKbps(fps: UInt32) -> ClosedRange<UInt32> {
        2000...(fps == 60 ? 250_000 : 120_000)
    }
    static let sharpnessRange: ClosedRange<Double> = 0...1.5
    static let defaultSharpness = 0.5
}

/// Loads and saves `StreamSettings` as JSON in UserDefaults. Unknown or corrupt data falls back to defaults.
struct SettingsStore {
    static let key = "framelift.streamSettings.v1"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> StreamSettings {
        guard let data = defaults.data(forKey: Self.key),
            let decoded = try? JSONDecoder().decode(StreamSettings.self, from: data)
        else { return StreamSettings() }
        return Self.sanitized(decoded)
    }

    func save(_ settings: StreamSettings) {
        guard let data = try? JSONEncoder().encode(Self.sanitized(settings)) else { return }
        defaults.set(data, forKey: Self.key)
    }

    static func sanitized(_ settings: StreamSettings) -> StreamSettings {
        var result = settings
        (StreamPreset(settings: result) ?? .p1080fps30).apply(to: &result)
        let sharp = StreamSettingsLimits.sharpnessRange
        result.sharpness =
            result.sharpness.isFinite
            ? min(max(result.sharpness, sharp.lowerBound), sharp.upperBound) : StreamSettingsLimits.defaultSharpness
        result.audioOffsetMs = result.audioOffsetMs.isFinite ? min(250, max(-250, result.audioOffsetMs)) : 0
        return result
    }

    /// The target display if it is still connected (a TV may have been unplugged), else nil = main window's screen.
    static func resolvedDisplayID(_ requested: UInt32?, available: [UInt32]) -> UInt32? {
        guard let requested, available.contains(requested) else { return nil }
        return requested
    }
}
