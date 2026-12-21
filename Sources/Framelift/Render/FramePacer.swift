// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

enum MidState {
    case none
    case pending
    case ready
    case failed
}

enum PacerDecision: Equatable {
    case real(id: UInt64, early: Bool)
    case generated(id: UInt64, index: Int)
    case waitForMid(id: UInt64, index: Int, deadline: Double)
    case hold
}

struct PacerCounters {
    var droppedReal: UInt64 = 0  // real frames never shown (replaced by a newer one)
    var skippedMid: UInt64 = 0
    var repeatedSlots: UInt64 = 0
    var phaseEarlier: UInt64 = 0
    var phaseLater: UInt64 = 0
    var queueDrains: UInt64 = 0
}

final class FramePacer {
    final class Entry {
        let id: UInt64
        let decodedTime: Double
        let anchor: Double
        let generated: Int
        var mid: MidState
        var firstSlot: Double?
        var step: Double = 0
        var realSlot: Double?
        var nextIndex = 0
        var shownCount = 0
        var plannedMid: Double?
        var midShown: Bool { shownCount > 0 }
        var midSkipped: Bool { mid != .none && shownCount == 0 }
        init(id: UInt64, decodedTime: Double, anchor: Double, generated: Int, mid: MidState) {
            self.id = id
            self.decodedTime = decodedTime
            self.anchor = anchor
            self.generated = generated
            self.mid = mid
        }
    }

    var generatesFrames = true
    var nominalInterval: Double = 1.0 / 30
    var commitLead: Double = 0.002

    private(set) var entries: [Entry] = []
    private(set) var refresh: Double = 1.0 / 60
    private(set) var interval: Double = 1.0 / 30
    private static let startupBudget = 0.0165
    private(set) var budget = FramePacer.startupBudget
    private(set) var counters = PacerCounters()
    private var smoothed: Double?
    private var outlierSide = 0
    private var lastDecoded: Double?
    private var lastNewContentSlot: Double?
    private var readySamples = PercentileWindow(capacity: 90)
    private var lastMidSlot: (slot: Double, anchor: Double)?
    private var cadenceRemainder: Double = 0
    private(set) var holdSteps = 1

    private var tickDeltas = PercentileWindow(capacity: 31)
    private var lastTickTarget: Double?

    var earlierAfterPairs = 60
    var earlierBlockAfterLater = 10.0
    private var earlyStreak = 0
    private var lastLaterAnchor: Double?
    private var outcomes: [Bool] = []
    private var recentMisses: Int { outcomes.lazy.filter { $0 }.count }

    static let lagLearnPresents = 60
    static let drainSettlePresents = 20
    static let drainMinGap = 10.0
    private var lagWindow = PercentileWindow(capacity: 240)
    private var lagBaseline: Double?
    private var learnRun: (level: Double, count: Int) = (0, 0)
    private var learnQuietLevel: Double?
    private var backlogStreak = 0
    private var drainPending = false
    private var postDrainLags: [Double]?
    private var lastDrain: (at: Double, lag: Double)?
    private(set) var presentLagging = false
    private(set) var drainLag: (lag: Double, usual: Double) = (0, 0)
    private var backlogStep: Double { refresh * 0.9 * Double(holdSteps) }

    func imageSteps(generated n: Int) -> Int { max(1, Int((interval / Double(n + 1) / refresh).rounded())) }

    func reset(keepingBudget: Bool = false) {
        entries.removeAll()
        smoothed = nil
        lastDecoded = nil
        outlierSide = 0
        lastNewContentSlot = nil
        lastMidSlot = nil
        cadenceRemainder = 0
        interval = nominalInterval
        earlyStreak = 0
        lastLaterAnchor = nil
        outcomes.removeAll()
        holdSteps = 1
        if !keepingBudget {
            readySamples = PercentileWindow(capacity: readySamples.capacity)
            budget = Self.startupBudget
        }
        resetPresentLag()
    }

