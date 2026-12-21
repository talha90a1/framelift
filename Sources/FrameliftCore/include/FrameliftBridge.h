// SPDX-License-Identifier: AGPL-3.0-only
// C ABI between the Swift app and Veyra's ported remote-play core (C++20) on top of chiaki-ng.
// Credentials passed in here are never logged or persisted by the core (the app stores them).
#ifndef VEYRA_BRIDGE_H
#define VEYRA_BRIDGE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum VRCodec { VR_CODEC_H264 = 0, VR_CODEC_H265 = 1, VR_CODEC_H265_HDR = 2 } VRCodec;

typedef struct VRVideoProfile {
    uint32_t width;
    uint32_t height;
    uint32_t fps;
    uint32_t bitrate_kbps;
    VRCodec codec;
} VRVideoProfile;

typedef struct VRCredentials {
    uint8_t account_id[8];     // PSN account id (binary, little endian as chiaki expects)
    char regist_key[16];
    uint8_t morning[16];
} VRCredentials;

typedef enum VREventType {
    VR_EVENT_CONNECTED = 1,
    VR_EVENT_LOGIN_PIN_REQUEST = 2,
    VR_EVENT_QUIT = 3,
    VR_EVENT_FAILED = 4,
    VR_EVENT_RUMBLE = 5,
    VR_EVENT_MOTION_RESET = 6,
    VR_EVENT_CONNECTION_PROGRESS = 7,
    VR_EVENT_HAPTIC_INTENSITY = 8,
    VR_EVENT_TRIGGER_INTENSITY = 9,
    VR_EVENT_MICROPHONE_RESULT = 10,
} VREventType;

// Called on core worker threads (never the main thread). Video can run concurrently with audio/events.
// Stop joins all callbacks. Must not call back into vr_session_* stop/destroy from a callback.
typedef struct VRCallbacks {
    void *user;
    void (*video)(void *user, const uint8_t *annexb, size_t size, bool is_config, uint32_t width, uint32_t height,
                  int32_t frames_lost, bool recovered, uint64_t arrival_host_time /* mach_absolute_time */);
    void (*audio)(void *user, const int16_t *pcm, size_t frames, uint32_t channels, uint32_t rate);
    void (*event)(void *user, VREventType type, int32_t code, int32_t a, int32_t b);
    void (*triggers)(void *user, uint8_t type_left, const uint8_t left[10], uint8_t type_right, const uint8_t right[10]);
    void (*haptics)(void *user, const int16_t *pcm, size_t frames);
    void (*audio_timed)(void *user, const int16_t *pcm, size_t frames, uint32_t channels, uint32_t rate,
                        uint64_t first_sample, uint64_t arrival_host_time, bool discontinuity);
} VRCallbacks;

enum {
    VR_BTN_CROSS = 1u << 0, VR_BTN_CIRCLE = 1u << 1, VR_BTN_SQUARE = 1u << 2, VR_BTN_TRIANGLE = 1u << 3,
    VR_BTN_LEFT = 1u << 4, VR_BTN_RIGHT = 1u << 5, VR_BTN_UP = 1u << 6, VR_BTN_DOWN = 1u << 7,
    VR_BTN_L1 = 1u << 8, VR_BTN_R1 = 1u << 9, VR_BTN_L3 = 1u << 10, VR_BTN_R3 = 1u << 11,
    VR_BTN_OPTIONS = 1u << 12, VR_BTN_SHARE = 1u << 13, VR_BTN_TOUCHPAD = 1u << 14, VR_BTN_PS = 1u << 15,
};

typedef struct VRTouch { int8_t id; uint16_t x, y; } VRTouch; // id -1 = no touch; x 0..1919, y 0..1079

typedef struct VRControllerState {
    uint32_t buttons;
    int16_t left_x, left_y, right_x, right_y; // chiaki convention: -32768..32767, +y = down
    uint8_t l2, r2;
    VRTouch touches[2];
    bool motion_valid;
    float gyro[3];   // rad/s, SDL frame
    float accel[3];
    uint64_t motion_timestamp_us;
} VRControllerState;

typedef struct VRStats {
    bool connected, display_restricted;
    uint64_t video_units, audio_blocks, packets_received, packets_lost;
    uint64_t warnings, errors, idr_requests;
    int32_t last_quit_reason;
    int64_t server_target_bitrate;
} VRStats;

typedef struct VRSession VRSession;

int32_t vr_init(void);

