# SoniqueAudio — the real-time engine

`Packages/SoniqueAudio` plays, records, monitors, meters and mixes down a `Project`.
The UI talks to one main-actor facade, `AudioEngine`; everything time-critical runs on
Core Audio's I/O threads against immutable data published without locks.

## Why AUHAL (not AVAudioEngine)

Two independent **AUHAL** units — one output, one input — so the input and output devices
can differ (the classic "aggregate" problem is handled by us), and so we own the render
callback outright. AVAudioEngine's manual rendering / source nodes run inside an engine graph
with Objective-C dispatch and internal locking that we cannot audit, which makes the
"no allocation, no lock, no ARC" contract unprovable. With AUHAL the callback is a C function
that calls straight into `EngineCore.renderOutput`.

* Output unit: client format = Float32 planar, **project** sample rate, ≤ 2 channels. AUHAL's
  built-in converter handles a device running at another rate; mono devices get (L+R)/2.
* Input unit: client format = Float32 planar at the **device** input rate (AUHAL input cannot
  convert). The recording writer converts to the project rate off the audio thread
  (`SincResampler`, high quality); monitoring converts in the output callback with the
  real-time varispeed and **drift compensation** (the ratio is nudged ±0.5 % to hold the
  input→output ring at its target fill, so separate clocks never over/underrun).

## Threads

| Thread | Work | Wakes when idle? |
|---|---|---|
| Main actor | `AudioEngine` facade, device/permission handling | — |
| Output I/O (Core Audio) | `EngineCore.renderOutput` | no — the output unit is **stopped** when nothing plays, records, monitors or previews |
| Input I/O (Core Audio) | `InputCore.renderInput` → meters, capture ring, monitor ring | no — the input device is **closed** unless recording/monitoring/measuring |
| Snapshot builder (serial queue) | `SnapshotBuilder.build`, publish, reclaim | only on edits |
| Recording writer (`.userInteractive`) | capture ring → `SequenceWriter`s, commits every N s | only while recording |
| Metering | LUFS / true peak / correlation / vectorscope | only while the output runs |
| Prefetch | `madvise(WILLNEED)` 2–10 s ahead | only while playing |
| Poll task (main, ~30 Hz) | auto-stop, countdown, preview end, dropout notices | only while transport/preview active |

No periodic timer exists while the engine is idle, so it is App Nap friendly; recording
holds a `ProcessInfo` activity (`userInitiated`, idle-sleep disabled) until it stops.

## Render snapshot (§4.1)

`SnapshotBuilder` turns `Project` + `BlockStore` into a `RenderSnapshot`:

* An **arena** of plain-old-data structs (`SnapshotRT`, `TrackRender`, `ClipRender`,
  `RenderRegion`, `SpanList`, `EnvelopeTable`, `EffectSlot`). They contain only numbers, raw
  pointers into the arena / mmapped blocks, and `unowned(unsafe)` object references — so
  reading them never touches reference counts, allocates, or boxes existentials.
* Strong references to everything the arena points at: mapped `SampleBlock`s, effect
  processors, delay lines, track runtimes. The snapshot is therefore self-contained.
* Per track: effective audibility (mute always wins; solo **additive** = every soloed track,
  **exclusive** = first soloed track), fader × pan/fold gains per channel, clips, resolved
  overlap regions, effect chain, plugin-delay-compensation delay, monitor input mapping.
* Pan law: mono tracks use constant power, θ = (pan+1)·π/4, L = cos θ, R = sin θ (−3 dB
  centre). Stereo/multichannel tracks use constant-power *balance* (the same law × √2, capped
  at 1: centre is unity). N→stereo fold uses SMPTE order, centre/surrounds at −3 dB, LFE dropped.
* Clips: timeline start/end in samples; if `clip.hasValidCache(projectRate:)` the render cache
  is read trim-adjusted (cache index at the clip start = (start − sourceStart)·rate), otherwise
  the raw source plays at 1× from the clip start, truncated to the clip duration
  ("position-correct" until the stretch/pitch/rate cache is ready).
* Gain: `ClipGain`/`EnvelopeTable` replicate `Clip.gain(at:)` and `Envelope.value(at:)`
  operation-for-operation, so rendered gain is **bit-identical** to the model (tested).
* Overlaps (`OverlapResolver`): later clips are on top. A lower clip is hidden where a higher
  clip covers it, unless the higher clip has `crossfadeOverlaps` and the overlap is partial;
  then both play across the overlap with an equal-power (sin/cos) crossfade. A clip entirely
  inside another is always topmost-wins.
