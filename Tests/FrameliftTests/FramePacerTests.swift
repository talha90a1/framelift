// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Framelift

private struct PacerRun {
    var a2p: [(t: Double, ms: Double)] = []
    var realIntervals: [Int] = []
    var counters = PacerCounters()
    var rescues = 0
    var earlierSteps: [Double] = []
    var laterSteps: [Double] = []
    var drains: [Double] = []
    var holds: [Int] = []
    var generatedPerPair: [Int] = []

    var holdCounts: [Int: Int] { Dictionary(grouping: holds) { $0 }.mapValues(\.count) }

    func flaps(within window: Double = 10) -> Int {
        laterSteps.filter { l in earlierSteps.contains { l > $0 && l - $0 < window } }.count
    }

    func mean(_ from: Double, _ to: Double) -> Double {
        let v = a2p.filter { $0.t >= from && $0.t < to }.map(\.ms)
        return v.reduce(0, +) / Double(max(1, v.count))
    }

    var slope: Double {
        let n = Double(a2p.count)
        let mt = a2p.map(\.t).reduce(0, +) / n, ma = a2p.map(\.ms).reduce(0, +) / n
        let cov = a2p.reduce(0) { $0 + ($1.t - mt) * ($1.ms - ma) }
        let varT = a2p.reduce(0) { $0 + ($1.t - mt) * ($1.t - mt) }
        return cov / varT
    }
}

