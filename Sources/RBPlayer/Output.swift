// the audio output. The player's callback half, `Audio`,
// runs in an `AVAudioSourceNode` of an `AVAudioEngine` at 44.1 kHz; the engine converts to the
// device's rate when the device runs at another one. Not a port: the Rust player's output is
// cpal's (crates/orb-player/src/output.rs), whose part here is only the render call, the f32
// form of `Audio.renderF32`.
//
// The offline form (`Output(offline:)`) runs the same graph in the engine's manual rendering
// mode, for the tests: `render(frames:)` returns what the device would get.

#if canImport(AVFAudio)
import AVFAudio

/// Why the output could not render offline.
public struct OutputError: Error, CustomStringConvertible {
    public let description: String
}

/// The audio output: an `AVAudioEngine` whose source node calls `Audio.renderF32`.
public final class Output {
    /// The callback half the source node renders.
    public let audio: Audio
    let engine = AVAudioEngine()
    let source: AVAudioSourceNode
    /// The engine's own format: 44.1 kHz, 2 channels, deinterleaved Float32.
    public static let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
    /// The offline form's buffer, nil for a device output.
    let offline: AVAudioPCMBuffer?

    /// An output to the device's current audio output, not started.
    public convenience init(_ audio: Audio) {
        self.init(audio, offlineFrames: nil)
    }

    /// The offline form: the same graph in manual rendering mode at 44.1 kHz, rendering at most
    /// `maximumFrames` frames a call to `render(frames:)`. Started.
    public convenience init(offline audio: Audio, maximumFrames: Int = 4096) throws {
        self.init(audio, offlineFrames: maximumFrames)
        try engine.enableManualRenderingMode(
            .offline, format: Output.format, maximumFrameCount: AVAudioFrameCount(maximumFrames))
        try start()
    }

    init(_ audio: Audio, offlineFrames: Int?) {
        self.audio = audio
        // the render block runs on the audio thread: it captures the callback half only, and
        // allocates nothing (`renderF32` writes into the two channel buffers in place)
        source = AVAudioSourceNode(format: Output.format) { _, _, frameCount, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard buffers.count >= 2,
                let l = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                let r = buffers[1].mData?.assumingMemoryBound(to: Float.self)
            else {
                return kAudioUnitErr_InvalidParameter
            }
            audio.renderF32(left: l, right: r, frames: Int(frameCount))
            return noErr
        }
        engine.attach(source)
        // through the main mixer at unity, as the Rust app does
        engine.connect(source, to: engine.mainMixerNode, format: Output.format)
        offline = offlineFrames.map {
            AVAudioPCMBuffer(pcmFormat: Output.format, frameCapacity: AVAudioFrameCount($0))!
        }
    }

    /// Starts the output; throws the system's error. A failed start leaves the output and the
    /// player as they were, so it can be started again.
    public func start() throws {
        engine.prepare()
        try engine.start()
    }

    /// Stops the output. The player keeps its state: a later `start()` continues where it was.
    public func stop() {
        engine.stop()
    }

    /// Whether the engine runs (the system stops it for an interruption or a new route).
    public var isRunning: Bool {
        engine.isRunning
    }

    /// Calls `f` on the main queue when the engine stops itself for a new route, a new rate or
    /// a media-services reset (`AVAudioEngineConfigurationChange`; the iPad app's host).
    /// Returns the observer; it lasts as long as it is kept.
    public func onConfigurationChange(_ f: @escaping @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { _ in f() }
    }

    /// The offline form's next `frames` frames (at most its `maximumFrames`), left and right.
    public func render(frames: Int) throws -> (left: [Float], right: [Float]) {
        guard let buf = offline else {
            throw OutputError(description: "render(frames:) needs the offline form")
        }
        let status = try engine.renderOffline(AVAudioFrameCount(frames), to: buf)
        guard status == .success, Int(buf.frameLength) == frames,
            let ch = buf.floatChannelData
        else {
            throw OutputError(description: "offline render: \(status.rawValue), \(buf.frameLength) frames")
        }
        return (Array(UnsafeBufferPointer(start: ch[0], count: frames)),
                Array(UnsafeBufferPointer(start: ch[1], count: frames)))
    }
}
#endif