* Effects: created through the injected `RealtimeEffectFactory` (default:
  `EffectRegistry.descriptor(id:)?.makeRealtime`; the app can return Audio Unit wrappers).
  Processors are **reused** across rebuilds while the instance ID and structure (effect ID,
  AU type/subtype/manufacturer, channels, rate, max frames) are unchanged — only
  `setParameters` is called — so reverb tails and filter states survive edits. Disabled
  effects keep their processor (reset when re-enabled). Wet/dry mixes against a dry path
  delayed by the effect's latency.
* Plugin delay compensation: each track's chain latency is summed; shorter chains get a
  compensation delay up to the longest. `totalLatency` = longest track chain + master chain;
  the playhead display subtracts it and offline mixdown drops it.

### Publishing and reclamation (lock-free, RT never releases)

`RealtimeExchange` holds the current snapshot's view pointer in an `Atomic<Int>`. Publishing is
an atomic swap; the old owner moves to a retired list. Each cycle the render thread
*acknowledges* the pointer it is about to use (`inUse`, sequentially consistent store, then
re-validates `current`), and clears it at the end of the cycle. The builder frees every retired
owner whose pointer differs from `inUse`; if the audio thread still holds one, a one-shot retry
is scheduled 20 ms later (not a periodic timer). The audio thread never releases, frees or waits.
The same exchange publishes the preview source and the input bridge.

Snapshot builds are coalesced: a burst of edits (dragging a fader) builds once per build time.
Fader/pan changes are ramped over one block in the callback (no zipper noise).

### Sample data

Blocks are mmapped (`SampleBlock`); span lists expose raw `UnsafePointer<Float>` into them and
the mixer mixes straight from the mapping (zero copy). Instead of per-clip ring buffers, a
prefetch thread calls `SampleBlock.willNeed` (`madvise(MADV_WILLNEED)`) for every span audible
in the next 2–10 s (horizon = memory budget ÷ bytes per second: 256 MB, 128 MB on ≤ 8 GB Macs),
so the kernel pages data in asynchronously and the callback touches resident pages.
`DispatchSource.makeMemoryPressureSource` shrinks the budget (¼ on warning, ⅛ on critical) and
trims the block-mapping caches of the builder and the `BlockStore`.

## The render path

```
EngineCore.renderOutput (AUHAL render callback)
 ├─ drain SPSC command queue (play plans, pause, seek, speed, scrub)
 ├─ acquire snapshot / input bridge / preview (hazard acknowledgements)
 ├─ InputBridge.pull → monitor frames (rate conversion + drift compensation)
 ├─ RenderPipeline.render (shared with MixdownRenderer)
 │   ├─ TransportRT.nextRun — segments, loop, cut preview, auto-stop at end (+ latency)
 │   ├─ TimelineMixer.render: clips → track buses (+ monitored input) → RT chain (bypass,
 │   │   wet/dry) → PDC → fader/pan/fold → stereo bus → master chain → master gain
 │   ├─ Metronome clicks, recording passes only (bar grid, accented downbeat; count-in anchored at the record point)
 │   └─ speed stage when speed ≠ 1, scrubbing, or a time track exists
 ├─ + preview, + software playthrough
 ├─ master meters, metering ring → metering thread
 └─ device channels, playhead publish (seqlock), CPU load
```