VRSession *vr_session_start(const char *host, const VRCredentials *credentials, const VRVideoProfile *profile,
                            const VRCallbacks *callbacks, int32_t *error_out);
VRSession *vr_session_start_psn(const char *access_token, const uint8_t console_uid[32],
                              const VRCredentials *credentials, const VRVideoProfile *profile,
                              const VRCallbacks *callbacks, int32_t *error_out);
typedef struct VRPSNDevice {
    uint8_t uid[32];
    char name[64];
    bool remote_play_enabled;
} VRPSNDevice;
int32_t vr_psn_list_devices(const char *access_token, VRPSNDevice *devices, int32_t max);
// Stops, joins and frees. Safe to call once from any non-callback thread.
void vr_session_stop(VRSession *session);
int32_t vr_session_request_idr(VRSession *session);
int32_t vr_session_set_controller(VRSession *session, const VRControllerState *state);
enum { VR_MICROPHONE_SAMPLES = 960 };
void vr_session_set_microphone(VRSession *session, bool enabled, int32_t request_id);
void vr_session_submit_microphone(VRSession *session, const int16_t *samples, size_t count);
int32_t vr_session_set_login_pin(VRSession *session, const char *pin);
VRStats vr_session_stats(VRSession *session);

typedef struct VRPairResult {
    int32_t error;
    VRCredentials credentials;
    uint8_t console_mac[6];
    char nickname[64];
    char detail[192];
} VRPairResult;
VRPairResult vr_pair_ps5(const char *host, const uint8_t account_id[8], const char *pin, uint32_t timeout_ms);

typedef struct VRDiscoveredHost {
    char address[64];
    char host_id[32];
    char name[64];
    bool is_ps5;
    bool standby;
} VRDiscoveredHost;
int32_t vr_discover(VRDiscoveredHost *hosts, int32_t max, uint32_t timeout_ms);

int32_t vr_wakeup(const char *host, const char regist_key[16]);

typedef struct VRDiagnostics {
    bool valid;
    int32_t session_state;
    int32_t inbox_error;
    int32_t last_quit_reason, last_api_error;

    uint64_t video_access_units, video_config_messages, video_accepted, video_consumed;
    uint64_t video_dropped, video_rejected, video_recoveries, video_idr_requests, video_epoch;
    uint32_t video_depth, video_high_water_depth;
    uint64_t video_bytes_queued, video_high_water_bytes;
    bool video_waiting_for_idr;

    uint64_t audio_accepted, audio_consumed, audio_dropped, audio_rejected;
    double audio_buffered_ms;

    uint64_t stale_callbacks, inbox_received_bytes, inbox_frames_lost, inbox_reference_recoveries;
    double received_fps, video_mbps;

    uint64_t chiaki_video_callbacks, chiaki_audio_callbacks, callback_rejected;
    uint64_t packets_received, packets_lost;
    uint64_t log_warnings, log_errors, log_infos;
    uint64_t transport_errors, assembly_errors;
    uint64_t fec_success, fec_failed, idr_retries, missing_reference_frames, corrupt_frame_reports;
    uint64_t metadata_frames_lost, metadata_recovered_frames, chiaki_video_bytes;
    int64_t server_target_bitrate;                       // Bits per second, -1 until reported

    uint64_t delivered_video_units, delivered_config_units, delivered_audio_blocks, idr_sent;
    double video_queue_latency_ms_p50, video_queue_latency_ms_p99, video_queue_latency_ms_max;
    double audio_queue_latency_ms_p50, audio_queue_latency_ms_p99;
    double video_callback_ms_p50, video_callback_ms_p99;
    uint64_t owner_wakeups, owner_idle_timeouts;

    int32_t takion_version;
    bool takion_v20_offered;
    uint64_t packets_received_total, packets_lost_total;
    uint32_t audio_source_channels;

    double video_callback_ms_max, audio_queue_latency_ms_max;
    double owner_loop_gap_ms_max;
} VRDiagnostics;
VRDiagnostics vr_session_diagnostics(VRSession *session);

enum { VR_LOG_ERROR = 1u << 0, VR_LOG_WARNING = 1u << 1, VR_LOG_INFO = 1u << 2, VR_LOG_VERBOSE = 1u << 3, VR_LOG_DEBUG = 1u << 4 };
typedef void (*VRLogCallback)(void *user, int level, const char *line);
void vr_set_log_callback(VRLogCallback callback, void *user, uint32_t level_mask);

#ifdef __cplusplus
}
#endif
#endif
