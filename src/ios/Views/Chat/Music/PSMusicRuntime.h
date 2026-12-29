// Runtime support for the encrypted names used by the experimental music
// bridge. The generated table stores only ciphertext and a per-entry seed;
// plaintext exists only on the stack while a name is decoded.
#pragma once

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <stdint.h>
#include <string.h>

#define PSM_SECRET_MAX_LENGTH 96
#define PSM_CAST_IMP(type, value) ((type)(void *)(value))
#define PSM_RETURNS_RETAINED __attribute__((ns_returns_retained))
#define PSM_CONSUMED __attribute__((ns_consumed))

typedef struct {
    const uint8_t *cipher;
    uint32_t length;
    uint32_t seed;
} PSMHiddenBlob;

static inline __attribute__((noinline, unused)) uint32_t PSMHiddenNext(uint32_t *state) {
    uint32_t x = *state;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    *state = x;
    return x;
}

// Kept out of line so the compiler cannot fold the ciphertext back into a
// plaintext literal in the final image.
static inline __attribute__((noinline, unused)) uint8_t *PSMHiddenBytes(const PSMHiddenBlob *blob,
                                                                         uint8_t *clear) {
    if (!blob || !blob->cipher || !clear || blob->length == 0 ||
        blob->length > PSM_SECRET_MAX_LENGTH) return NULL;
    uint32_t state = blob->seed ? blob->seed : 0xA5A5A5A5u;
    for (uint32_t i = 0; i < blob->length; i++) {
        uint32_t stream = PSMHiddenNext(&state);
        clear[i] = (uint8_t)(blob->cipher[i] ^ (uint8_t)(stream >> 24));
    }
    clear[blob->length] = 0;
    return clear;
}

static inline __attribute__((noinline, unused)) void PSMHiddenWipe(uint8_t *bytes, uint32_t length) {
    if (!bytes) return;
    volatile uint8_t *cursor = bytes;
    for (uint32_t i = 0; i <= length; i++) cursor[i] = 0;
}

static inline __attribute__((noinline, unused)) NSString *PSMHiddenDecode(const PSMHiddenBlob *blob) {
    uint8_t clear[PSM_SECRET_MAX_LENGTH + 1];
    if (!PSMHiddenBytes(blob, clear)) return nil;
    NSString *value = [[NSString alloc] initWithBytes:clear length:blob->length encoding:NSUTF8StringEncoding];
    PSMHiddenWipe(clear, blob->length);
    return value;
}

static inline __attribute__((noinline, unused)) SEL PSMHiddenSelector(const PSMHiddenBlob *blob) {
    NSString *value = PSMHiddenDecode(blob);
    return value.length ? sel_registerName(value.UTF8String) : NULL;
}

static inline __attribute__((noinline, unused)) Class PSMHiddenClass(const PSMHiddenBlob *blob) {
    NSString *value = PSMHiddenDecode(blob);
    return value.length ? objc_lookUpClass(value.UTF8String) : Nil;
}

static inline __attribute__((unused)) Class PSMClassNamed(NSString *name) {
    if (!name.length) return Nil;
    const char *utf8 = name.UTF8String;
    return utf8 ? objc_lookUpClass(utf8) : Nil;
}

// Validates a method signature against the compact type list used at the call
// sites (return type followed by argument types, with '?' meaning a block).
static inline BOOL PSMSignatureMatches(NSMethodSignature *signature, const char *types) {
    if (!signature || !types || !types[0] || !signature.methodReturnType ||
        signature.methodReturnType[0] != types[0] ||
        signature.numberOfArguments != strlen(types) + 1) return NO;
    for (NSUInteger i = 1; types[i]; i++) {
        const char *actual = [signature getArgumentTypeAtIndex:i + 1];
        if (!actual) return NO;
        if (types[i] == '?') {
            if (strcmp(actual, "@?")) return NO;
        } else if (actual[0] != types[i] || actual[1]) {
            return NO;
        }
    }
    return YES;
}

static inline BOOL PSMSupports(id target, SEL selector, const char *types) {
    if (!target || !selector || ![target respondsToSelector:selector]) return NO;
    return PSMSignatureMatches([target methodSignatureForSelector:selector], types);
}