* **Time track and play-at-speed**: the timeline is rendered at the project rate and converted
  to output time by the speed stage, `PlaybackSpeedProcessor` (default `VarispeedProcessor`:
  the `SincResampler` kernel design — Kaiser-windowed sinc, 8 zero crossings, 256 phases — but
  pull-driven and preallocated, because `SincResampler`'s array-based push API allocates).
  Separate kernel tables lower the cutoff for speeds up to 4×. The time-track speed is
  evaluated once per 32-sample output cell. A pitch-preserving stretcher can be plugged in via
  `AudioEngine.speedProcessor`. Scrubbing uses the same stage with signed velocity (backwards
  renders reversed blocks); seek mode plays at 1× and jumps to the pointer.
* **Determinism**: everything is element-wise or sample-serial with gains computed from the
  absolute sample index. vDSP's multiply-accumulate splits vectors into bodies and tails with
  different rounding, so the accumulate kernels are plain Swift loops with one fused
  multiply-add per sample (`MixKernels`; they vectorize to `fmla`). Result: identical output
  across runs, callback block sizes, and between the live callback and `MixdownRenderer`.
* **Real-time rules**: no allocation (verified by test), no locks, no logging; objects are
  reached through `unowned(unsafe)` or `Unmanaged._withUnsafeGuaranteedRef`. Loops on the
  audio thread use `RTRange` because `for i in 0..<n` runs through an unspecialized standard
  library read coroutine in debug builds that heap-allocates per iteration.

## Recording (§3.6)

1. `startRecording` checks `AVCaptureDevice.authorizationStatus(for: .audio)` and calls
   `requestAccess` only now (never at launch; the input device is never opened before access
   is granted). No input device → `RecordingError.noInputDevice` (record safety;
   `recordingUnavailableReason` explains it for the UI).
2. Record point: `.at(t)`, `.appendToTracks` (after the latest clip end of the armed tracks),
   `.newTracks(at:)`, or punch-and-roll (punch point − crossfade). Transport starts
   `max(lead-in, count-in, pre-roll)` earlier.
3. The output thread stamps the host time at which transport starts; the input thread starts
   capturing at the input frame captured at that host time (`CaptureControl`).
4. Input callback → interleaved SPSC capture ring (2 s + 4 buffers) → writer thread →
   one `SequenceWriter` per track channel (per-track input channel mapping). Every
   `recordingFlushInterval` seconds (default 5) pending samples are committed as blocks and a
   JSON journal (`<working dir>/Recovery/Recording-*.json`) lists them, so a crash loses at
   most N seconds.
5. **Dropouts**: ring overruns and device sample-time discontinuities are queued with their
   stream position; the writer inserts silence of the missing length (sync is kept) and reports
   the timeline range. `RecordingResult.apply(to:)` adds a "Recording dropouts" label track.
6. **Latency compensation**: recorded audio is moved earlier by the measured round trip for
   the device pair (or reported hardware latency: device + stream + safety offset, both
   directions) + the user's per-device offset + plugin latency. Pre-roll/count-in/latency audio
   is kept but hidden via `trimStart` (recoverable).
7. Punch and roll: `apply(to:)` trims the track after the punch point and the new clip (which
   starts `crossfade` earlier with `crossfadeOverlaps`) crossfades in equal-power.
8. Sound activation: 10 ms windows, open ≥ threshold, close below threshold − hysteresis after
   the hold time; silent stretches are skipped.
9. Device loss while recording: the take continues on the system default input; the gap is
   filled with silence, reported as a dropout, and a non-modal `EngineNotice` is emitted.
10. Timer record: `recordOnTimer(_:start:duration:)` (async; the app saves/exports after).
11. Latency measurement: `measureLatency()` plays three distinct chirps, captures the loopback
    aligned to the preview's start host time, FFT cross-correlates, requires a clear peak
    (confidence ≥ 2.5) and stores the result per device pair.

## Public API (summary)

```swift
@MainActor @Observable public final class AudioEngine {
    init(settings: EngineSettings = .init(), effectFactory: @escaping RealtimeEffectFactory = RealtimeEffects.registryFactory, observeHardware: Bool = true)
    // Observable state
    var transportState: TransportState { get }          // .stopped/.playing/.paused/.recording
    var outputDevices, inputDevices: [AudioDeviceInfo] { get }
    var currentOutputDevice, currentInputDevice: AudioDeviceInfo? { get }
    var outputLatency, inputLatency: DeviceLatency? { get }
    var microphoneAccess: MicrophoneAccess { get }
    var countdown: Int? { get }; var isPreviewing: Bool { get }; var isInputOpen: Bool { get }
    var notice: EngineNotice? { get }; var lastRecordingResult: RecordingResult? { get }
    var cursor: Double; var settings: EngineSettings; var playbackSpeed: Double
    var speedProcessor: (any PlaybackSpeedProcessor)?
    // Display-rate reads (not observed)
    var playheadTime: Double { get }; let meters: EngineMeters; var loudness: LoudnessReadout { get }
    func vectorscope() -> [SIMD2<Float>]; func resetLoudness(); var renderLoad: (average: Double, peak: Double) { get }
    let events: AsyncStream<EngineEvent>
    // Project
    func setProject(_ project: Project, store: BlockStore)
    // Transport
    func play(from: Double? = nil, to: Double? = nil, looping: Bool = false)
    func play(_ range: TimeRange, looping: Bool = false)
    func playCutPreview(_ selection: TimeRange, before: Double? = nil, after: Double? = nil)
    func playAround(_ selection: TimeRange, edge: SelectionEdge, before: Bool)
    func pause(); func resume(); func togglePause(); func stop()
    func stopAndSetCursor() -> Double; func seek(to: Double); func step(by: Double)
    func beginScrub(at: Double, mode: ScrubMode = .scrub, velocity: Double = 0)
    func updateScrub(velocity: Double, at: Double); func endScrub()
    func keyboardScrub(direction: Int, fast: Bool = false); func endKeyboardScrub()
    // Recording & monitoring
    func requestMicrophoneAccess() async -> Bool
    func startRecording(_ options: RecordingOptions) async throws
    func stopRecording() -> RecordingResult
    func recordOnTimer(_ options: RecordingOptions, start: TimerRecordingStart, duration: TimeInterval) async throws -> RecordingResult
    func liveRecording() -> LiveRecording?; var recordedDuration: Double { get }; var isRecording: Bool { get }
    var recordingUnavailableReason: String? { get }; var recordingLatencyCompensation: Double { get }
    func measureLatency() async throws -> Double
    // Devices
    func refreshDevices(); func selectOutputDevice(uid: String?); func selectInputDevice(uid: String?)
    func setDeviceSampleRate(_: Double?); func setBufferSize(_: Int); func setLatencyOffset(milliseconds: Double, forDevice: String)
    // Preview
    func previewPlay(buffers: [[Float]], sampleRate: Double); func stopPreview()
}

public final class MixdownRenderer: @unchecked Sendable {            // nonisolated
    init(project: Project, store: BlockStore, options: MixdownOptions = .init(), effectFactory: @escaping RealtimeEffectFactory = RealtimeEffects.registryFactory)
    var outputFrameCount: Int64 { get }
    func render(_ body: ([[Float]]) throws -> Void) throws           // chunked, planar
    func renderAll() throws -> [[Float]]
    func renderToSequences(in: BlockStore) throws -> [SampleSequence]  // Mix and Render
    func chunks() -> AsyncThrowingStream<[[Float]], any Error>
}
```

Also public: `EngineSettings`, `SoloMode`, `MixMath` (pan law, fold-down, solo resolution),
`RecordingOptions` (placement, punch-and-roll, lead-in, count-in, sound activation, duration),
`RecordingResult.apply(to:)`, `LiveRecording`, `RecordingError`, `LatencyCompensation`,
`LatencyMeasurement`, `TimeTrackMap`, `MeterReadout`/`MeterBallistics`/`EngineMeters`,
`LoudnessReadout`, `AudioHardware`/`AudioDeviceInfo`/`DeviceLatency`, `MicrophonePermission`,
`PlaybackSpeedProcessor`/`VarispeedProcessor`, `RealtimeEffectFactory`/`RealtimeEffects`,
`EngineEvent`/`EngineNotice`.

## Testing

`swift test` in `Packages/SoniqueAudio` (debug, < 3 s). Core mixing is tested headlessly
through the exact function the AUHAL callback calls (`EngineCore.renderOutput`).
Device tests skip gracefully without hardware; nothing prompts for the microphone.

* **Allocation counter** (`Tests/.../Support/AllocationCounter.swift`): installs a C callback in
  libmalloc's `malloc_logger` hook (looked up with `dlsym`), counts `MALLOC_LOG_TYPE_ALLOCATE`
  events whose thread ID matches the render thread, and restores the hook afterwards. A
  positive control (a deliberate allocation) proves the hook is live. The test renders 10 s of
  a 20-track × 2-effect session with metronome, monitoring, playthrough, capture, preview and
  a mid-run speed change: **0 allocations** (debug and release).
* Sanitizers: `swift test --sanitize=thread --skip RealtimeSafetyTests` and
  `--sanitize=address` pass (the allocation test is skipped there because sanitizers
  intercept malloc).
* Performance (release only):
  `swift test -c release -Xswiftc -enable-testing --filter twentyTracksFortyEffectsAt128Frames`
  prints the callback time as a share of the 128-frame buffer (2.67 ms). Measured on an
  **Apple M5 Pro**: mean ≈ 1.8 %, p99 ≈ 4.3 %, worst block ≈ 9 % (target ≤ 40 % on M1; M1 single-core performance
  is roughly 2–2.5× lower, i.e. ≈ 4–5 % mean). The test processors are a biquad and a gain;
  real effects cost what they cost on top.
