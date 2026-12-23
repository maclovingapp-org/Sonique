import Foundation
import SoniqueCore

/// Display-rate access to every meter: per-track (post-fader stereo), master, device inputs
/// and per-track input meters. Values come from atomics the audio threads update; peak-hold
/// and fall-back ballistics are applied here. Clip indicators stay lit until reset.
@MainActor
public final class EngineMeters {
    weak var engine: AudioEngine?
    public var ballistics = MeterBallistics()
    private var displays: [ObjectIdentifier: MeterDisplay] = [:]
    private var cache: [ObjectIdentifier: (time: Double, readout: MeterReadout)] = [:]

    init() {}

    /// Master output, left and right.
    public func master() -> [MeterReadout] {
        guard let engine else { return [.silent, .silent] }
        return read(engine.core.masterMeters)
    }

    /// A track's post-fader output, left and right (silent when the track is not in the mix).
    public func track(_ id: TrackID) -> [MeterReadout] {
        guard let group = engine?.snapshots.currentSnapshot?.trackRuntimes[id]?.meters else { return [.silent, .silent] }
        return read(group)
    }

    /// One readout per device input channel (empty while the input is closed).
    public func inputs() -> [MeterReadout] {
        guard let group = engine?.input?.core.meters else { return [] }
        return read(group)
    }

    /// The device input channels a track records from (header input meter).
    public func trackInput(_ id: TrackID) -> [MeterReadout] {
        guard let engine, let track = engine.project?.track(id: id) else { return [] }
        let all = inputs()
        guard !all.isEmpty else { return track.inputChannels.map { _ in .silent } }
        return track.inputChannels.map { $0 < all.count ? all[$0] : .silent }
    }

    /// Clears every clip indicator.
    public func resetClipIndicators() {
        guard let engine else { return }
        engine.core.masterMeters.resetClips()
        engine.input?.core.meters.resetClips()
        engine.snapshots.currentSnapshot?.trackRuntimes.values.forEach { $0.meters.resetClips() }
    }

    public func resetClipIndicator(track id: TrackID) {
        engine?.snapshots.currentSnapshot?.trackRuntimes[id]?.meters.resetClips()
    }

    public func resetMasterClipIndicator() { engine?.core.masterMeters.resetClips() }

    private func read(_ group: MeterGroup) -> [MeterReadout] {
        let now = Double(HostClock.now()) / HostClock.ticksPerSecond
        return group.channels.map { channel in
            let key = ObjectIdentifier(channel)
            // Several views may show the same meter in one frame; read the atomics once.
            if let c = cache[key], now - c.time < 0.008 { return c.readout }
            let display = displays[key] ?? MeterDisplay()
            displays[key] = display
            let r = display.read(channel, now: now, ballistics: ballistics)
            cache[key] = (now, r)
            return r
        }
    }
}
