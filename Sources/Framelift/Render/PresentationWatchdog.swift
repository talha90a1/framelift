// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

struct PresentationWatchdog {
    static let stallAfter = 0.25

    enum Transition: Equatable {
        case stalled(committed: Int, for: Double)
        case paused
        case resumed(reason: String)
    }

    enum State: Equatable { case live, stalled, paused }

    private(set) var state = State.live
    private var lastGlass: Double?
    private var committedSinceGlass = 0
    private var lastFrame: Double?
    private var lastTick: Double?
    private var visible = true
    private var stalledAt = 0.0

    mutating func noteFrame(at now: Double) { lastFrame = now }

    mutating func noteCommitted(at now: Double) {
        committedSinceGlass += 1
        if lastGlass == nil { lastGlass = now }
    }

    mutating func noteGlass(at now: Double) -> Transition? {
        lastGlass = now
        committedSinceGlass = 0
        guard state == .stalled else { return nil }
        state = .live
        return .resumed(reason: String(format: "presents reach the glass again after %.0f ms", (now - stalledAt) * 1000))
    }

    mutating func noteVisible(_ isVisible: Bool, at now: Double) -> Transition? {
        guard isVisible != visible else { return nil }
        visible = isVisible
        if !isVisible {
            state = .paused
            return .paused
        }
        let was = state
        state = .live
        lastGlass = now
        committedSinceGlass = 0
        return was == .paused ? .resumed(reason: "window visible") : nil
    }

    mutating func noteTick(at now: Double) -> Transition? {
        defer { lastTick = now }
        guard let last = lastTick, now - last > Self.stallAfter else { return nil }
        let gap = now - last
        lastGlass = now
        committedSinceGlass = 0
        guard visible else { return nil }
        state = .live
        return .resumed(reason: String(format: "display link resumed after %.0f ms", gap * 1000))
    }

    mutating func check(now: Double) -> Transition? {
        guard state == .live, visible, let glass = lastGlass, committedSinceGlass > 0,
              let frame = lastFrame, now - frame < Self.stallAfter * 2,
              now - glass > Self.stallAfter else { return nil }
        state = .stalled
        stalledAt = now
        return .stalled(committed: committedSinceGlass, for: now - glass)
    }
}
