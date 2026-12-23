import AudioToolbox
import Foundation
import SoniqueDSP

/// Streaming planar Float32 sample-rate conversion with Core Audio's `AudioConverter`
/// (mastering-complexity, maximum-quality SRC). Used on import and export.
final class SampleRateConverter {
    let channels: Int
    let inputRate: Double
    let outputRate: Double
    private let converter: AudioConverterRef
    private let input: SRCInputState
    private let capacity = 8192
    private var outputs: [UnsafeMutablePointer<Float>]
    private let bufferList: UnsafeMutableAudioBufferListPointer

    /// - Parameter highQuality: mastering complexity + max quality; otherwise normal complexity, high quality.
    init(channels: Int, inputRate: Double, outputRate: Double, highQuality: Bool = true) throws {
        self.channels = channels
        self.inputRate = inputRate
        self.outputRate = outputRate
        var src = AudioStreamBasicDescription.planarFloat(sampleRate: inputRate, channels: channels)
        var dst = AudioStreamBasicDescription.planarFloat(sampleRate: outputRate, channels: channels)
        var ref: AudioConverterRef?
        try caCheck(AudioConverterNew(&src, &dst, &ref), "Creating the sample-rate converter")
        guard let ref else { throw SoniqueIOError.coreAudio("Creating the sample-rate converter", -1) }
        converter = ref
        var complexity = highQuality ? kAudioConverterSampleRateConverterComplexity_Mastering : kAudioConverterSampleRateConverterComplexity_Normal
        var quality = highQuality ? kAudioConverterQuality_Max : kAudioConverterQuality_High
        AudioConverterSetProperty(ref, kAudioConverterSampleRateConverterComplexity, UInt32(MemoryLayout<UInt32>.size), &complexity)
        AudioConverterSetProperty(ref, kAudioConverterSampleRateConverterQuality, UInt32(MemoryLayout<UInt32>.size), &quality)
        input = SRCInputState(channels: channels)
        outputs = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: 8192) }
        bufferList = AudioBufferList.allocate(maximumBuffers: channels)
    }

    deinit {
        AudioConverterDispose(converter)
        outputs.forEach { $0.deallocate() }
        free(bufferList.unsafeMutablePointer)
    }

    /// Frames of output expected for `frames` of input (approximate).
    func expectedOutputFrames(for frames: Int64) -> Int64 {
        Int64((Double(frames) * outputRate / inputRate).rounded())
    }

    /// Converts one chunk; `emit` receives planar output buffers and their frame count (possibly several times).
    func process(_ channelPointers: [UnsafePointer<Float>], frames: Int, emit: ([UnsafeBufferPointer<Float>], Int) throws -> Void) throws {
        precondition(channelPointers.count == channels)
        input.pointers = channelPointers
        input.frames = frames
        input.offset = 0
        input.endOfStream = false
        try drain(emit: emit)
    }

    /// Flushes the converter's tail at end of stream.
    func finish(emit: ([UnsafeBufferPointer<Float>], Int) throws -> Void) throws {
        input.pointers = []
        input.frames = 0
        input.offset = 0
        input.endOfStream = true
        try drain(emit: emit)
        AudioConverterReset(converter)
    }

    private func drain(emit: ([UnsafeBufferPointer<Float>], Int) throws -> Void) throws {
        let context = Unmanaged.passUnretained(input).toOpaque()
        while true {
            for c in 0..<channels {
                bufferList[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(capacity * 4), mData: UnsafeMutableRawPointer(outputs[c]))
            }
            var packets = UInt32(capacity)
            let status = AudioConverterFillComplexBuffer(converter, srcInputProc, context, &packets, bufferList.unsafeMutablePointer, nil)
            let produced = Int(packets)
            if produced > 0 {
                try emit(outputs.map { UnsafeBufferPointer(start: UnsafePointer($0), count: produced) }, produced)
            }
            if status == SRCInputState.needMoreInput { return }
            try caCheck(status, "Sample-rate conversion")
            if produced == 0 { return }
        }
    }
}

/// Input cursor handed to the converter callback.
final class SRCInputState {
    static let needMoreInput: OSStatus = 0x6E6D6F69 // 'nmoi'
    var pointers: [UnsafePointer<Float>] = []
    var frames = 0
    var offset = 0
    var endOfStream = false
    let channels: Int

    init(channels: Int) { self.channels = channels }
}

let srcInputProc: AudioConverterComplexInputDataProc = { _, ioPackets, ioData, _, userData in
    guard let userData else { return -1 }
    let state = Unmanaged<SRCInputState>.fromOpaque(userData).takeUnretainedValue()
    let available = state.frames - state.offset
    let abl = UnsafeMutableAudioBufferListPointer(ioData)
    guard available > 0 else {
        ioPackets.pointee = 0
        for i in 0..<abl.count {
            abl[i].mData = nil
            abl[i].mDataByteSize = 0
        }
        return state.endOfStream ? noErr : SRCInputState.needMoreInput
    }
    let n = min(available, Int(ioPackets.pointee))
    for i in 0..<min(abl.count, state.pointers.count) {
        abl[i].mData = UnsafeMutableRawPointer(mutating: state.pointers[i] + state.offset)
        abl[i].mDataByteSize = UInt32(n * 4)
        abl[i].mNumberChannels = 1
    }
    state.offset += n
    ioPackets.pointee = UInt32(n)
    return noErr
}