    @discardableResult
    func frameArrived(id: UInt64, decodedTime t: Double, generated: Int) -> Double {
        if let last = lastDecoded {
            let d = t - last
            if d > nominalInterval * 0.5 && d < nominalInterval * 1.5 {
                interval += (d - interval) * 0.02
            }
        } else {
            interval = nominalInterval
        }
        lastDecoded = t
        let anchor = smooth(t)
        // Never keep more than one real frame queued behind the newest one, except one whose
        // generated frame is already on screen (evicting it would cut the pair short).
        while entries.count >= 3 || (entries.count == 2 && !entries[0].midShown) {
            noteDropped(entries.removeFirst())
        }
        let n = generatesFrames ? max(0, generated) : 0
        entries.append(Entry(id: id, decodedTime: t, anchor: anchor, generated: n, mid: n > 0 ? .pending : .none))
        return anchor
    }

    private func smooth(_ t: Double) -> Double {
        guard let prev = smoothed, t - prev < interval * 2.5, t > prev else {
            smoothed = t; outlierSide = 0
            return t
        }
        let predicted = prev + interval
        let err = t - predicted
        let tolerance = max(0.004, interval * 0.12)
        let anchor: Double
        if abs(err) <= tolerance {
            anchor = predicted + err * 0.1
            outlierSide = 0
        } else {
            let side = err > 0 ? 1 : -1
            if outlierSide == side {
                anchor = t
                outlierSide = 0
            } else {
                anchor = predicted
                outlierSide = side
            }
        }
        smoothed = anchor
        return anchor
    }

    func anchor(of id: UInt64) -> Double? { entries.first { $0.id == id }?.anchor }

    func noteReadyOffset(_ offset: Double) {
        // Not while backed up: the render thread is blocked in nextDrawable, delaying completions.
        guard offset > 0, offset < interval * 2, !presentLagging else { return }
        readySamples.add(offset)
        guard readySamples.count >= 5 else { return }
        let target = readySamples.percentile(0.95) + 0.0005
        if abs(target - budget) > 0.001 {
            budget = min(target, interval)
        }
    }

    func midFinished(id: UInt64, ok: Bool) {
        guard let e = entries.first(where: { $0.id == id }), e.mid == .pending else { return }
        e.mid = ok ? .ready : .failed
    }

    func noteFallback() { counters.skippedMid += 1 }

    func notePresented(target: Double, presented: Double) {
        guard presented > 0 else { return }
        let lag = presented - target
        guard lag > -refresh, lag < 0.25 else { return }
        guard let baseline = lagBaseline else { return learnPresentLag(lag) }
        postDrainLags?.append(lag)
        if let post = postDrainLags {
            if post.count >= Self.drainSettlePresents {
                lagWindow = PercentileWindow(capacity: lagWindow.capacity)
                for v in post { lagWindow.add(v) }
                lagBaseline = lagWindow.percentile(0.5)
                postDrainLags = nil
                backlogStreak = 0
            }
            presentLagging = false
            return
        }
        presentLagging = lag >= baseline + backlogStep
        if presentLagging {
            // Kept out of the usual lag: a backlog must not become the norm without a drain.
            backlogStreak += 1
        } else {
            backlogStreak = 0
            lagWindow.add(lag)
            lagBaseline = lagWindow.percentile(0.5)
        }
        let allowed = lastDrain.map { target - $0.at >= Self.drainMinGap || lag >= $0.lag + backlogStep } ?? true
        if backlogStreak >= 10 && !drainPending && allowed {
            drainPending = true
            drainLag = (lag, baseline)
            lastDrain = (target, lag)
            backlogStreak = 0
        }
    }

