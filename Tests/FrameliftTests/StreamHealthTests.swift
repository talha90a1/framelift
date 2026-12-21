// SPDX-License-Identifier: AGPL-3.0-only
import Testing
@testable import Framelift

struct StreamHealthTests {
    @Test func restrictedScreensPauseBothVideoDeadlines() {
        for playing in [true, false] {
            var watch = StreamHealth(since: HostClock.ticks(seconds: 1))
            func expired(_ restricted: Bool, _ seconds: Double) -> Bool {
                watch.timedOut(restricted: restricted, hasVideo: playing, lastArrival: HostClock.ticks(seconds: 1), now: HostClock.ticks(seconds: seconds))
            }
            #expect(!expired(true, 3))
            #expect(!expired(true, 50))
            #expect(!expired(false, 51))
            #expect(!expired(false, 55))
            #expect(expired(false, playing ? 56 : 63))
        }
    }

    @Test func latestArrivalResetsPlaybackDeadline() {
        var watch = StreamHealth(since: HostClock.ticks(seconds: 1))
        let arrival = HostClock.ticks(seconds: 100)
        for seconds in [99.0, 104.9, 105.0] {
            let expired = watch.timedOut(restricted: false, hasVideo: true, lastArrival: arrival, now: HostClock.ticks(seconds: seconds))
            #expect(expired == (seconds >= 105))
        }
    }
}
