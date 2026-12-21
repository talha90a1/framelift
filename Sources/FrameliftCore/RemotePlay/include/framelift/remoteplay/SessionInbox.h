// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include "VideoIngress.h"
#include <memory>
#include <stdexcept>
namespace framelift::remoteplay {
// Invalidate before stopping Chiaki. Join callbacks before finishStop().
class SessionInbox {
    struct Shared;
public:
    struct Snapshot {
        Generation generation=0;SessionState state=SessionState::Idle;
        std::uint64_t staleCallbacks=0;int errorCode=0;
        VideoQueueStats video;AudioQueueStats audio;
        uint64_t receivedBytes=0,framesLost=0,referenceRecoveryEvents=0;
        double receivedFps=0,videoMbps=0;
    };
    class Token {
    public:
        bool video(VideoSample sample) const noexcept;
        bool audio(PcmBlock block) const noexcept;
        void connected() const noexcept;
        void loginPinRequired() const noexcept;
        void failed(int code) const noexcept;
        void wake() const noexcept;
        Generation generation()const noexcept{return generation_;}
    private:
        friend class SessionInbox;Token(std::weak_ptr<Shared> shared,Generation g):shared_(std::move(shared)),generation_(g){}
        std::weak_ptr<Shared> shared_;Generation generation_=0;
    };
    // Set the wake hook only while idle. It runs outside the inbox lock and must not block.
    using WakeHook=void(*)(void* user) noexcept;
    void setWakeHook(WakeHook hook,void* user);
    struct Status {SessionState state=SessionState::Idle;int errorCode=0;std::uint64_t loginPinRequests=0;};
    Status status()const;
    explicit SessionInbox(QueueLimits limits={});
    ~SessionInbox();
    SessionInbox(const SessionInbox&)=delete;SessionInbox& operator=(const SessionInbox&)=delete;
    Token begin(HostTime commonOrigin);
    void invalidate();
    void finishStop();
    std::optional<QueuedVideo> tryVideo(HostTime now);
    std::optional<PcmBlock> tryAudio();
    bool takeIdrRequest(HostTime now);
    void decodeFailed(Generation);
    void requestIdr(Generation);
    Snapshot snapshot()const;
private:
    std::shared_ptr<Shared> shared_;
};
// Only malformed samples return false. Chiaki discards the reference chain on failure.
enum class VideoDelivery {Queued,Discarded,Malformed};
VideoDelivery deliverChiakiVideo(const SessionInbox::Token&,VideoSample) noexcept;
inline bool chiakiVideoCallbackResult(VideoDelivery d) noexcept {return d!=VideoDelivery::Malformed;}
}