    private func learnPresentLag(_ lag: Double) {
        presentLagging = false
        lagWindow.add(lag)
        if abs(lag - learnRun.level) < refresh * 0.5 && learnRun.count > 0 {
            learnRun.count += 1
        } else {
            learnRun = (lag, 1)
        }
        if learnRun.count >= 10 { learnQuietLevel = min(learnQuietLevel ?? learnRun.level, learnRun.level) }
        guard lagWindow.count >= Self.lagLearnPresents else { return }
        let median = lagWindow.percentile(0.5)
        if let quiet = learnQuietLevel, median >= quiet + backlogStep {
            lagWindow = PercentileWindow(capacity: lagWindow.capacity)
            lagWindow.add(quiet)
            lagBaseline = quiet
        } else {
            lagBaseline = median
        }
    }

    func resetPresentLag() {
        lagWindow = PercentileWindow(capacity: lagWindow.capacity)
        lagBaseline = nil
        learnRun = (0, 0)
        learnQuietLevel = nil
        backlogStreak = 0
        drainPending = false
        postDrainLags = nil
        lastDrain = nil
        presentLagging = false
        tickDeltas = PercentileWindow(capacity: tickDeltas.capacity)
        lastTickTarget = nil
    }

    private func updateRefresh(target: Double, reported r: Double, recheck: Bool) {
        guard r > 0.002 && r < 0.05 else { return }
        if !recheck {
            if let last = lastTickTarget {
                let d = target - last
                if d > r * 0.5 && d < r * 4.5 { tickDeltas.add(d) }
            }
            lastTickTarget = target
        }
        var period = r
        if tickDeltas.count >= 8 {
            let m = tickDeltas.percentile(0.5)
            let n = (m / r).rounded()
            if n >= 2 && abs(m - n * r) < r * 0.25 { period = n * r }
        }
        refresh = period
    }

    func tick(target: Double, refresh r: Double, deadline: Double? = nil, recheck: Bool = false) -> PacerDecision {
        updateRefresh(target: target, reported: r, recheck: recheck)
        let commitBy = deadline ?? (target - commitLead)
        let shift = target - commitBy
        let eps = refresh * 0.25

        for e in entries where e.realSlot == nil {
            if generatesFrames && e.mid != .none {
                let slot = e.plannedMid ?? planSmoothSlot(e, natural: e.anchor + budget + shift, target: target, eps: eps)
                e.plannedMid = slot
                if target + eps >= slot {
                    // The planned slot even if this tick is late: a delayed callback must not re-phase.
                    let steps = imageSteps(generated: e.generated)
                    e.firstSlot = slot
                    e.step = Double(steps) * refresh
                    e.realSlot = slot + Double(e.generated) * e.step
                    holdSteps = steps
                }
            } else if commitBy + eps >= e.decodedTime {
                e.realSlot = target
            }
        }

        if let idx = entries.lastIndex(where: { ($0.realSlot ?? .infinity) <= target + eps }) {
            let e = entries[idx]
            for old in entries[..<idx] { noteDropped(old) }
            if e.midSkipped { counters.skippedMid += 1 }
            entries.removeFirst(idx + 1)
            lastNewContentSlot = target
            return .real(id: e.id, early: false)
        }

        if let e = entries.first, let first = e.firstSlot, e.nextIndex < e.generated,
            first + Double(e.nextIndex) * e.step <= target + eps
        {
            let due = min(e.generated - 1, Int(((target + eps - first) / e.step).rounded(.down)))
            e.nextIndex = max(e.nextIndex, due)
            if drainPending {
                drainPending = false
                postDrainLags = []
                e.nextIndex += 1
                counters.queueDrains += 1
                return .hold
            }
            switch e.mid {
            case .ready:
                return showReady(e, target: target)
            case .pending:
                return .waitForMid(id: e.id, index: e.nextIndex, deadline: commitBy)
            case .failed, .none:
                return showEarly(e, target: target)
            }
        }

        if !recheck, let last = lastNewContentSlot {
            let gap = target - last
            let expected = generatesFrames ? Double(holdSteps) * refresh : max(refresh, (interval / refresh).rounded() * refresh)
            if gap > expected + refresh * 0.5, gap < interval * 2.5 {
                counters.repeatedSlots += 1
                lastNewContentSlot = last + refresh
            }
        }
        return .hold
    }

