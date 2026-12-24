import Foundation
import SoniqueCore
import SoniquePlugins

/// Per-document render bookkeeping (kept outside the observable model).
@MainActor
final class RenderBookkeeping {
    var tasks: [String: Task<Void, Never>] = [:]
    var cache: [String: ClipRenderCache] = [:]
    var debounce: Task<Void, Never>?
    var auSync: Task<Void, Never>?
}

extension DocumentModel {
    var renderBookkeeping: RenderBookkeeping {
        if let b = extensions["render"] as? RenderBookkeeping { return b }
        let b = RenderBookkeeping()
        extensions["render"] = b
        return b
    }

    var renderTasks: [String: Task<Void, Never>] { renderBookkeeping.tasks }

    /// Renders stretched / pitched / sped / resampled / masked clips in the background
    /// (debounced), so playback and waveforms switch to the processed audio when ready.
    func scheduleClipRenders() {
        let b = renderBookkeeping
        b.debounce?.cancel()
        b.debounce = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.startPendingRenders()
        }
    }

    /// Drops remembered renders and cancels running ones (their results are discarded).
    func forgetClipRenders() {
        let b = renderBookkeeping
        b.debounce?.cancel()
        for t in b.tasks.values { t.cancel() }
        b.tasks = [:]
        b.cache = [:]
    }

    private func startPendingRenders() {
        let b = renderBookkeeping
        let rate = project.sampleRate
        var wanted = [String: Clip]()
        for t in project.tracks where t.kind == .audio {
            for c in t.clips where c.needsRender(projectRate: rate) && !c.hasValidCache(projectRate: rate) {
                let key = c.renderKey(projectRate: rate)
                if let cached = b.cache[key] {
                    applyRenderCache(cached)
                } else if b.tasks[key] == nil {
                    wanted[key] = c
                }
            }
        }
        // Cancel renders nobody needs any more.
        let live = Set(project.tracks.flatMap(\.clips).filter { $0.needsRender(projectRate: rate) }.map { $0.renderKey(projectRate: rate) })
        for (k, t) in b.tasks where !live.contains(k) {
            t.cancel()
            b.tasks[k] = nil
        }
        let store = store.blocks
        for (key, clip) in wanted {
            b.tasks[key] = Task { @MainActor [weak self] in
                let worker = Task.detached(priority: .utility) { () -> ClipRenderCache? in
                    try? ClipRenderer.render(clip, projectRate: rate, store: store)
                }
                let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard let self, !Task.isCancelled else { return }
                self.renderBookkeeping.tasks[key] = nil
                guard let cache = result else { return }
                self.renderBookkeeping.cache[key] = cache
                self.applyRenderCache(cache)
            }
        }
    }

    /// Attaches a finished render to every clip with the same render key (split halves share one).
    private func applyRenderCache(_ cache: ClipRenderCache) {
        let rate = project.sampleRate
        store.updateWithoutUndo(marksDocument: true) { p in
            for ti in p.tracks.indices {
                for ci in p.tracks[ti].clips.indices where p.tracks[ti].clips[ci].renderKey(projectRate: rate) == cache.key {
                    p.tracks[ti].clips[ci].renderCache = cache
                }
            }
        }
    }

    /// Keeps Audio Unit instances loaded for every AU in the project's racks.
    func syncAudioUnits() {
        guard project.tracks.contains(where: { $0.effects.contains(where: \.isAudioUnit) }) || project.masterEffects.contains(where: \.isAudioUnit) else { return }
        let b = renderBookkeeping
        b.auSync?.cancel()
        let snapshot = project
        b.auSync = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let failures = await AudioUnitInstancePool.shared.synchronize(with: snapshot)
            guard let self else { return }
            // Rebuild the engine snapshot now that instances are ready.
            self.engine.setProject(self.project, store: self.store.blocks)
            if let f = failures.values.first { self.toast(f.localizedDescription, style: .warning) }
        }
    }
}