// Validates an instance method on a class without allocating an instance.
static inline BOOL PSMSupportsInstance(Class cls, SEL selector, const char *types) {
    if (!cls || !selector || ![(id)cls instancesRespondToSelector:selector]) return NO;
    return PSMSignatureMatches([cls instanceMethodSignatureForSelector:selector], types);
}

// class_getMethodImplementation also returns the forwarding IMP for methods a
// class handles through message forwarding.
static inline IMP PSMIMP(id receiver, SEL selector) {
    if (!receiver || !selector) return NULL;
    Class cls = object_getClass(receiver);
    return cls ? class_getMethodImplementation(cls, selector) : NULL;
}

static inline IMP PSMInstanceIMP(Class cls, SEL selector) {
    if (!cls || !selector) return NULL;
    return class_getMethodImplementation(cls, selector);
}

// Calls that return an unretained object or scalar report success separately,
// so a missing implementation can never be mistaken for a legitimate default.
static inline BOOL PSMSendId(id target, SEL selector, id __autoreleasing *result) {
    if (!result) return NO;
    *result = nil;
    IMP raw = PSMIMP(target, selector);
    if (!raw) return NO;
    id (*call)(id, SEL) = PSM_CAST_IMP(id (*)(id, SEL), raw);
    *result = call(target, selector);
    return YES;
}

static inline BOOL PSMSendIdId(id target, SEL selector, id argument, id __autoreleasing *result) {
    if (!result) return NO;
    *result = nil;
    IMP raw = PSMIMP(target, selector);
    if (!raw) return NO;
    id (*call)(id, SEL, id) = PSM_CAST_IMP(id (*)(id, SEL, id), raw);
    *result = call(target, selector, argument);
    return YES;
}

static inline BOOL PSMSendIdIdLongLong(id target, SEL selector, id argument, long long value,
                                        id __autoreleasing *result) {
    if (!result) return NO;
    *result = nil;
    IMP raw = PSMIMP(target, selector);
    if (!raw) return NO;
    id (*call)(id, SEL, id, long long) =
        PSM_CAST_IMP(id (*)(id, SEL, id, long long), raw);
    *result = call(target, selector, argument, value);
    return YES;
}

static inline BOOL PSMSendBool(id target, SEL selector, BOOL *result) {
    if (!result) return NO;
    *result = NO;
    IMP raw = PSMIMP(target, selector);
    if (!raw) return NO;
    BOOL (*call)(id, SEL) = PSM_CAST_IMP(BOOL (*)(id, SEL), raw);
    *result = call(target, selector);
    return YES;
}

static inline BOOL PSMSendLongLong(id target, SEL selector, long long *result) {
    if (!result) return NO;
    *result = 0;
    IMP raw = PSMIMP(target, selector);
    if (!raw) return NO;
    long long (*call)(id, SEL) = PSM_CAST_IMP(long long (*)(id, SEL), raw);
    *result = call(target, selector);
    return YES;
}

static inline BOOL PSMSendLongLongLongLong(id target, SEL selector, long long argument,
                                             long long *result) {
    if (!result) return NO;
    *result = 0;
    IMP raw = PSMIMP(target, selector);
    if (!raw) return NO;
    long long (*call)(id, SEL, long long) =
        PSM_CAST_IMP(long long (*)(id, SEL, long long), raw);
    *result = call(target, selector, argument);
    return YES;
}

static inline BOOL PSMSendVoid(id target, SEL selector) {
    IMP raw = PSMIMP(target, selector);
    if (!raw) return NO;
    void (*call)(id, SEL) = PSM_CAST_IMP(void (*)(id, SEL), raw);
    call(target, selector);
    return YES;
}

static inline BOOL PSMSendVoidId(id target, SEL selector, id argument) {
    IMP raw = PSMIMP(target, selector);
    if (!raw) return NO;
    void (*call)(id, SEL, id) = PSM_CAST_IMP(void (*)(id, SEL, id), raw);
    call(target, selector, argument);
    return YES;
}

static inline BOOL PSMSendVoidLongLong(id target, SEL selector, long long argument) {
    IMP raw = PSMIMP(target, selector);
    if (!raw) return NO;
    void (*call)(id, SEL, long long) = PSM_CAST_IMP(void (*)(id, SEL, long long), raw);
    call(target, selector, argument);
    return YES;
}

