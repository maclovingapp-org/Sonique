#include "SoniqueAURender.h"

#include <Block.h>
#include <mach/mach.h>
#include <mach/semaphore.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

// Mirrors of AudioToolbox's AURenderPullInputBlock / AURenderBlock (declared only for
// Objective-C in the SDK). NSInteger is `long` on every supported (64-bit) architecture.
typedef int32_t (^SQPullInputBlock)(uint32_t *actionFlags, const AudioTimeStamp *timestamp,
                                    uint32_t frameCount, long inputBusNumber, AudioBufferList *inputData);
typedef int32_t (^SQRenderBlock)(uint32_t *actionFlags, const AudioTimeStamp *timestamp,
                                 uint32_t frameCount, long outputBusNumber, AudioBufferList *outputData,
                                 SQPullInputBlock _Nullable pullInputBlock);

struct SQAURenderContext {
    SQRenderBlock render;
    SQPullInputBlock _Nullable pull;
    AudioBufferList *outputList;
    float *outputStorage;   // unitOutputChannels * maxFrames
    float *inputStorage;    // max(unitInputChannels, 1) * maxFrames
    float *dryRing;         // hostChannels * ringCapacity
    uint32_t hostChannels;
    uint32_t unitInputChannels;
    uint32_t unitOutputChannels;
    uint32_t maxFrames;
    uint32_t ringCapacity;
    uint32_t ringMask;
    uint32_t ringWrite;
    _Atomic uint32_t latency;
    _Atomic bool invalidated;
    uint32_t maxLatency;
    AudioTimeStamp timestamp;
    // Valid only during a render call: the host buffers and the slice being rendered.
    float *const *currentChannels;
    uint32_t currentChannelCount;
    uint32_t currentOffset;
    uint32_t currentFrames;
};

enum { SQInstanceInvalidated = -66749 }; // kAudioComponentErr_InstanceInvalidated

static semaphore_t SQInvalidationSemaphore;
static pthread_once_t SQInvalidationOnce = PTHREAD_ONCE_INIT;

static void SQInvalidationInit(void) {
    semaphore_create(mach_task_self(), &SQInvalidationSemaphore, SYNC_POLICY_FIFO, 0);
}

void SQAUInvalidationWait(void) {
    pthread_once(&SQInvalidationOnce, SQInvalidationInit);
    semaphore_wait(SQInvalidationSemaphore);
}

void SQAUInvalidationSignal(void) {
    pthread_once(&SQInvalidationOnce, SQInvalidationInit);
    semaphore_signal(SQInvalidationSemaphore);
}

bool SQAURenderContextIsInvalidated(SQAURenderContext *ctx) {
    return atomic_load_explicit(&ctx->invalidated, memory_order_acquire);
}

void SQAURenderContextMarkInvalidated(SQAURenderContext *ctx) {
    atomic_store_explicit(&ctx->invalidated, true, memory_order_release);
}

static void *SQCalloc(size_t count, size_t size) {
    return calloc(count == 0 ? 1 : count, size);
}

/// Serves the unit's input pull from the host's planar buffers for the current slice.
static int32_t SQPullInput(SQAURenderContext *ctx, uint32_t frameCount, AudioBufferList *data) {
    const uint32_t available = frameCount < ctx->currentFrames ? frameCount : ctx->currentFrames;
    const uint32_t hostCount = ctx->currentChannelCount;
    const uint32_t byteSize = (uint32_t)(sizeof(float) * frameCount);
    if (frameCount > ctx->maxFrames) {
        return -10874; // kAudioUnitErr_TooManyFramesToProcess
    }
    for (uint32_t b = 0; b < data->mNumberBuffers; b++) {
        AudioBuffer *buffer = &data->mBuffers[b];
        // Fill the caller's buffer directly; supply our own storage only when it passed none.
        float *dst = buffer->mData;
        if (dst == NULL) {
            const uint32_t storageIndex = b < ctx->unitInputChannels ? b : 0;
            dst = ctx->inputStorage + (size_t)storageIndex * ctx->maxFrames;
            buffer->mData = dst;
        }
        if (hostCount == 0) {
            memset(dst, 0, sizeof(float) * frameCount);
        } else if (data->mNumberBuffers == 1 && hostCount > 1) {
            // Mono unit fed by a multichannel host: average the channels.
            const float scale = 1.0f / (float)hostCount;
            for (uint32_t i = 0; i < available; i++) {
                float sum = 0;
                for (uint32_t c = 0; c < hostCount; c++) {
                    sum += ctx->currentChannels[c][ctx->currentOffset + i];
                }
                dst[i] = sum * scale;
            }
        } else {
            const uint32_t src = b < hostCount ? b : hostCount - 1;
            memcpy(dst, ctx->currentChannels[src] + ctx->currentOffset, sizeof(float) * available);
        }
        if (available < frameCount) {
            memset(dst + available, 0, sizeof(float) * (frameCount - available));
        }
        // The caller already sized the buffer for `frameCount`; only correct it when it differs
        // (some out-of-process clients share the list header between instances).
        if (buffer->mDataByteSize != byteSize) {
            buffer->mDataByteSize = byteSize;
        }
    }
    return 0;
}

