import Foundation

/// Checks on projects that come from a file (a `.sonique` package or an Audacity project). Times and rates
/// end up in integer sample positions, so a damaged number has to be refused here: later it would crash.
extension Project {
    /// Latest time a project can hold, in seconds (about 30 years).
    static let maximumTime = 1e9
    static let rateRange = 1.0...10_000_000

    /// Throws `ProjectPackageError.corrupt` when a value cannot be from a working project.
    public func validate() throws {
        func check(_ ok: Bool, _ what: @autoclosure () -> String) throws {
            if !ok { throw ProjectPackageError.corrupt(what()) }
        }
        func time(_ t: Double) -> Bool { abs(t) <= Project.maximumTime }
        try check(Project.rateRange.contains(sampleRate), "invalid sample rate")
        try check((0.001...100_000).contains(tempo), "invalid tempo")
        try check((1...1_000).contains(timeSignature.upper) && (1...1_000).contains(timeSignature.lower), "invalid time signature")
        for r in [loopRegion, punchRegion] { if let r { try check(time(r.start) && time(r.end), "invalid loop") } }
        try check(Set(tracks.map(\.id)).count == tracks.count, "two tracks share one ID")
        for t in tracks {
            try check((0...256).contains(t.channelCount) && (0...100_000).contains(t.height), "invalid track “\(t.name)”")
            for l in t.labels { try check(time(l.start) && time(l.end), "invalid marker “\(l.text)”") }
            for c in t.clips {
                let limit = Int64(SampleSequence.maximumLength)
                try check(Project.rateRange.contains(c.sampleRate) && (1e-6...1e6).contains(c.stretch) && (1e-6...1e6).contains(c.speed)
                    && abs(c.pitchCents) <= 1e6 && (0...limit).contains(c.trimStart) && (0...limit).contains(c.trimEnd)
                    && time(c.start) && time(c.sourceStart) && time(c.sourceEnd), "invalid clip “\(c.name)”")
                try check(c.spectralMask.allSatisfy { time($0.startTime) && time($0.endTime) }, "invalid spectral edit in “\(c.name)”")
                if let r = c.renderCache { try check(Project.rateRange.contains(r.sampleRate), "invalid clip “\(c.name)”") }
            }
        }
    }
}

extension ProjectViewState {
    /// False when the saved zoom or position is impossible; the project then opens with the default view.
    var isUsable: Bool {
        (pointsPerSecond == 0 || (0.001...1e6).contains(pointsPerSecond))
            && abs(scrollTime) <= Project.maximumTime && abs(cursor) <= Project.maximumTime
            && abs(verticalScroll) <= 1e9 && abs(headerWidth) <= 1e6
    }
}
