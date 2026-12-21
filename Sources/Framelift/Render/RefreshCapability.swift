// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CoreGraphics
import Foundation

struct RefreshCapability: Equatable, Sendable {
    var minInterval: Double
    var maxInterval: Double
    var granularity: Double
    var modeHz: Double

    var isVariable: Bool { minInterval > 0 && maxInterval > minInterval * 1.05 + 0.0002 }
    var maxHz: Double { minInterval > 0 ? 1 / minInterval : 0 }
    var minHz: Double { maxInterval > 0 ? 1 / maxInterval : 0 }

    var summary: String {
        let raw = String(format: "minInterval=%.5f maxInterval=%.5f granularity=%.5f mode=%.2f Hz", minInterval, maxInterval, granularity, modeHz)
        return isVariable
            ? String(format: "variable %.0f-%.0f Hz (%@)", minHz, maxHz, raw)
            : String(format: "fixed %.2f Hz (%@)", maxHz, raw)
    }

    static func of(_ screen: NSScreen) -> RefreshCapability {
        var modeHz = 0.0
        if let id = DisplayCatalog.displayID(of: screen), let mode = CGDisplayCopyDisplayMode(id) { modeHz = mode.refreshRate }
        return RefreshCapability(minInterval: screen.minimumRefreshInterval, maxInterval: screen.maximumRefreshInterval,
                                 granularity: screen.displayUpdateGranularity, modeHz: modeHz)
    }
}
