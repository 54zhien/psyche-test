// clang -std=c11 -O2 -pthread -Isrc/ios/iSH scripts/ios-unit-tests/ISHTerminalOutputTests.c -o /tmp/tty-test
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include "ISHTerminalOutput.h"

#ifdef NDEBUG
#error "Build this test with assertions enabled"
#endif

static ISHTerminalOutput output = ISH_TERMINAL_OUTPUT_INIT;
static uint8_t expected[ISHTerminalOutputCapacity];
static uint8_t input[ISHTerminalOutputCapacity + 721];
static uint8_t chunk[ISHTerminalDeliverySize];
static size_t count;
static uint64_t generation;
static bool dropped, expectDrop;
static unsigned wakes;

static void append(size_t len) {
    expectDrop |= len > sizeof(expected) - count;
    bool wake = ISHTerminalAppend(&output, &output, input, len);
    assert(wake == (len != 0 && count == 0));
    if (wake) wakes++;
    if (len >= sizeof(expected)) {
        memcpy(expected, input + len - sizeof(expected), sizeof(expected));
        count = sizeof(expected);
    } else {
        if (count + len > sizeof(expected)) {
            memmove(expected, expected + (count + len - sizeof(expected)), sizeof(expected) - len);
            count = sizeof(expected) - len;
        }
        memcpy(expected + count, input, len);
        count += len;
    }
}

static void drain(size_t limit) {
    bool more = false;
    size_t n = ISHTerminalTake(&output, chunk, limit, &more, &generation, &dropped);
    assert(dropped == expectDrop);
    expectDrop = false;
    assert(n == (count < limit ? count : limit));
    assert(memcmp(chunk, expected, n) == 0);
    count -= n;
    memmove(expected, expected + n, count);
    assert(more == (count != 0));
}

static void *writer(void *context) {
    uint8_t byte = (uint8_t)(uintptr_t)context;
    uint8_t record[8];
    memset(record, byte, sizeof(record));
    size_t notified = 0;
    for (int i = 0; i < 30000; i++)
        notified += ISHTerminalAppend(&output, &output, record, sizeof(record));
    return (void *)(uintptr_t)notified;
}

// Emulate the main queue handoff while producers keep writing. Neither a
// second queued drain nor an empty drain is valid, even at the last byte.
enum { WriterCount = 4, BatchSize = 300, BatchCount = 100 };
typedef struct { uint32_t writer, sequence; } Record;
static pthread_mutex_t queueLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;
static bool queued;
static uint32_t delivered[WriterCount];
static struct timespec deadline;

static void enqueue(void) {
    pthread_mutex_lock(&queueLock);
    assert(!queued);
    queued = true;
    pthread_cond_broadcast(&changed);
    pthread_mutex_unlock(&queueLock);
}

static void *stream_writer(void *context) {
    uint32_t id = (uint32_t)(uintptr_t)context;
    for (uint32_t n = 0; n < BatchCount * BatchSize; n++) {
        Record record = { id, n };
        if (ISHTerminalAppend(&output, &output, &record, sizeof(record))) enqueue();
        // Bound progress per writer so that every run overlaps reads and
        // writes, even on hosts that schedule one producer for a long time.
        if ((n + 1) % BatchSize == 0) {
            pthread_mutex_lock(&queueLock);
            while (delivered[id] < n + 1)
                assert(pthread_cond_timedwait(&changed, &queueLock, &deadline) == 0);
            pthread_mutex_unlock(&queueLock);
        }
    }
    return NULL;
}

static void live_handoff(void) {
    deadline.tv_sec = time(NULL) + 30;
    pthread_t writers[WriterCount];
    for (uintptr_t i = 0; i < WriterCount; i++)
        assert(pthread_create(&writers[i], NULL, stream_writer, (void *)i) == 0);
    size_t remaining = WriterCount * BatchCount * BatchSize;
    while (remaining) {
        pthread_mutex_lock(&queueLock);
        while (!queued)
            assert(pthread_cond_timedwait(&changed, &queueLock, &deadline) == 0);
        queued = false;
        pthread_mutex_unlock(&queueLock);

        Record records[37];
        bool more = false;
        size_t len = ISHTerminalTake(&output, (uint8_t *)records, sizeof(records), &more, &generation, &dropped);
        assert(len && len % sizeof(Record) == 0 && len / sizeof(Record) <= remaining);
        if (more) enqueue();
        remaining -= len / sizeof(Record);
        pthread_mutex_lock(&queueLock);
        for (size_t i = 0; i < len / sizeof(Record); i++) {
            Record record = records[i];
            assert(record.writer < WriterCount);
            assert(record.sequence == delivered[record.writer]);
            delivered[record.writer]++;
        }
        pthread_cond_broadcast(&changed);
        pthread_mutex_unlock(&queueLock);
    }
    for (int i = 0; i < WriterCount; i++) {
        assert(pthread_join(writers[i], NULL) == 0);
        assert(delivered[i] == BatchCount * BatchSize);
    }
    assert(!queued && output.count == 0);
}

int main(void) {
    for (size_t i = 0; i < sizeof(input); i++)
        input[i] = (uint8_t)((i * 197 + i / 101) % 256);
    uint64_t old = ISHTerminalBegin(&output);
    assert(ISHTerminalBind(&output, old, &input));
    assert(ISHTerminalAppend(&output, &input, input, sizeof(input)));
    uint64_t next = ISHTerminalBegin(&output);
    assert(!ISHTerminalCurrent(&output, old));
    assert(!ISHTerminalBind(&output, old, &input));
    assert(ISHTerminalBind(&output, next, &output));
    assert(!ISHTerminalAppend(&output, &input, input, 12));
    drain(9);
    assert(generation == next && !dropped);
    append(0);
    drain(9);
    append(11);
    append(71);
    drain(32);
    append(sizeof(expected) - 101);
    drain(103);
    append(511);
    drain(41);
    append(sizeof(expected) + 2);
    append(127);
    while (count) drain(sizeof(chunk));
    assert(wakes == 1);

    // A full burst requires one initial enqueue. Interleaved writers must
    // preserve each write atomically and cannot schedule redundant drains.
    pthread_t producers[4];
    for (uintptr_t i = 0; i < 4; i++)
        assert(pthread_create(&producers[i], NULL, writer, (void *)i) == 0);
    size_t scheduled = 0;
    for (int i = 0; i < 4; i++) {
        void *result;
        assert(pthread_join(producers[i], &result) == 0);
        scheduled += (uintptr_t)result;
    }
    assert(scheduled == 1);
    unsigned seen[4] = {0};
    bool more = true;
    while (more) {
        size_t len = ISHTerminalTake(&output, chunk, sizeof(chunk), &more, &generation, &dropped);
        assert(len && len % 8 == 0);
        for (size_t i = 0; i < len; i += 8) {
            assert(chunk[i] < 4);
            for (size_t j = 1; j < 8; j++) assert(chunk[i + j] == chunk[i]);
            seen[chunk[i]]++;
        }
    }
    for (int i = 0; i < 4; i++) assert(seen[i] == 30000);
    append(1);
    drain(1);
    live_handoff();
    puts("Terminal output wrap, overflow, wakeup, concurrent writes and live handoff passed");
}