SQAURenderContext *SQAURenderContextCreate(const void *renderBlock, uint32_t hostChannels,
                                           uint32_t unitInputChannels, uint32_t unitOutputChannels,
                                           uint32_t maxFrames, uint32_t maxLatency) {
    if (maxFrames == 0 || unitOutputChannels == 0) {
        return NULL;
    }
    SQAURenderContext *ctx = SQCalloc(1, sizeof(SQAURenderContext));
    if (ctx == NULL) {
        return NULL;
    }
    ctx->hostChannels = hostChannels;
    ctx->unitInputChannels = unitInputChannels;
    ctx->unitOutputChannels = unitOutputChannels;
    ctx->maxFrames = maxFrames;
    ctx->maxLatency = maxLatency;
    uint32_t capacity = 1;
    while (capacity < maxLatency + maxFrames + 1) {
        capacity <<= 1;
    }
    ctx->ringCapacity = capacity;
    ctx->ringMask = capacity - 1;

    size_t listSize = sizeof(AudioBufferList) + sizeof(AudioBuffer) * (unitOutputChannels - 1);
    ctx->outputList = SQCalloc(1, listSize);
    ctx->outputStorage = SQCalloc((size_t)unitOutputChannels * maxFrames, sizeof(float));
    ctx->inputStorage = SQCalloc((size_t)(unitInputChannels > 0 ? unitInputChannels : 1) * maxFrames, sizeof(float));
    ctx->dryRing = SQCalloc((size_t)hostChannels * capacity, sizeof(float));
    if (ctx->outputList == NULL || ctx->outputStorage == NULL || ctx->inputStorage == NULL || ctx->dryRing == NULL) {
        free(ctx->outputList);
        free(ctx->outputStorage);
        free(ctx->inputStorage);
        free(ctx->dryRing);
        free(ctx);
        return NULL;
    }
    ctx->outputList->mNumberBuffers = unitOutputChannels;
    ctx->render = Block_copy((SQRenderBlock)renderBlock);
    if (unitInputChannels > 0) {
        SQAURenderContext *captured = ctx;
        ctx->pull = Block_copy(^int32_t(uint32_t *flags, const AudioTimeStamp *ts, uint32_t frames, long bus, AudioBufferList *data) {
            (void)flags;
            (void)ts;
            (void)bus;
            return SQPullInput(captured, frames, data);
        });
    }
    atomic_store_explicit(&ctx->latency, 0, memory_order_relaxed);
    atomic_store_explicit(&ctx->invalidated, false, memory_order_relaxed);
    pthread_once(&SQInvalidationOnce, SQInvalidationInit);
    ctx->timestamp.mFlags = kAudioTimeStampSampleTimeValid;
    return ctx;
}

void SQAURenderContextDestroy(SQAURenderContext *ctx) {
    Block_release(ctx->render);
    if (ctx->pull != NULL) {
        Block_release(ctx->pull);
    }
    free(ctx->outputList);
    free(ctx->outputStorage);
    free(ctx->inputStorage);
    free(ctx->dryRing);
    free(ctx);
}

