// clang -std=c11 -O2 -pthread -Isrc/ios/iSH scripts/ios-unit-tests/ISHTerminalOutputTests.c -o /tmp/tty-test
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "ISHTerminalOutput.h"

#ifdef NDEBUG
#error "Build this test with assertions enabled"
#endif

static ISHTerminalOutput output = ISH_TERMINAL_OUTPUT_INIT;
static uint8_t expected[ISHTerminalOutputCapacity];
static uint8_t input[ISHTerminalOutputCapacity + 721];
static uint8_t chunk[ISHTerminalDeliverySize];
static size_t count;
static unsigned wakes;

static void append(size_t len) {
    bool wake = ISHTerminalAppend(&output, input, len);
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
    size_t n = ISHTerminalTake(&output, chunk, limit, &more);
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
        notified += ISHTerminalAppend(&output, record, sizeof(record));
    return (void *)(uintptr_t)notified;
}

int main(void) {
    for (size_t i = 0; i < sizeof(input); i++)
        input[i] = (uint8_t)((i * 197 + i / 101) % 256);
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
        size_t len = ISHTerminalTake(&output, chunk, sizeof(chunk), &more);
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
    puts("Terminal output wrap, overflow, wakeup and concurrent writers passed");
}