static inline BOOL PSMSendVoidBool(id target, SEL selector, BOOL argument) {
    IMP raw = PSMIMP(target, selector);
    if (!raw) return NO;
    void (*call)(id, SEL, BOOL) = PSM_CAST_IMP(void (*)(id, SEL, BOOL), raw);
    call(target, selector, argument);
    return YES;
}

static inline BOOL PSMSendVoidIdId(id target, SEL selector, id first, id second) {
    IMP raw = PSMIMP(target, selector);
    if (!raw) return NO;
    void (*call)(id, SEL, id, id) =
        PSM_CAST_IMP(void (*)(id, SEL, id, id), raw);
    call(target, selector, first, second);
    return YES;
}

// new-family methods return a +1 object. The return attribute gives ARC the
// exact ownership contract of the underlying method.
static inline id PSMSendNewBlock(id target, SEL selector, void (^block)(void)) PSM_RETURNS_RETAINED {
    IMP raw = PSMIMP(target, selector);
    if (!raw) return nil;
    typedef id (*PSMNewBlockIMP)(id, SEL, void (^)(void)) PSM_RETURNS_RETAINED;
    PSMNewBlockIMP call = PSM_CAST_IMP(PSMNewBlockIMP, raw);
    return call(target, selector, block);
}

static inline id PSMSendNewTwoBlocks(id target, SEL selector, void (^first)(void),
                                      void (^second)(void)) PSM_RETURNS_RETAINED {
    IMP raw = PSMIMP(target, selector);
    if (!raw) return nil;
    typedef id (*PSMNewTwoBlocksIMP)(id, SEL, void (^)(void), void (^)(void)) PSM_RETURNS_RETAINED;
    PSMNewTwoBlocksIMP call = PSM_CAST_IMP(PSMNewTwoBlocksIMP, raw);
    return call(target, selector, first, second);
}

// Instance init-family methods consume self and return a +1 object. Validate
// the method before allocating so an exception in validation cannot leak an
// uninitialized allocation.
static inline id PSMCreateWithObject(Class cls, SEL selector, const char *types, id argument)
    PSM_RETURNS_RETAINED {
    if (!PSMSupportsInstance(cls, selector, types)) return nil;
    IMP raw = PSMInstanceIMP(cls, selector);
    if (!raw) return nil;
    typedef id (*PSMInitOneIMP)(PSM_CONSUMED id, SEL, id) PSM_RETURNS_RETAINED;
    PSMInitOneIMP initialize = PSM_CAST_IMP(PSMInitOneIMP, raw);
    id allocated = [(id)cls alloc];
    if (!allocated) return nil;
    return initialize(allocated, selector, argument);
}

static inline id PSMCreateWithTwoObjects(Class cls, SEL selector, const char *types, id first,
                                          id second) PSM_RETURNS_RETAINED {
    if (!PSMSupportsInstance(cls, selector, types)) return nil;
    IMP raw = PSMInstanceIMP(cls, selector);
    if (!raw) return nil;
    typedef id (*PSMInitTwoIMP)(PSM_CONSUMED id, SEL, id, id) PSM_RETURNS_RETAINED;
    PSMInitTwoIMP initialize = PSM_CAST_IMP(PSMInitTwoIMP, raw);
    id allocated = [(id)cls alloc];
    if (!allocated) return nil;
    return initialize(allocated, selector, first, second);
}

static inline id PSMCreateWithObjectAndBlock(Class cls, SEL selector, const char *types, id argument,
                                              void (^block)(id)) PSM_RETURNS_RETAINED {
    if (!PSMSupportsInstance(cls, selector, types)) return nil;
    IMP raw = PSMInstanceIMP(cls, selector);
    if (!raw) return nil;
    typedef id (*PSMInitBlockIMP)(PSM_CONSUMED id, SEL, id, void (^)(id)) PSM_RETURNS_RETAINED;
    PSMInitBlockIMP initialize = PSM_CAST_IMP(PSMInitBlockIMP, raw);
    id allocated = [(id)cls alloc];
    if (!allocated) return nil;
    return initialize(allocated, selector, argument, block);
}
