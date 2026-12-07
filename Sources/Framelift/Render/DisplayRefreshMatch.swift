// SPDX-License-Identifier: AGPL-3.0-only
// Temporarily matches fixed external displays to 60 fps output without changing their resolution.
import AppKit
import CoreGraphics

/// What the choice of a display mode depends on.
struct DisplayModeTraits: Equatable {
    /// Points.
    var width: Int
    var height: Int
    var pixelWidth: Int
    var pixelHeight: Int
    /// 0 when the mode reports none (built-in panels).
    var refreshHz: Double
    /// Usable for the desktop and not interlaced.
    var usable: Bool
}

enum DisplayRefreshMatch {
    /// 60, 120, 180 ... Hz, including 59.94 and 119.88.
    static func isMultipleOf60(_ hz: Double) -> Bool {
        let n = (hz / 60).rounded()
        return n >= 1 && abs(n - hz / 60) < 0.02
    }

    /// Index in `modes` of the mode to use instead of `current`, or nil to keep `current`.
    /// Only modes at the same resolution count: the fastest multiple of 60 below the current rate
    /// (144 -> 120 Hz), else the slowest one above it (a 50 Hz TV -> 60 Hz).
    static func pick(current: DisplayModeTraits, from modes: [DisplayModeTraits]) -> Int? {
        guard current.refreshHz.isFinite, current.refreshHz > 1, !isMultipleOf60(current.refreshHz) else { return nil }
        let candidates = modes.indices.filter { i in
            let m = modes[i]
            return m.usable && isMultipleOf60(m.refreshHz)
                && m.width == current.width && m.height == current.height
                && m.pixelWidth == current.pixelWidth && m.pixelHeight == current.pixelHeight
        }
        let slower = candidates.filter { modes[$0].refreshHz < current.refreshHz }
        if let best = slower.max(by: { modes[$0].refreshHz < modes[$1].refreshHz }) { return best }
        return candidates.min { modes[$0].refreshHz < modes[$1].refreshHz }
    }
}

struct DisplayRefreshMode: Equatable {
    var id: Int32
    var traits: DisplayModeTraits
}

@MainActor
protocol DisplayRefreshDriver {
    func isBuiltIn(_ display: CGDirectDisplayID) -> Bool
    func isMirrored(_ display: CGDirectDisplayID) -> Bool
    func currentMode(_ display: CGDirectDisplayID) -> DisplayRefreshMode?
    func modes(_ display: CGDirectDisplayID) -> [DisplayRefreshMode]
    func apply(_ mode: DisplayRefreshMode, to display: CGDirectDisplayID) -> Bool
}

/// Owns at most one temporary mode change. A failed restoration stays available for retry.
@MainActor
final class DisplayRefreshMatcher {
    private let driver: any DisplayRefreshDriver
    private var switched: (display: CGDirectDisplayID, original: DisplayRefreshMode, target: DisplayRefreshMode, name: String)?
    private var configuring = false

    init(driver: (any DisplayRefreshDriver)? = nil) {
        self.driver = driver ?? CoreGraphicsRefreshDriver()
    }

    /// Matches the display `screen` is on. A display switched earlier for another screen goes back first.
    func match(_ screen: NSScreen) {
        guard let id = DisplayCatalog.displayID(of: screen) else { return }
        match(display: id, name: screen.localizedName, isVariable: RefreshCapability.of(screen).isVariable)
    }

    func match(display id: CGDirectDisplayID, name: String, isVariable: Bool) {
        guard !configuring, switched?.display != id, restore() else { return }
        guard !driver.isBuiltIn(id), !driver.isMirrored(id), !isVariable,
            let current = driver.currentMode(id)
        else { return }
        let modes = driver.modes(id)
        guard let index = DisplayRefreshMatch.pick(current: current.traits, from: modes.map(\.traits)) else { return }
        let target = modes[index]
        let change = "\(name) \(DisplayInfo.hzText(current.traits.refreshHz)) Hz -> \(DisplayInfo.hzText(target.traits.refreshHz)) Hz"
        guard apply(target, to: id) else {
            Diagnostics.shared.event("display: could not switch \(change)")
            return
        }
        switched = (id, current, target, name)
        Diagnostics.shared.event("display: switched \(change) for the stream")
    }

    /// Puts the switched display back on the mode it had before.
    @discardableResult
    func restore() -> Bool {
        guard !configuring else { return false }
        guard let switched else { return true }
        // A user mode change or a new mirror set takes precedence over our saved mode.
        guard !driver.isMirrored(switched.display), driver.currentMode(switched.display) == switched.target else {
            self.switched = nil
            Diagnostics.shared.event("display: left \(switched.name) on its changed configuration")
            return true
        }
        guard apply(switched.original, to: switched.display) else {
            Diagnostics.shared.event("display: could not restore \(switched.name)")
            return false
        }
        self.switched = nil
        Diagnostics.shared.event("display: restored \(switched.name) to \(DisplayInfo.hzText(switched.original.traits.refreshHz)) Hz")
        return true
    }

    private func apply(_ mode: DisplayRefreshMode, to display: CGDirectDisplayID) -> Bool {
        // CoreGraphics can notify AppKit synchronously during a configuration change.
        configuring = true
        defer { configuring = false }
        return driver.apply(mode, to: display)
    }
}

@MainActor
private struct CoreGraphicsRefreshDriver: DisplayRefreshDriver {
    func isBuiltIn(_ display: CGDirectDisplayID) -> Bool { CGDisplayIsBuiltin(display) != 0 }
    func isMirrored(_ display: CGDirectDisplayID) -> Bool { CGDisplayIsInMirrorSet(display) != 0 }

    func currentMode(_ display: CGDirectDisplayID) -> DisplayRefreshMode? {
        CGDisplayCopyDisplayMode(display).map(Self.snapshot)
    }

    func modes(_ display: CGDirectDisplayID) -> [DisplayRefreshMode] {
        nativeModes(display).map(Self.snapshot)
    }

    private func nativeModes(_ display: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        return (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode]) ?? []
    }

    /// App-only: the system also reverts it when Framelift quits.
    func apply(_ mode: DisplayRefreshMode, to display: CGDirectDisplayID) -> Bool {
        guard let native = nativeModes(display).first(where: { Self.snapshot($0) == mode }) else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        guard CGConfigureDisplayWithDisplayMode(config, display, native, nil) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        // Completing, even unsuccessfully, ends the configuration: no cancel after it.
        return CGCompleteDisplayConfiguration(config, .forAppOnly) == .success
    }

    private static func snapshot(_ m: CGDisplayMode) -> DisplayRefreshMode {
        DisplayRefreshMode(
            id: m.ioDisplayModeID,
            traits: DisplayModeTraits(
                width: m.width, height: m.height, pixelWidth: m.pixelWidth, pixelHeight: m.pixelHeight,
                refreshHz: m.refreshRate, usable: m.isUsableForDesktopGUI() && m.ioFlags & 0x40 == 0))  // kDisplayModeInterlacedFlag
    }
}