void SQAURenderContextSetLatency(SQAURenderContext *ctx, uint32_t latencyFrames) {
    uint32_t clamped = latencyFrames < ctx->maxLatency ? latencyFrames : ctx->maxLatency;
    atomic_store_explicit(&ctx->latency, clamped, memory_order_relaxed);
}

void SQAURenderContextReset(SQAURenderContext *ctx) {
    memset(ctx->dryRing, 0, sizeof(float) * (size_t)ctx->hostChannels * ctx->ringCapacity);
    ctx->ringWrite = 0;
    ctx->timestamp.mSampleTime = 0;
}

/// Writes the slice into the dry ring, then (when `emit`) replaces it with the delayed signal.
static void SQDryPath(SQAURenderContext *ctx, float *const *channels, uint32_t count, uint32_t offset,
                      uint32_t frames, bool emit) {
    const uint32_t latency = atomic_load_explicit(&ctx->latency, memory_order_relaxed);
    const uint32_t start = ctx->ringWrite;
    const uint32_t n = count < ctx->hostChannels ? count : ctx->hostChannels;
    for (uint32_t c = 0; c < n; c++) {
        float *ring = ctx->dryRing + (size_t)c * ctx->ringCapacity;
        float *io = channels[c] + offset;
        for (uint32_t i = 0; i < frames; i++) {
            ring[(start + i) & ctx->ringMask] = io[i];
        }
        if (emit) {
            for (uint32_t i = 0; i < frames; i++) {
                io[i] = ring[(start + i - latency) & ctx->ringMask];
            }
        }
    }
    ctx->ringWrite = (start + frames) & ctx->ringMask;
}

int32_t SQAURenderProcess(SQAURenderContext *ctx, float *const *channels, uint32_t channelCount,
                          uint32_t frameCount, SQAURenderMode mode) {
    int32_t firstError = 0;
    uint32_t offset = 0;
    if (atomic_load_explicit(&ctx->invalidated, memory_order_relaxed)) {
        mode = SQAURenderModeDry;
    }
    while (offset < frameCount) {
        const uint32_t remaining = frameCount - offset;
        const uint32_t n = remaining < ctx->maxFrames ? remaining : ctx->maxFrames;
        bool rendered = false;
        if (mode == SQAURenderModeProcess) {
            ctx->currentChannels = channels;
            ctx->currentChannelCount = channelCount;
            ctx->currentOffset = offset;
            ctx->currentFrames = n;
            for (uint32_t b = 0; b < ctx->unitOutputChannels; b++) {
                AudioBuffer *buffer = &ctx->outputList->mBuffers[b];
                buffer->mNumberChannels = 1;
                buffer->mData = ctx->outputStorage + (size_t)b * ctx->maxFrames;
                buffer->mDataByteSize = (uint32_t)(sizeof(float) * n);
            }
            uint32_t flags = 0;
            int32_t status = ctx->render(&flags, &ctx->timestamp, n, 0, ctx->outputList, ctx->pull);
            if (status == 0) {
                // Keep the dry line primed so switching to bypass is seamless.
                SQDryPath(ctx, channels, channelCount, offset, n, false);
                for (uint32_t c = 0; c < channelCount; c++) {
                    const uint32_t src = c < ctx->unitOutputChannels ? c : ctx->unitOutputChannels - 1;
                    const float *out = ctx->outputList->mBuffers[src].mData;
                    if (out == NULL) {
                        memset(channels[c] + offset, 0, sizeof(float) * n);
                    } else {
                        memcpy(channels[c] + offset, out, sizeof(float) * n);
                    }
                }
                rendered = true;
            } else {
                if (firstError == 0) {
                    firstError = status;
                }
                if (status == SQInstanceInvalidated) {
                    // The unit's process is gone: stop calling it and wake the watcher once.
                    mode = SQAURenderModeDry;
                    bool expected = false;
                    if (atomic_compare_exchange_strong(&ctx->invalidated, &expected, true)) {
                        semaphore_signal(SQInvalidationSemaphore);
                    }
                }
            }
        }
        if (!rendered) {
            SQDryPath(ctx, channels, channelCount, offset, n, true);
        }
        ctx->timestamp.mSampleTime += n;
        offset += n;
    }
    return firstError;
}
