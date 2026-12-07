// SPDX-License-Identifier: AGPL-3.0-only
#include <chiaki/reorderqueue.h>

#include <assert.h>
#include <stdio.h>

static uint64_t wire(unsigned bits, uint64_t value)
{
    return bits == 16 ? (uint16_t)value : (uint32_t)value;
}

static void init(ChiakiReorderQueue *queue, unsigned bits, unsigned exp, uint64_t start)
{
    ChiakiErrorCode error = bits == 16
        ? chiaki_reorder_queue_init_16(queue, exp, (uint16_t)start)
        : chiaki_reorder_queue_init_32(queue, exp, (uint32_t)start);
    assert(error == CHIAKI_ERR_SUCCESS);
}

static void dropped(uint64_t sequence, void *packet, void *context)
{
    (void)sequence;
    (void)packet;
    (*(unsigned *)context)++;
}

static void pull(ChiakiReorderQueue *queue, uint64_t expected, uintptr_t payload)
{
    uint64_t sequence;
    void *packet;
    assert(chiaki_reorder_queue_pull(queue, &sequence, &packet));
    assert(sequence == expected);
    assert((uintptr_t)packet == payload);
}

static void in_order(unsigned bits, unsigned exp, uint64_t start)
{
    ChiakiReorderQueue queue;
    init(&queue, bits, exp, start);
    // Cross the 16-bit boundary more than twice, including an empty queue at zero.
    for(unsigned i = 0; i < 140000; i++)
    {
        uint64_t sequence = wire(bits, start + i);
        chiaki_reorder_queue_push(&queue, sequence, (void *)(uintptr_t)(i + 1));
        pull(&queue, sequence, i + 1);
        assert(queue.begin == wire(bits, sequence + 1));
        assert(chiaki_reorder_queue_count(&queue) == 0);
    }
    chiaki_reorder_queue_fini(&queue);
}

static void reordered_burst(unsigned bits, unsigned exp, uint64_t start)
{
    ChiakiReorderQueue queue;
    init(&queue, bits, exp, start);
    chiaki_reorder_queue_set_drop_strategy(&queue, CHIAKI_REORDER_QUEUE_DROP_STRATEGY_BEGIN);
    unsigned drops = 0;
    chiaki_reorder_queue_set_drop_cb(&queue, dropped, &drops);
    const unsigned count = exp == 6 ? 50 : 400;
    // The head is late. All later packets, including sequence zero, must survive.
    for(unsigned i = count; i > 0; i--)
        chiaki_reorder_queue_push(&queue, wire(bits, start + i), (void *)(uintptr_t)(i + 1));
    assert(drops == 0);
    uint64_t sequence;
    void *packet;
    assert(!chiaki_reorder_queue_pull(&queue, &sequence, &packet));
    assert(chiaki_reorder_queue_peek(&queue, count, &sequence, &packet));
    assert(sequence == wire(bits, start + count));
    chiaki_reorder_queue_push(&queue, wire(bits, start + count), (void *)1);
    assert(drops == 1); // Duplicate, not an eviction.
    chiaki_reorder_queue_push(&queue, start, (void *)1);
    for(unsigned i = 0; i <= count; i++)
        pull(&queue, wire(bits, start + i), i + 1);
    assert(chiaki_reorder_queue_count(&queue) == 0);
    chiaki_reorder_queue_push(&queue, start, (void *)1);
    assert(drops == 2); // Already delivered.
    chiaki_reorder_queue_fini(&queue);
    assert(drops == 2);
}

static void overflow(unsigned bits, unsigned exp, uint64_t start, bool drop_begin)
{
    ChiakiReorderQueue queue;
    init(&queue, bits, exp, start);
    unsigned drops = 0;
    chiaki_reorder_queue_set_drop_cb(&queue, dropped, &drops);
    chiaki_reorder_queue_set_drop_strategy(&queue, drop_begin
        ? CHIAKI_REORDER_QUEUE_DROP_STRATEGY_BEGIN : CHIAKI_REORDER_QUEUE_DROP_STRATEGY_END);
    const unsigned size = 1U << exp;
    for(unsigned i = 1; i <= size + 20; i++)
        chiaki_reorder_queue_push(&queue, wire(bits, start + i), (void *)(uintptr_t)(i + 1));
    assert(chiaki_reorder_queue_count(&queue) == size);
    if(drop_begin)
    {
        assert(drops == 20);
        for(unsigned i = 21; i <= size + 20; i++)
            pull(&queue, wire(bits, start + i), i + 1);
    }
    else
    {
        assert(drops == 21);
        chiaki_reorder_queue_push(&queue, start, (void *)1);
        for(unsigned i = 0; i < size; i++)
            pull(&queue, wire(bits, start + i), i + 1);
    }
    assert(chiaki_reorder_queue_count(&queue) == 0);
    chiaki_reorder_queue_fini(&queue);
}

int main(void)
{
    for(unsigned bits = 16; bits <= 32; bits += 16)
    {
        uint64_t start = (bits == 16 ? UINT16_MAX : UINT32_MAX) - 35;
        for(unsigned exp = 6; exp <= 10; exp += 4)
        {
            in_order(bits, exp, start);
            reordered_burst(bits, exp, start);
            overflow(bits, exp, start, true);
            overflow(bits, exp, start, false);
        }
    }
    puts("reorder queue: 16/32-bit wrap, bursts, duplicates and both overflow policies passed");
}