private func simulatePacer(
    fps: Double, hz: Double = 60, seconds: Double, generated: Int = 1, tickEvery: Int = 1,
    interpMs: (Double) -> Double, stallAt: Double? = nil, lagStepAt: Double? = nil,
    tvLag: Bool = false, onTimePresents: Int = 0, seed: UInt64 = 7,
    gridPhase: Double = 0.0037, sourceInterval: ((Double) -> Double)? = nil
) -> PacerRun {
    var rng = seed
    func uniform() -> Double { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return Double(rng >> 11) / Double(1 << 53) }
    func gauss() -> Double { let u = max(1e-12, uniform()), v = uniform(); return (-2 * log(u)).squareRoot() * cos(2 * .pi * v) }

    struct Frame { var id: UInt64; var arrival: Double; var decoded: Double; var midDone: Double; var anchor = 0.0 }
    var frames: [Frame] = []
    var t = 0.1
    while t < seconds + 0.2 {
        let arrival = t + gauss() * 0.0015
        let decoded = arrival + 0.0025
        let interp = max(0.003, (interpMs(t) + gauss()) / 1000)
        frames.append(Frame(id: UInt64(frames.count + 1), arrival: arrival, decoded: decoded, midDone: decoded + interp))
        t += sourceInterval?(t) ?? (1 / fps)
    }

    let pacer = FramePacer()
    pacer.nominalInterval = 1 / fps.rounded()
    pacer.reset()
    let r = 1 / hz * Double(tickEvery), lead = pacer.commitLead, grid0 = gridPhase
    var run = PacerRun()
    var next = 0
    var pending: [Frame] = []
    var held: Double?
    var committed = false
    var backlog = 0, stalled = false
    var inFlight: [(glass: Double, target: Double)] = []
    var lastRealGlass: Double?
    var previousEmpty = false, presents = 0
    var lastImageGlass: Double?
    var generatedSinceReal = 0
    func noteImage(_ glass: Double) {
        if glass > 1, let l = lastImageGlass { run.holds.append(Int(((glass - l) * hz).rounded())) }
        lastImageGlass = glass
    }
    func glassTime(_ target: Double) -> Double {
        presents += 1
        let tv = tvLag && !previousEmpty && presents > onTimePresents ? r : 0.0003 * (tvLag ? 1 : 0)
        return target + Double(backlog) * r + (lagStepAt.map { target >= $0 ? r : 0 } ?? 0) + tv
    }

    func record(_ d: PacerDecision, _ target: Double) {
        switch d {
        case let .real(id, _):
            if let s = stallAt, !stalled, target >= s { backlog += 1; stalled = true }
            let glass = glassTime(target)
            committed = true
            inFlight.append((glass, target))
            if glass > 1, let f = frames.first(where: { $0.id == id }) {
                run.a2p.append((glass, (glass - f.arrival) * 1000))
                if let l = lastRealGlass { run.realIntervals.append(Int(((glass - l) * hz).rounded())) }
            }
            lastRealGlass = glass
            noteImage(glass)
            if glass > 1 { run.generatedPerPair.append(generatedSinceReal) }
            generatedSinceReal = 0
        case .generated:
            committed = true
            let glass = glassTime(target)
            inFlight.append((glass, target))
            noteImage(glass)
            generatedSinceReal += 1
        case .hold:
            held = target
        case .waitForMid:
            break
        }
    }

    func decide(_ d: PacerDecision, _ target: Double) {
        guard case let .waitForMid(id, _, deadline) = d else { return record(d, target) }
        let done = pending.first { $0.id == id }?.midDone ?? -1
        if done < 0 {
            record(pacer.resolveWait(id: id, target: target), target)
        } else if done <= deadline {
            deliver(upTo: done, latch: nil)
            record(pacer.resolveWait(id: id, target: target), target)
        } else {
            deliver(upTo: deadline, latch: nil)
            if pending.contains(where: { $0.id == id }) { run.rescues += 1; pacer.midFinished(id: id, ok: true) }
            record(pacer.expireWait(id: id, target: target), target)
        }
    }

    func deliver(upTo time: Double, latch: Double?) {
        while true {
            let nextArrival = next < frames.count ? frames[next].decoded : .infinity
            let nextMid = pending.map(\.midDone).min() ?? .infinity
            let at = min(nextArrival, nextMid)
            if at > time { return }
            if nextArrival <= nextMid {
                var f = frames[next]; next += 1
                f.anchor = pacer.frameArrived(id: f.id, decodedTime: f.decoded, generated: f.id > 1 ? generated : 0)
                if f.id > 1 { pending.append(f) }
            } else {
                let f = pending.remove(at: pending.firstIndex { $0.midDone == nextMid }!)
                pacer.noteReadyOffset(f.midDone - f.anchor)
                pacer.midFinished(id: f.id, ok: true)
            }
            if let lt = latch, held != nil, at < lt - lead {
                held = nil
                decide(pacer.tick(target: lt, refresh: 1 / hz, recheck: true), lt)
            }
        }
    }

    var n = 0
    while grid0 + Double(n) * r < seconds {
        let target = grid0 + Double(n) * r
        held = nil
        committed = false
        while let f = inFlight.first, f.glass <= target - r {
            inFlight.removeFirst()
            pacer.notePresented(target: f.target, presented: f.glass)
        }
        deliver(upTo: target - r, latch: nil)
        let seen = pacer.counters
        decide(pacer.tick(target: target, refresh: 1 / hz), target)
        deliver(upTo: target - lead, latch: target)
        if !committed && backlog > 0 { backlog -= 1 }
        previousEmpty = !committed
        let c = pacer.counters
        if c.phaseEarlier > seen.phaseEarlier { run.earlierSteps.append(target) }
        if c.phaseLater > seen.phaseLater { run.laterSteps.append(target) }
        if c.queueDrains > seen.queueDrains { run.drains.append(target) }
        n += 1
    }
    run.counters = pacer.counters
    return run
}

