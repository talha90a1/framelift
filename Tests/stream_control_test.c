// SPDX-License-Identifier: LicenseRef-AGPL-3.0-only-OpenSSL
#include <chiaki/session.h>
#include <assert.h>

static ChiakiErrorCode capture(ChiakiTakion *, uint8_t, uint16_t, uint8_t *, size_t, ChiakiSeqNum32 *);
#define chiaki_takion_send_message_data capture
#include "../third_party/chiaki-ng/lib/src/streamconnection.c"
#undef chiaki_takion_send_message_data
#include "../third_party/chiaki-ng/lib/src/ctrl.c"

static uint32_t expected;
static unsigned messages;
static ChiakiErrorCode capture(ChiakiTakion *t, uint8_t flags, uint16_t channel, uint8_t *data, size_t size, ChiakiSeqNum32 *seq)
{
    assert(flags == 1 && channel == 9);
    tkproto_TakionMessage msg = {0};
    pb_istream_t input = pb_istream_from_buffer(data, size);
    assert(pb_decode(&input, tkproto_TakionMessage_fields, &msg));
    assert(msg.type == tkproto_TakionMessage_PayloadType_STREAMINFOACK);
    assert(msg.has_stream_info_ack_payload == (expected != 0));
    if(expected) {
        assert(msg.stream_info_ack_payload.has_bandwidth);
        assert(msg.stream_info_ack_payload.bandwidth == expected);
    } else {
        assert(size == 2);
    }
    ++messages;
    return CHIAKI_ERR_SUCCESS;
}

static void notice(void *user, bool restricted)
{
    int *state = user;
    *state = restricted ? 1 : 2;
}

static void quality(ChiakiEvent *event, void *user)
{
    assert(event->type == CHIAKI_EVENT_ENCODER_TARGET);
    *(uint32_t *)user = event->encoder_target_bps;
}

static void test_quality(ChiakiStreamConnection *sc)
{
    ChiakiVideoReceiver receiver = {0};
    sc->video_receiver = &receiver;
    uint32_t target = 0;
    chiaki_session_set_event_cb(sc->session, quality, &target);
    tkproto_TakionMessage msg = {0};
    msg.type = tkproto_TakionMessage_PayloadType_CONNECTIONQUALITY;
    msg.has_connection_quality_payload = true;
    msg.connection_quality_payload.has_target_bitrate = true;
    msg.connection_quality_payload.target_bitrate = 120000000;
    uint8_t data[64];
    pb_ostream_t out = pb_ostream_from_buffer(data, sizeof(data));
    assert(pb_encode(&out, tkproto_TakionMessage_fields, &msg));
    stream_connection_takion_data_idle(sc, data, out.bytes_written);
    assert(target == 120000000);
    chiaki_session_set_event_cb(sc->session, NULL, NULL);
    sc->video_receiver = NULL;
}

int main(void)
{
    ChiakiSession session = {0};
    ChiakiStreamConnection sc = { .session = &session };
    ChiakiConnectVideoProfile *profile = &session.connect_info.video_profile;
    profile->max_fps = 30;
    profile->bitrate = 100000;
    assert(stream_connection_send_streaminfo_ack(&sc) == CHIAKI_ERR_SUCCESS);
    profile->bitrate = 250000;
    expected = 120000;
    assert(stream_connection_send_streaminfo_ack(&sc) == CHIAKI_ERR_SUCCESS);
    profile->max_fps = 60;
    expected = 250000;
    assert(stream_connection_send_streaminfo_ack(&sc) == CHIAKI_ERR_SUCCESS);
    assert(messages == 3);
    test_quality(&sc);

    for(int registered = 0; registered <= 1; registered++) {
        ChiakiCtrl ctrl = { .session = &session };
        int state = 0;
        ChiakiCtrlDisplaySink sink = { &state, registered ? notice : NULL };
        chiaki_session_ctrl_set_display_sink(&session, &sink);
        uint8_t on[] = {1}, off[] = {0, 0}, clear[] = {1, 255};
        ctrl_message_received_displaya(&ctrl, NULL, 0);
        ctrl_message_received_displaya(&ctrl, on, 1);
        ctrl_message_received_displayb(&ctrl, on, 1);
        assert(state == 0 && !ctrl.cant_displayb);
        ctrl_message_received_displayb(&ctrl, off, 2);
        assert(state == registered && ctrl.cant_displayb);
        ctrl_message_received_displayb(&ctrl, clear, 2);
        ctrl_message_received_displaya(&ctrl, off, 1);
        assert(state == 2 * registered && !ctrl.cant_displaya);
    }
    puts("Display restriction and stream bandwidth checks passed");
}