    func resolveWait(id: UInt64, target: Double) -> PacerDecision {
        guard let e = entries.first, e.id == id else { return .hold }
        if e.mid == .ready { return showReady(e, target: target) }
        return showEarly(e, target: target)
    }

    func expireWait(id: UInt64, target: Double) -> PacerDecision {
        guard let e = entries.first, e.id == id else { return .hold }
        if e.shownCount == 0 { noteDeadline(missed: true) }
        if e.mid == .ready { return showGenerated(e, target: target) }
        return showEarly(e, target: target)
    }

    private func planSmoothSlot(_ e: Entry, natural: Double, target: Double, eps: Double) -> Double {
        let r = refresh
        func firstFeasible(grace: Double = 0.0005) -> Double { target + max(0, ((natural - grace - target) / r).rounded(.up)) * r }
        guard let last = lastMidSlot, e.anchor > last.anchor, e.anchor - last.anchor < interval * 2.5 else {
            let slot = firstFeasible(grace: eps)
            lastMidSlot = (slot, e.anchor)
            cadenceRemainder = 0
            earlyStreak = 0
            outcomes.removeAll()
            return slot
        }
        let ratio = interval / r
        let fractionalCadence = abs(ratio - ratio.rounded()) > 0.08
        if !fractionalCadence { cadenceRemainder = 0 }
        let distance = (e.anchor - last.anchor) / r + cadenceRemainder
        let steps = max(1, distance.rounded())
        cadenceRemainder = fractionalCadence ? distance - steps : 0
        let expected = last.slot + steps * r
        let slack = expected - natural
        let tail = max(0, readySamples.percentile(0.99) + 0.001 - budget)
        let blocked = lastLaterAnchor.map { e.anchor - $0 < earlierBlockAfterLater } ?? false
        let wide = slack >= 2 * r + 0.001
        var slot = expected
        if slack < -eps || (slack < 0 && recentMisses >= 2 && !presentLagging) {
            slot = max(expected + r, firstFeasible())
            counters.phaseLater += 1
            if slack >= -eps && readySamples.count >= readySamples.capacity { lastLaterAnchor = e.anchor }
            outcomes.removeAll()
            earlyStreak = 0
        } else if wide || (slack >= r + 0.001 + tail && !blocked) {
            earlyStreak += 1
            if earlyStreak >= (wide ? 15 : earlierAfterPairs) {
                slot = expected - r
                counters.phaseEarlier += 1
                earlyStreak = 0
            }
        } else {
            earlyStreak = 0
        }
        lastMidSlot = (slot, e.anchor)
        return slot
    }

    private func noteDeadline(missed: Bool) {
        outcomes.append(missed)
        if outcomes.count > 8 { outcomes.removeFirst() }
    }

    private func noteDropped(_ e: Entry) {
        counters.droppedReal += 1
        if e.midSkipped { counters.skippedMid += 1 }
    }

    private func showReady(_ e: Entry, target: Double) -> PacerDecision {
        if e.shownCount == 0 { noteDeadline(missed: false) }
        return showGenerated(e, target: target)
    }

    private func showGenerated(_ e: Entry, target: Double) -> PacerDecision {
        let index = min(e.nextIndex, e.generated - 1)
        e.nextIndex = index + 1
        e.shownCount += 1
        lastNewContentSlot = target
        return .generated(id: e.id, index: index)
    }

    private func showEarly(_ e: Entry, target: Double) -> PacerDecision {
        if e.shownCount == 0 { counters.skippedMid += 1 }
        entries.removeFirst()
        lastNewContentSlot = target
        return .real(id: e.id, early: true)
    }
}
