import Foundation
import Testing
@testable import SoniqueScripting

@Suite struct AudacityImportTests {
    static let sample = #"""
    Select:End="1" Mode="Set" RelativeTo="ProjectStart" Start="0"
    FadeIn:
    Select:End="0" Mode="Set" RelativeTo="ProjectEnd" Start="-1"
    FadeOut:

    Normalize:ApplyGain="1" PeakLevel="-1" RemoveDcOffset="1" StereoIndependent="0"
    Amplify:Ratio="2" AllowClipping="0"
    High-passFilter:frequency="80" rolloff="dB24" Use_Preset="User Preset:Rumble"
    Paulstretch:Stretch Factor="10" Time Resolution="0.25"
    Nyquist Prompt:Command="(mult *track* 0.5)" Version="4"
    FrobnicateAudio:Level="3" Mode=fast
    DtmfTones:Sequence="say \"hi\"" Duty Cycle="55" Amplitude="0.8"
    ExportMp3:
    LoudnessNormalization:LUFSLevel="-16" NormalizeTo="0" RMSLevel="-20" StereoIndependent="0" DualMono="1"
    TruncateSilence:Threshold="-40" Action="Compress Excess Silence" Minimum="0.5" Truncate="0.5" Compress="50" Independent="0"
    FilterCurve:f0="100" f1="1000" v0="-3" v1="2" FilterLength="8191"
    Compressor:Threshold="-12" NoiseFloor="-40" Ratio="2" AttackTime="0.2" ReleaseTime="1" Normalize="1" UsePeak="0"
    Silence:Duration="2"
    Silence:
    Select:Track="1" TrackCount="2" Mode="Add"
    ChangePitch:Percentage="100" SBSMS="0"
    """#

    @Test func parsesQuotingAndSpacedKeys() {
        let lines = AudacityMacroImporter.parse(Self.sample)
        #expect(lines.count == 20)
        let dtmf = lines[10]
        #expect(dtmf.command == "DtmfTones")
        #expect(dtmf.parameters.map(\.name) == ["Sequence", "Duty Cycle", "Amplitude"])
        #expect(dtmf.parameters[0].value == #"say "hi""#)
        #expect(lines[7].parameters.map(\.name) == ["Stretch Factor", "Time Resolution"])
        #expect(lines[9].parameters.last == AudacityMacroImporter.Parameter(name: "Mode", value: "fast"))
        #expect(lines[4].lineNumber == 6)
    }

    @Test func mapsKnownCommandsAndParameters() throws {
        let macro = AudacityMacroImporter.importMacro(Self.sample, name: "Imported")
        let s = macro.steps
        #expect(s.map(\.commandID) == [
            CoreCommandID.selectRange, CoreCommandID.fadeIn, CoreCommandID.selectRange, CoreCommandID.fadeOut,
            CoreCommandID.normalize, CoreCommandID.amplify, CoreCommandID.highPass, CoreCommandID.paulstretch,
            "audacity.Nyquist Prompt", "audacity.FrobnicateAudio", CoreCommandID.dtmf, CoreCommandID.exportAudio,
            CoreCommandID.loudnessNormalization, CoreCommandID.truncateSilence, CoreCommandID.filterCurveEQ,
            CoreCommandID.compressor, CoreCommandID.silence, CoreCommandID.silenceAudio, CoreCommandID.selectTracks,
            CoreCommandID.changePitch,
        ])
        // Fade Ends semantics survive the round trip.
        #expect(s[0].parameters == ["start": 0, "end": 1, "relativeTo": "projectStart"])
        #expect(s[2].parameters == ["start": -1, "end": 0, "relativeTo": "projectEnd"])
        #expect(s[4].parameters == ["applyGain": true, "peakLevel": -1, "removeDCOffset": true, "stereoIndependent": false])
        let gain = try #require(s[5].parameters["gain"]?.doubleValue)
        #expect(abs(gain - 6.0206) < 1e-3)
        #expect(s[6].parameters == ["frequency": 80, "rolloff": 24])
        #expect(s[6].note?.contains("Use_Preset") == true)
        #expect(s[7].parameters == ["stretchFactor": 10, "timeResolution": 0.25])
        #expect(s[10].parameters["sequence"] == .string(#"say "hi""#))
        #expect(s[10].parameters["dutyCycle"] == 55)
        #expect(s[11].parameters == ["format": "mp3"])
        #expect(s[12].parameters == ["target": -16, "mode": "lufs", "stereoIndependent": false, "dualMono": true])
        #expect(s[13].parameters["action"] == "compress")
        #expect(s[13].parameters["truncateTo"] == 0.5)
        #expect(s[14].parameters["curve"] == [["x": 100, "y": -3], ["x": 1000, "y": 2]])
        #expect(s[15].parameters["attack"] == 200)
        #expect(s[15].parameters["release"] == 1000)
        #expect(s[15].note?.contains("NoiseFloor") == true)
        #expect(s[16].parameters == ["duration": 2])
        #expect(s[18].parameters == ["trackIndex": 1, "trackCount": 2, "mode": "add"])
        let semitones = try #require(s[19].parameters["semitones"]?.doubleValue)
        #expect(abs(semitones - 12) < 1e-9)
    }

    @Test func unknownCommandsBecomeDisabledStepsWithNotes() {
        let steps = AudacityMacroImporter.importMacro(Self.sample, name: "X").steps
        let nyquist = steps[8], unknown = steps[9]
        #expect(!nyquist.enabled && !unknown.enabled)
        #expect(nyquist.note?.contains("Sonique Script") == true)
        #expect(unknown.note?.hasPrefix("Line 11:") == true)
        #expect(unknown.parameters == ["Level": "3", "Mode": "fast"])
        #expect(steps.filter { !$0.enabled }.count == 2)
    }

    @MainActor @Test func importedMacroRunsAgainstHost() async {
        let host = MockHost()
        let macro = AudacityMacroImporter.importMacro("Select:Start=\"0\" End=\"1\"\nFadeIn:\nBogus:\n", name: "Tiny")
        let report = await MacroRunner(host: host).run(macro)
        #expect(report.succeeded)
        #expect(host.executedIDs == [CoreCommandID.selectRange, CoreCommandID.fadeIn])
    }

    @Test func mappingTableCoversCommonCommands() {
        let names = Set(AudacityMacroImporter.mappingTable.map(\.audacity))
        for n in ["Select", "SelectAll", "Normalize", "Amplify", "Compressor", "Limiter", "FadeIn", "FadeOut", "NoiseReduction",
                  "TruncateSilence", "ChangeTempo", "Echo", "Reverb", "Tone", "ExportMp3", "Export2", "Import2"] {
            #expect(names.contains(n), "missing \(n)")
        }
    }
}