struct FramePacerTests {
    @Test(arguments: [60.0, 120, 144, 180])
    func followsDisplayAcrossPhaseBoundaries(hz: Double) {
        for phase in [0.01, 0.24, 0.49, 0.74, 0.99] {
            let run = simulatePacer(fps: 30, hz: hz, seconds: 21, interpMs: { _ in 10 }, gridPhase: phase / hz)
            #expect(run.counters.droppedReal == 0, "\(hz) Hz phase \(phase): real drops")
            #expect(abs(run.slope) < 0.3, "\(hz) Hz phase \(phase): latency grows \(run.slope) ms/s")
            let lower = Int((hz / 60).rounded(.down)), upper = Int((hz / 60).rounded(.up))
            #expect(run.holds.filter { $0 < lower || $0 > upper }.count <= 4, "\(hz) Hz: \(run.holdCounts)")
        }
    }
    @Test func sourceHitchesDoNotLeavePersistentLatency() {
        let run = simulatePacer(
            fps: 30, hz: 120, seconds: 41, interpMs: { _ in 10 },
            sourceInterval: { t in
                t >= 10 && t < 10.02 ? 0.05 : 1 / 30
            })
        #expect(run.mean(25, 40) <= run.mean(3, 9) + 2)
        #expect(run.counters.droppedReal == 0)
    }
    @Test func failedMidpointReleasesPendingPresentation() throws {
        let pacer = FramePacer()
        pacer.generatesFrames = true
        pacer.frameArrived(id: 1, decodedTime: 1, generated: 1)
        let period = 1.0 / 60
        let target = try #require(
            (0..<8).map { 1 + Double($0) * period }.first { target in
                if case .waitForMid(id: 1, index: 0, deadline: _) = pacer.tick(target: target, refresh: period, deadline: target) {
                    return true
                }
                return false
            })
        pacer.midFinished(id: 1, ok: false)
        guard case .real(id: 1, early: true) = pacer.resolveWait(id: 1, target: target) else {
            Issue.record("Failed interpolation must release the real frame immediately")
            return
        }
        #expect(pacer.entries.isEmpty)
    }

    @Test func resetsInterpolationBudgetOnlyWhenRequested() {
        let pacer = FramePacer()
        let startup = pacer.budget
        for _ in 0..<10 { pacer.noteReadyOffset(0.03) }
        let learned = pacer.budget
        #expect(learned > startup)

        pacer.reset(keepingBudget: true)
        #expect(pacer.budget == learned)

        pacer.reset()
        pacer.noteReadyOffset(0.012)
        #expect(pacer.budget == startup)
    }

    @Test func smoothHasNoLatencyGrowthAt2997On60() {
        let run = simulatePacer(fps: 29.97, seconds: 61, interpMs: { _ in 12.4 })
        #expect(run.a2p.count > 1700)
        #expect(abs(run.slope) < 0.1, "a2p trend \(run.slope) ms/s")
        let firstHalf = run.a2p.filter { $0.t < 31 }.map(\.ms).max()!
        let secondHalf = run.a2p.filter { $0.t >= 31 }.map(\.ms).max()!
        #expect(secondHalf <= firstHalf + 2, "max a2p \(firstHalf) -> \(secondHalf) ms")
        let sorted = run.a2p.map(\.ms).sorted()
        let spread = sorted[sorted.count * 99 / 100] - sorted[sorted.count / 100]
        #expect(spread < 1000.0 / 60 + 6, "a2p p1..p99 spread \(spread) ms")
        #expect(run.realIntervals.allSatisfy { $0 == 2 || $0 == 3 })
        #expect(run.realIntervals.filter { $0 == 3 }.count <= 5)
        #expect(run.counters.phaseEarlier == 0)
    }

    @Test func smoothHoldsEvenCadenceAt30On60() {
        let run = simulatePacer(fps: 30, seconds: 31, interpMs: { _ in 10 })
        #expect(run.realIntervals.allSatisfy { $0 == 2 })
        #expect(run.rescues == 0)
        #expect(run.counters.phaseLater == 0)
    }

    @Test func smoothReturnsToMinimumPhaseAfterSlowdown() {
        let run = simulatePacer(fps: 30, seconds: 61, interpMs: { $0 >= 20 && $0 < 20.5 ? 30 : 10 })
        let before = run.mean(5, 19), after = run.mean(40, 61)
        #expect(after <= before + 1, "a2p \(before) ms before the slowdown, \(after) ms after")
        #expect(run.counters.phaseLater >= 1)
        #expect(run.counters.phaseEarlier >= 1)
        #expect(run.realIntervals.filter { $0 != 2 }.count <= 4)
    }

    @Test func drainsPresentBacklog() {
        let run = simulatePacer(fps: 30, seconds: 41, interpMs: { _ in 10 }, stallAt: 20)
        let before = run.mean(5, 19.5), after = run.mean(22, 41)
        #expect(run.counters.queueDrains == 1)
        #expect(after <= before + 1, "a2p \(before) ms before the stall, \(after) ms after")
    }

    @Test func drainsOnceForPersistentLag() {
        let run = simulatePacer(fps: 30, seconds: 41, interpMs: { _ in 10 }, lagStepAt: 20)
        #expect(run.counters.queueDrains == 1)
        #expect(run.realIntervals.filter { $0 != 2 }.count <= 2)
    }

    @Test(arguments: [0, 5])
    func noDrainsWhenLagStaysOneRefresh(onTime: Int) {
        let run = simulatePacer(fps: 29.97, seconds: 61, interpMs: { _ in 12 }, tvLag: true, onTimePresents: onTime)
        #expect(run.counters.queueDrains == 0, "drains at \(run.drains)")
        #expect(run.realIntervals.filter { $0 == 1 }.isEmpty)
    }

    @Test func drainsRealBacklogOnOneRefreshDisplay() {
        let run = simulatePacer(fps: 30, seconds: 41, interpMs: { _ in 10 }, stallAt: 20, tvLag: true)
        let before = run.mean(5, 19.5), after = run.mean(22, 41)
        #expect(run.counters.queueDrains == 1)
        #expect(after <= before + 1, "a2p \(before) ms before the stall, \(after) ms after")
    }

    @Test func drainsStallDuringLearning() {
        let run = simulatePacer(fps: 30, seconds: 21, interpMs: { _ in 10 }, stallAt: 0.8)
        #expect(run.counters.queueDrains == 1)
        let clean = simulatePacer(fps: 30, seconds: 21, interpMs: { _ in 10 })
        #expect(run.mean(5, 21) <= clean.mean(5, 21) + 1, "a2p \(run.mean(5, 21)) ms vs \(clean.mean(5, 21)) ms without the stall")
    }

    @Test(arguments: [30.0, 29.97])
    func noPhaseFlappingWithInterpTailNearRefresh(fps: Double) {
        let tail: (Double) -> Double = { t in Int((t * fps).rounded()) % 31 == 0 ? 16.6 : 12 }
        let run = simulatePacer(fps: fps, seconds: 91, interpMs: tail, tvLag: true)
        #expect(run.flaps() == 0, "earlier at \(run.earlierSteps), later at \(run.laterSteps)")
        #expect(run.counters.queueDrains == 0)
        #expect(Double(run.realIntervals.filter { $0 == 2 }.count) >= Double(run.realIntervals.count) * 0.99)
    }

    @Test func evenTwoRefreshCadenceAt60On120() {
        let run = simulatePacer(fps: 30, hz: 120, seconds: 31, interpMs: { _ in 12 })
        #expect(run.holds.count > 1700)
        #expect(run.holds.allSatisfy { $0 == 2 }, "holds \(run.holdCounts)")
        #expect(run.realIntervals.allSatisfy { $0 == 4 })
        #expect(run.generatedPerPair.allSatisfy { $0 == 1 })
        #expect(run.counters.queueDrains == 0)
        #expect(run.counters.droppedReal == 0)
        #expect(run.counters.phaseLater == 0)
    }

    @Test(arguments: [12.0, 14, 18])
    func gridOf120IsNoLaterThan60(interpMs: Double) {
        var at60 = 0.0, at120 = 0.0
        for seed in UInt64(1)...4 {
            at60 += simulatePacer(fps: 30, hz: 60, seconds: 21, interpMs: { _ in interpMs }, seed: seed).mean(5, 21) / 4
            at120 += simulatePacer(fps: 30, hz: 120, seconds: 21, interpMs: { _ in interpMs }, seed: seed).mean(5, 21) / 4
        }
        #expect(at120 <= at60 + 0.5, "a2p \(at60) ms at 60 Hz, \(at120) ms at 120 Hz")
        if interpMs == 14 { #expect(at120 <= at60 - 6, "a2p \(at60) ms at 60 Hz, \(at120) ms at 120 Hz") }
    }

    @Test func fourImageCadenceAt120On120() {
        let run = simulatePacer(fps: 30, hz: 120, seconds: 31, generated: 3, interpMs: { _ in 14 })
        #expect(run.holds.count > 3400)
        #expect(run.holds.allSatisfy { $0 == 1 }, "holds \(run.holdCounts)")
        #expect(run.realIntervals.allSatisfy { $0 == 4 })
        #expect(run.generatedPerPair.allSatisfy { $0 == 3 })
        #expect(run.counters.queueDrains == 0)
        #expect(run.counters.droppedReal == 0)
    }

    @Test(arguments: [1, 3])
    func noDrainsAtStableOneRefreshLagOn120(generated: Int) {
        let steady = simulatePacer(fps: 29.97, hz: 120, seconds: 61, generated: generated, interpMs: { _ in 12 }, lagStepAt: 0)
        #expect(steady.counters.queueDrains == 0, "drains at \(steady.drains)")
        let tv = simulatePacer(fps: 29.97, hz: 120, seconds: 61, generated: generated, interpMs: { _ in 12 }, tvLag: true, onTimePresents: 5)
        #expect(tv.counters.queueDrains == 0, "drains at \(tv.drains)")
        #expect(tv.counters.droppedReal == 0)
    }

    @Test func noDrainForOneRefreshLagStepAt60On120() {
        let run = simulatePacer(fps: 30, hz: 120, seconds: 41, interpMs: { _ in 12 }, lagStepAt: 20)
        #expect(run.counters.queueDrains == 0, "drains at \(run.drains)")
        #expect(run.realIntervals.filter { $0 != 4 }.count <= 1)
    }

    @Test(arguments: [1, 3])
    func noLatencyGrowthAt2997On120(generated: Int) {
        let run = simulatePacer(fps: 29.97, hz: 120, seconds: 61, generated: generated, interpMs: { _ in 12.4 })
        #expect(abs(run.slope) < 0.1, "a2p trend \(run.slope) ms/s")
        #expect(run.realIntervals.allSatisfy { $0 == 4 || $0 == 5 })
        #expect(run.realIntervals.filter { $0 == 5 }.count <= 10)
        #expect(run.counters.droppedReal == 0)
    }

    @Test func drainsRealBacklogAt120On120() {
        let run = simulatePacer(fps: 30, hz: 120, seconds: 41, generated: 3, interpMs: { _ in 12 }, stallAt: 20)
        let before = run.mean(5, 19.5), after = run.mean(22, 41)
        #expect(run.counters.queueDrains == 1)
        #expect(after <= before + 1, "a2p \(before) ms before the stall, \(after) ms after")
    }

    @Test func singleDrainKeeps120Cadence() {
        let run = simulatePacer(fps: 30, hz: 120, seconds: 41, generated: 3, interpMs: { _ in 12 }, stallAt: 20)
        #expect(run.counters.queueDrains == 1)
        #expect(run.holds.filter { $0 != 1 }.count <= 2, "holds \(run.holdCounts)")
        #expect(run.generatedPerPair.filter { $0 != 3 }.count <= 1, "gen/pair \(run.generatedPerPair.filter { $0 != 3 })")
        #expect(run.counters.droppedReal == 0)
    }

    @Test func followsPinnedLinkPeriod() {
        let run = simulatePacer(fps: 30, hz: 120, seconds: 31, tickEvery: 2, interpMs: { _ in 12 })
        #expect(run.holds.allSatisfy { $0 == 2 }, "holds \(run.holdCounts)")
        #expect(run.realIntervals.allSatisfy { $0 == 4 })
        #expect(run.counters.queueDrains == 0)
        #expect(run.counters.droppedReal == 0)
    }

    @Test(arguments: [1, 3])
    func noEvictionOnceMidIsShown(generated: Int) {
        let pacer = FramePacer()
        pacer.reset()
        let r = 1.0 / 120, tick = 2 * r, ahead = 0.010, interp = 0.030
        for _ in 0..<10 { pacer.noteReadyOffset(interp) }
        var nextFrame = 0, shownReal = Set<UInt64>()
        var pending: [(id: UInt64, ready: Double)] = []
        for n in 0..<(60 * 10) {
            let target = 0.0037 + Double(n) * tick, now = target - ahead
            while 0.1 + Double(nextFrame) / 30 <= now {
                let id = UInt64(nextFrame + 1), t = 0.1 + Double(nextFrame) / 30
                pacer.frameArrived(id: id, decodedTime: t, generated: id > 1 ? generated : 0)
                if id > 1 { pending.append((id, t + interp)) }
                nextFrame += 1
            }
            for p in pending where p.ready <= now { pacer.midFinished(id: p.id, ok: true) }
            pending.removeAll { $0.ready <= now }
            if case let .real(id, _) = pacer.tick(target: target, refresh: r, deadline: now + tick - 0.0015) { shownReal.insert(id) }
        }
        #expect(pacer.counters.droppedReal == 0)
        #expect(shownReal.count >= 290)
    }
}
