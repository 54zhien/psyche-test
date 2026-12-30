// Rolling byte queue shared by the guest's TTY writers and the UI. Keep this
// on the producer side: a cap applied after dispatch cannot bound queued blocks.
#pragma once

#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

enum {
    ISHTerminalOutputCapacity = 4 << 20,
    ISHTerminalDeliverySize = 32 << 10,
};

typedef struct {
    pthread_mutex_t lock;
    uint64_t generation;
    const void *source;
    bool dropped;
    size_t head;
    size_t count;
    uint8_t *bytes;
} ISHTerminalOutput;

// Use only at file scope. Keep the zero-filled storage separate from Darwin's
// nonzero mutex initializer so it occupies no space in the app executable.
#define ISH_TERMINAL_OUTPUT_INIT { \
    .lock = PTHREAD_MUTEX_INITIALIZER, \
    .bytes = (uint8_t[ISHTerminalOutputCapacity]){0}, \
}

// Begin invalidates both the previous producer and any bytes awaiting delivery.
// Compare the tty pointer only under this lock. Its host reference stays live
// until it is unbound, so an allocator cannot recycle an active source.
static inline uint64_t ISHTerminalBegin(ISHTerminalOutput *buffer) {
    pthread_mutex_lock(&buffer->lock);
    uint64_t generation = ++buffer->generation;
    buffer->source = NULL;
    buffer->head = buffer->count = 0;
    buffer->dropped = false;
    pthread_mutex_unlock(&buffer->lock);
    return generation;
}

static inline bool ISHTerminalBind(ISHTerminalOutput *buffer, uint64_t generation, const void *source) {
    pthread_mutex_lock(&buffer->lock);
    bool currentSession = generation == buffer->generation;
    if (currentSession) buffer->source = source;
    pthread_mutex_unlock(&buffer->lock);
    return currentSession;
}

static inline bool ISHTerminalCurrent(ISHTerminalOutput *buffer, uint64_t generation) {
    pthread_mutex_lock(&buffer->lock);
    bool matches = generation == buffer->generation;
    pthread_mutex_unlock(&buffer->lock);
    return matches;
}

// Only the empty-to-nonempty transition schedules a drain. During a flood
// overwrite the oldest bytes, without moving the retained 4 MiB for each write.
static inline bool ISHTerminalAppend(ISHTerminalOutput *buffer, const void *source, const void *data, size_t length) {
    if (length == 0) return false;
    const uint8_t *bytes = data;
    const size_t capacity = ISHTerminalOutputCapacity;
    pthread_mutex_lock(&buffer->lock);
    if (!source || source != buffer->source) {
        pthread_mutex_unlock(&buffer->lock);
        return false;
    }
    bool wake = buffer->count == 0;
    if (length > capacity - buffer->count) buffer->dropped = true;
    if (length >= capacity) {
        memcpy(buffer->bytes, bytes + (length - capacity), capacity);
        buffer->head = 0;
        buffer->count = capacity;
    } else {
        size_t tail = (buffer->head + buffer->count) % capacity;
        size_t first = length < capacity - tail ? length : capacity - tail;
        memcpy(buffer->bytes + tail, bytes, first);
        if (first < length) memcpy(buffer->bytes, bytes + first, length - first);
        buffer->count += length;
        if (buffer->count > capacity) {
            buffer->head = (tail + length) % capacity;
            buffer->count = capacity;
        }
    }
    pthread_mutex_unlock(&buffer->lock);
    return wake;
}

// When more is true the consumer owns the next wakeup. Otherwise a producer
// will schedule it. Never call the emulator or post notifications under lock.
static inline size_t ISHTerminalTake(ISHTerminalOutput *buffer, uint8_t *bytes,
                                     size_t limit, bool *more, uint64_t *generation,
                                     bool *dropped) {
    const size_t capacity = ISHTerminalOutputCapacity;
    pthread_mutex_lock(&buffer->lock);
    size_t n = buffer->count < limit ? buffer->count : limit;
    *generation = buffer->generation;
    *dropped = buffer->dropped && n != 0;
    if (n) buffer->dropped = false;
    size_t first = n < capacity - buffer->head ? n : capacity - buffer->head;
    memcpy(bytes, buffer->bytes + buffer->head, first);
    if (first < n) memcpy(bytes + first, buffer->bytes, n - first);
    buffer->count -= n;
    *more = buffer->count != 0;
    buffer->head = *more ? (buffer->head + n) % capacity : 0;
    pthread_mutex_unlock(&buffer->lock);
    return n;
}
