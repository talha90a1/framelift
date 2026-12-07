// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import CoreGraphics
import Testing
@testable import Framelift

struct DisplayRefreshMatchTests {
    private func mode(_ hz: Double, _ width: Int = 2560, _ height: Int = 1440, scale: Int = 1, usable: Bool = true) -> DisplayModeTraits {
        DisplayModeTraits(width: width, height: height, pixelWidth: width * scale, pixelHeight: height * scale, refreshHz: hz, usable: usable)
    }

    private func picked(_ current: DisplayModeTraits, _ modes: [DisplayModeTraits]) -> Double? {
        DisplayRefreshMatch.pick(current: current, from: modes).map { modes[$0].refreshHz }
    }

    @Test func multiplesOf60() {
        for hz in [60.0, 59.94, 120, 119.88, 180, 240] { #expect(DisplayRefreshMatch.isMultipleOf60(hz), "\(hz)") }
        for hz in [0.0, 30, 50, 75, 100, 144, 165] { #expect(!DisplayRefreshMatch.isMultipleOf60(hz), "\(hz)") }
    }

    @Test func fastestMultipleBelowTheCurrentRate() {
        let modes = [mode(60), mode(100), mode(119.88), mode(120), mode(144)]
        #expect(picked(mode(144), modes) == 120)
        #expect(picked(mode(165), modes + [mode(165)]) == 120)
        #expect(picked(mode(75), [mode(60), mode(75)]) == 60)
        #expect(picked(mode(200), [mode(120), mode(180), mode(200)]) == 180)
    }

    @Test func slowerPanelsGoUpToTheNextMultiple() {
        #expect(picked(mode(50, 1920, 1080), [mode(50, 1920, 1080), mode(60, 1920, 1080), mode(120, 1920, 1080)]) == 60)
    }

    @Test func multiplesOf60AndUnknownRatesStay() {
        let modes = [mode(60), mode(120), mode(144)]
        for hz in [60.0, 59.94, 120, 240, 0, .nan, .infinity] { #expect(picked(mode(hz), modes) == nil, "\(hz)") }
    }

    @Test func onlyUsableModesAtTheSameResolution() {
        let current = mode(144, scale: 2)
        // Other point size, other pixel size (not HiDPI), interlaced or not for the desktop: none qualify.
        let others = [mode(120, 1920, 1080, scale: 2), mode(120), mode(120, scale: 2, usable: false)]
        #expect(picked(current, others) == nil)
        #expect(picked(current, others + [mode(60, scale: 2)]) == 60)
    }

    @MainActor @Test func skipsBuiltInMirroredAndVariableDisplays() {
        for kind in 0..<3 {
            let driver = Driver()
            driver.builtIn = kind == 0
            driver.mirrored = kind == 1
            let matcher = DisplayRefreshMatcher(driver: driver)
            matcher.match(display: 1, name: "Screen", isVariable: kind == 2)
            #expect(driver.applied.isEmpty)
            #expect(matcher.restore())
            #expect(driver.applied.isEmpty)
        }
    }

    @MainActor @Test func restoresEachDisplayBeforeMatchingTheNext() {
        let driver = Driver()
        let matcher = DisplayRefreshMatcher(driver: driver)
        matcher.match(display: 1, name: "First", isVariable: false)
        matcher.match(display: 1, name: "First", isVariable: false)
        #expect(driver.applied.count == 1)
        #expect(driver.current[1] == driver.matched)
        matcher.match(display: 2, name: "Second", isVariable: false)
        #expect(driver.applied.map(\.display) == [1, 1, 2])
        #expect(driver.current[1] == driver.original)
        #expect(matcher.restore())
        #expect(driver.current[2] == driver.original)
        #expect(matcher.restore())
        #expect(driver.applied.count == 4)
    }

    @MainActor @Test func failedSwitchDoesNotOwnTheDisplay() {
        let driver = Driver()
        driver.failApply = true
        let matcher = DisplayRefreshMatcher(driver: driver)
        matcher.match(display: 1, name: "Screen", isVariable: false)
        driver.failApply = false
        #expect(matcher.restore())
        #expect(driver.applied.count == 1)
        matcher.match(display: 1, name: "Screen", isVariable: false)
        #expect(driver.current[1] == driver.matched)
        #expect(matcher.restore())
    }

    @MainActor @Test func failedRestoreCanRetryAndBlocksAnotherSwitch() {
        let driver = Driver()
        let matcher = DisplayRefreshMatcher(driver: driver)
        matcher.match(display: 1, name: "First", isVariable: false)
        driver.failApply = true
        #expect(!matcher.restore())
        matcher.match(display: 2, name: "Second", isVariable: false)
        #expect(driver.current[2] == driver.original)
        driver.failApply = false
        #expect(matcher.restore())
        #expect(driver.current[1] == driver.original)
    }

    @MainActor @Test func respectsUserChangesAndNewMirrorSets() {
        for mirrored in [false, true] {
            let driver = Driver()
            let matcher = DisplayRefreshMatcher(driver: driver)
            matcher.match(display: 1, name: "Screen", isVariable: false)
            if mirrored {
                driver.mirrored = true
            } else {
                driver.current[1] = driver.original
            }
            #expect(matcher.restore())
            #expect(driver.applied.count == 1)
        }
    }

    @MainActor @Test func unknownDisplaysAndUnavailableModesStayUnchanged() {
        let driver = Driver()
        let matcher = DisplayRefreshMatcher(driver: driver)
        matcher.match(display: 99, name: "Disconnected", isVariable: false)
        driver.available = []
        matcher.match(display: 1, name: "No matching mode", isVariable: false)
        #expect(driver.applied.isEmpty)
    }

    @MainActor @Test func configurationNotificationsDoNotReenterModeChanges() {
        let driver = Driver()
        let matcher = DisplayRefreshMatcher(driver: driver)
        driver.onApply = {
            matcher.match(display: 2, name: "Notification", isVariable: false)
            #expect(!matcher.restore())
        }
        matcher.match(display: 1, name: "Screen", isVariable: false)
        #expect(driver.applied.count == 1)
        #expect(driver.current[2] == driver.original)
        #expect(matcher.restore())
        #expect(driver.applied.count == 2)
        driver.onApply = nil
    }

    @MainActor private final class Driver: DisplayRefreshDriver {
        let original = DisplayRefreshMode(
            id: 1,
            traits: DisplayModeTraits(
                width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshHz: 144, usable: true))
        let matched = DisplayRefreshMode(
            id: 2,
            traits: DisplayModeTraits(
                width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refreshHz: 120, usable: true))
        var current: [CGDirectDisplayID: DisplayRefreshMode]
        var available: [DisplayRefreshMode]
        var applied: [(display: CGDirectDisplayID, mode: DisplayRefreshMode)] = []
        var builtIn = false
        var mirrored = false
        var failApply = false
        var onApply: (() -> Void)?

        init() {
            current = [1: original, 2: original]
            available = [original, matched]
        }

        func isBuiltIn(_ display: CGDirectDisplayID) -> Bool { builtIn }
        func isMirrored(_ display: CGDirectDisplayID) -> Bool { mirrored }
        func currentMode(_ display: CGDirectDisplayID) -> DisplayRefreshMode? { current[display] }
        func modes(_ display: CGDirectDisplayID) -> [DisplayRefreshMode] { available }
        func apply(_ mode: DisplayRefreshMode, to display: CGDirectDisplayID) -> Bool {
            applied.append((display, mode))
            onApply?()
            guard !failApply else { return false }
            current[display] = mode
            return true
        }
    }
}
