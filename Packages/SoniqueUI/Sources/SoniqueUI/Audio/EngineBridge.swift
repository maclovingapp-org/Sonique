import Foundation
import SoniqueAudio
import SoniqueCore
import SoniqueDSP
import SoniquePlugins

/// Real-time effect factory: built-in effects from the registry, Audio Units from the plug-in pool.
enum SoniqueEffects {
    static let factory: RealtimeEffectFactory = { instance, sampleRate, maxFrames, channels in
        if instance.isAudioUnit {
            return makeAudioUnitProcessor(for: instance, sampleRate: sampleRate, maxFrames: maxFrames, channels: channels)
        }
        return RealtimeEffects.registryFactory(instance, sampleRate, maxFrames, channels)
    }
}

/// One offline pass owns its Audio Units. Never prepare/reset a processor that the live
/// engine may be rendering, and never silently export dry audio when a plug-in fails.
final class OfflineRenderEffects: Sendable {
    private let processors: [UUID: AudioUnitProcessor]

    init(project: Project, options: MixdownOptions) throws {
        let audible = MixMath.audibleTracks(project.tracks, soloMode: options.soloMode)
        var instances: [(EffectInstance, Int)] = []
        for track in project.audioTracks where (options.trackIDs?.contains(track.id) ?? true)
            && (!options.respectMuteSolo || audible.contains(track.id)) && !track.effectsBypassed {
            instances += track.effects.map { ($0, min(max(track.channelCount, 1), 8)) }
        }
        if options.includeMasterEffects && !project.masterEffectsBypassed {
            instances += project.masterEffects.map { ($0, 2) }
        }
        var loaded = [UUID: AudioUnitProcessor]()
        for (instance, channels) in instances where instance.isEnabled && instance.wetDry > 0 {
            guard let reference = instance.audioUnit else { continue }
            try Task.checkCancellation()
            let processor = AudioUnitProcessor(host: try AudioUnitHost.loadBlocking(reference))
            processor.prepare(sampleRate: project.sampleRate, maximumFrames: 4_096, channelCount: channels)
            guard processor.isPrepared else {
                throw EditError.invalidOperation("Could not prepare \(reference.name) for export. \(processor.lastError?.localizedDescription ?? "Check its audio settings.")")
            }
            loaded[instance.id] = processor
        }
        processors = loaded
    }

    var factory: RealtimeEffectFactory {
        let processors = processors
        return { instance, rate, frames, channels in
            if instance.isAudioUnit {
                guard let processor = processors[instance.id] else { return nil }
                processor.prepare(sampleRate: rate, maximumFrames: frames, channelCount: channels)
                processor.setParameters(instance.parameters)
                return processor.isPrepared ? processor : nil
            }
            return RealtimeEffects.registryFactory(instance, rate, frames, channels)
        }
    }

    func validate() throws {
        for processor in processors.values where processor.isInvalidated || !processor.isPrepared || processor.renderErrorCount > 0 {
            throw EditError.invalidOperation("\(processor.host.name) failed while rendering. The export was canceled; check or bypass this effect and try again.")
        }
    }
}

extension Preferences {
    /// Engine settings derived from the user's preferences.
    func engineSettings(base: EngineSettings = EngineSettings()) -> EngineSettings {
        var s = base
        s.outputDeviceUID = audio.followSystemOutput ? nil : audio.outputDeviceUID
        s.inputDeviceUID = audio.followSystemInput ? nil : audio.inputDeviceUID
        s.bufferFrames = audio.bufferSize
        s.exclusiveMode = audio.exclusiveMode
        s.latencyOffsetsMs = audio.latencyOffsets
        s.soloMode = playback.soloMode == .exclusive ? .exclusive : .additive
        s.overdub = recording.overdub
        s.softwarePlaythrough = recording.softwarePlaythrough
        s.recordingFlushInterval = max(1, recording.autoSaveInterval)
        s.metronomeEnabled = recording.metronome
        s.cutPreviewBefore = playback.cutPreviewBefore
        s.cutPreviewAfter = playback.cutPreviewAfter
        s.playBeforeLength = playback.playBeforeAfter
        s.playAfterLength = playback.playBeforeAfter
        s.seekStep = playback.seekShort
        return s
    }
}

/// Adapts `EngineMeters` (dB readouts) to the UI's `MeterSource` (linear levels).
@MainActor
final class EngineMeterBridge: MeterSource {
    let engine: AudioEngine

    init(engine: AudioEngine) { self.engine = engine }

    var isActive: Bool { engine.transportState != .stopped || engine.isInputOpen || engine.isPreviewing }

    private func convert(_ r: [MeterReadout]) -> MeterLevels {
        func lin(_ db: Double) -> Float { db.isFinite ? Float(pow(10, db / 20)) : 0 }
        return MeterLevels(peak: r.map { lin($0.peakDB) }, rms: r.map { lin($0.rmsDB) }, hold: r.map { lin($0.holdDB) }, clipped: r.contains { $0.isClipping })
    }

    func levels(track: TrackID) -> MeterLevels { convert(engine.meters.track(track)) }
    func inputLevels(track: TrackID) -> MeterLevels { convert(engine.meters.trackInput(track)) }
    var playbackLevels: MeterLevels { convert(engine.meters.master()) }
    var recordingLevels: MeterLevels { convert(engine.meters.inputs()) }

    func resetClip(track: TrackID?) {
        if let track { engine.meters.resetClipIndicator(track: track) } else { engine.meters.resetClipIndicators() }
    }
}
