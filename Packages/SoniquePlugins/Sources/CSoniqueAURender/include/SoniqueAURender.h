// Real-time render trampoline for hosted Audio Units.
//
// Everything reachable from `SQAURenderProcess` is plain C: no Objective-C messaging, no
// Swift ARC, no allocation, no locks. The context owns preallocated buffers, a retained copy of
// the unit's `AURenderBlock`, and a pull-input block created once at construction time.

#ifndef SONIQUE_AU_RENDER_H
#define SONIQUE_AU_RENDER_H

#include <CoreAudioTypes/CoreAudioTypes.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#pragma clang assume_nonnull begin

/// Opaque render context. Create/destroy off the audio thread only.
typedef struct SQAURenderContext SQAURenderContext;

/// Rendering outcome of one `SQAURenderProcess` call.
typedef enum SQAURenderMode : int32_t {
    /// Render through the Audio Unit.
    SQAURenderModeProcess = 0,
    /// Output the input delayed by the reported latency (bypass / failed unit).
    SQAURenderModeDry = 1,
} SQAURenderMode;

/// Creates a context.
///
/// - Parameters:
///   - renderBlock: the unit's `AURenderBlock` as an Objective-C object pointer (retained by the context).
///   - hostChannels: planar channel count the host passes to `SQAURenderProcess`.
///   - unitInputChannels: channel count of the unit's input bus 0 (0 for generators / no input).
///   - unitOutputChannels: channel count of the unit's output bus 0 (≥ 1).
///   - maxFrames: largest slice the unit accepts (`maximumFramesToRender`).
///   - maxLatency: largest latency (frames) the dry path can compensate.
/// - Returns: NULL when allocation fails.
SQAURenderContext *_Nullable SQAURenderContextCreate(const void *renderBlock,
                                                      uint32_t hostChannels,
                                                      uint32_t unitInputChannels,
                                                      uint32_t unitOutputChannels,
                                                      uint32_t maxFrames,
                                                      uint32_t maxLatency);

/// Releases the render block and all buffers.
void SQAURenderContextDestroy(SQAURenderContext *context);

/// Publishes the latency (frames) the dry path delays by. Safe from any thread.
void SQAURenderContextSetLatency(SQAURenderContext *context, uint32_t latencyFrames);

/// Clears the dry delay line and rewinds the timestamp. Call while not rendering.
void SQAURenderContextReset(SQAURenderContext *context);

/// True once the unit's render returned `kAudioComponentErr_InstanceInvalidated` (its process
/// crashed or the connection dropped). The context then only produces the dry signal.
bool SQAURenderContextIsInvalidated(SQAURenderContext *context);

/// Marks the context invalidated (e.g. from a non-real-time detection path).
void SQAURenderContextMarkInvalidated(SQAURenderContext *context);

/// Blocks the calling (watcher) thread until some render context detects an invalidation.
/// The audio thread wakes it with a Mach semaphore signal: no allocation, no locks.
void SQAUInvalidationWait(void);

/// Wakes `SQAUInvalidationWait` (used by tests and non-real-time detection).
void SQAUInvalidationSignal(void);

/// Processes `frameCount` frames in place on the host's planar buffers. Real-time safe.
///
/// Input is read from `channels`, the unit's output is written back to `channels`. Frame counts
/// larger than `maxFrames` are rendered in slices. When the unit returns an error the slice is
/// replaced by the latency-matched dry signal and the first error status is returned.
int32_t SQAURenderProcess(SQAURenderContext *context,
                          float *_Nonnull const *_Nonnull channels,
                          uint32_t channelCount,
                          uint32_t frameCount,
                          SQAURenderMode mode);

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif

#endif
