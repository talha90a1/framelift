// SPDX-License-Identifier: AGPL-3.0-only
// Uses PushFPS ControllerQueue ordering. The caller owns the lock and clock.
#pragma once
#include "framelift/remoteplay/ControllerQueue.h"
#include <vector>

namespace framelift::remoteplay {
class ControllerOutbox {
public:
    bool push(ControllerState state, HostTime now) {
        if (state.motionValid && state.motionTimestampUs > lastQueuedMotionUs_) {
            state.motionSamples[0] = {state.gyro, state.accel, state.motionTimestampUs};
            state.motionSampleCount = 1;
            lastQueuedMotionUs_ = state.motionTimestampUs;
        } else {
            state.motionSampleCount = 0;
        }
        return queue_.push(std::move(state), now);
    }
    void drain(HostTime now, std::vector<ControllerState>& out) {
        while (queue_.pending()) out.push_back(queue_.take(now));
    }
    std::size_t pending() const { return queue_.pending(); }
    const ControllerQueue::Stats& stats() const { return queue_.stats(); }

private:
    ControllerQueue queue_;
    std::uint64_t lastQueuedMotionUs_ = 0;
};
}
