// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include "SessionInbox.h"
#include <array>
#include <chrono>
#include <memory>
#include <stop_token>
#include <string>

namespace framelift::remoteplay {
// No serialization/ostream support: never put registration/session keys into
// command lines, logs, fixtures or source control.
struct PairingCredentials {
    PairingCredentials() = default;
    PairingCredentials(const PairingCredentials&) = delete;
    PairingCredentials& operator=(const PairingCredentials&) = delete;
    PairingCredentials(PairingCredentials&&) noexcept;
    PairingCredentials& operator=(PairingCredentials&&) noexcept;
    AccountId accountId{};
    std::array<char,16> registrationKey{};
    std::array<std::uint8_t,16> sessionKey{};
    ~PairingCredentials();
};
struct BackendResult {
    bool ok=false;
    int code=0;
    std::string operation;
};
struct NativeConnectRequest {
    std::string host;
    VideoProfile video;
    PairingCredentials credentials;
    void* internetSession = nullptr;
};
struct NativeSnapshot {
    bool connected=false;
    std::uint64_t warnings=0,errors=0,videoCallbacks=0,audioCallbacks=0;
    int lastQuitReason=0,lastApiError=0;
    bool displayRestricted=false;
    uint64_t callbackRejected=0,packetReceived=0,packetLost=0;
    uint64_t transportErrors=0,assemblyErrors=0;
    int64_t serverTargetBitrate=-1;
    uint64_t infos=0,fecSuccess=0,fecFailed=0,idrRetries=0,missingReferenceFrames=0,corruptFrameReports=0;
    uint64_t metadataFramesLost=0,metadataRecoveredFrames=0,videoBytes=0;
    int takionVersion=0;
    bool takionV20Offered=false;
    uint64_t packetReceivedTotal=0,packetLostTotal=0;
    std::uint32_t audioSourceChannels=0;
};
// Process-wide forwarder for upstream log lines. The forwarder MUST redact:
// raw upstream lines can contain hexdumps and key material. levelMask uses ChiakiLogLevel bits;
// WARNING|ERROR|INFO are always requested from Chiaki (for counters), VERBOSE/DEBUG only on opt-in.
using ChiakiLogForwarder=void(*)(int level,const char* line) noexcept;
void setChiakiLogForwarder(ChiakiLogForwarder forwarder,std::uint32_t extraLevels);
void forwardChiakiLog(int level,const char* line) noexcept;
std::uint32_t chiakiLogExtraLevels() noexcept;
BackendResult initializeChiaki();
class ChiakiBackend {
public:
    ChiakiBackend();
    ~ChiakiBackend();
    ChiakiBackend(const ChiakiBackend&)=delete;
    ChiakiBackend& operator=(const ChiakiBackend&)=delete;
    // All methods, including snapshot(), must be called from one session-owner thread,
    // NEVER from a Chiaki callback. This object is not a renderer or a decoder.
    BackendResult start(const NativeConnectRequest&,SessionInbox::Token);
    BackendResult stop(); // Does not call PS5 goto_bed; must precede inbox.finishStop().
    BackendResult requestIdr();
    BackendResult submitController(const ControllerState&);
    BackendResult submitLoginPin(std::string_view);
    BackendResult setMicrophone(bool enabled);
    void submitMicrophone(int16_t* samples) noexcept;
    NativeSnapshot snapshot() const;
    ControllerFeedback takeFeedback();
private:
    struct Impl;
    std::unique_ptr<Impl> p_;
};
struct PairResult {
    BackendResult result;
    PairingCredentials credentials;
    std::array<std::uint8_t,6> mac{};
    std::string nickname;
    bool canceled=false,timedOut=false;
    std::string detail;
};
PairResult pairLocalPs5(std::string host,const AccountId&,std::string_view eightDigitPin,
    std::stop_token stop={},std::chrono::milliseconds timeout=std::chrono::seconds(30));
}
