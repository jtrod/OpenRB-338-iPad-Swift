// The export driver: "Export Loop as Audio File" as Rebirth.exe runs it (`sub_427988` →
// `sub_4280D5`, Docs/export_state.md section 4) after `N` idle blocks, which is how
// `tools/rbhost` reproduces the app's exports (Docs/export_state.md sections 12 and 13). Follows
// crates/orb-engine/src/frame/export.rs.

/// The frames of one realtime MME call (Docs/export_state.md section 2.1): the idle blocks are
/// rendered 16 at a time, as the app's stream and rbhost do. (`REALTIME_FRAMES`)
public let realtimeFrames = 1024
/// The frames of a full export chunk (`cmp [ebp+var_14], 800h` at 0x428186). (`CHUNK_FRAMES`)
public let chunkFrames: Int32 = 2048
/// `dbl_4BBE08`: ticks per quarter note. (`PPQ`)
let exportPpq = Double(bitPattern: 0x4068_0000_0000_0000)  // 192.0
/// `dbl_4BBE10`: 60 s * 44100 frames * 1000 (the tempo is BPM * 1000). (`FRAMES_MILLI_MINUTE`)
let framesMilliMinute = Double(bitPattern: 0x41E3_B6D8_3000_0000)  // 2646000000.0

/// What the export queries from the engine before it starts (msg 20, ids 4, 12 and 16).
/// (`ExportRange`)
public struct ExportRange: Equatable, Sendable {
    /// BPM * 1000.
    public var tempo: UInt32
    /// The loop start and end in ticks.
    public var loopStart: UInt32
    public var loopEnd: UInt32

    public init(tempo: UInt32, loopStart: UInt32, loopEnd: UInt32) {
        self.tempo = tempo
        self.loopStart = loopStart
        self.loopEnd = loopEnd
    }

    /// `From<&Globals>`.
    public init(_ g: Globals) {
        self.init(tempo: g.tempo, loopStart: g.loopStart, loopEnd: g.loopEnd)
    }
}

/// The frame counts of the export's `SafeSoundCallback` calls, `sub_4280D5`
/// (0x428139..0x4281DB):
/// ```text
/// pos = (double)start
/// do  n = ftol((end - pos) / (tempo * (192.0 / 2646000000.0)))
///     if n >= 2048: n = 2048 else last
///     step = (tempo * n) * (192.0 / 2646000000.0)
///     render n; pos = pos + step
/// until last
/// ```
/// The values are 32-bit `fild`s; `192/2646e6` is divided at run time; `__ftol` truncates.
/// (`chunk_sizes`)
public func chunkSizes(_ r: ExportRange) -> [Int32] {
    let tempo = Double(Int32(bitPattern: r.tempo))
    let end = Double(Int32(bitPattern: r.loopEnd))
    var pos = Double(Int32(bitPattern: r.loopStart))
    var out: [Int32] = []
    while true {
        var n = Int32(truncatingIfNeeded: asI64((end - pos) / (tempo * (exportPpq / framesMilliMinute))))
        let last = n < chunkFrames
        if !last {
            n = chunkFrames
        }
        let step = (tempo * Double(n)) * (exportPpq / framesMilliMinute)
        out.append(n)
        pos += step
        if last {
            return out
        }
    }
}

/// The exported frame count: the sum of the chunks (the file gets `4*n` bytes per chunk).
/// (`frame_count`)
public func frameCount(_ r: ExportRange) -> Int {
    chunkSizes(r).reduce(0) { $0 + Int(max($1, 0)) }
}

/// Renders `idleBlocks` 64-frame blocks with the transport stopped: `idleBlocks / 16` calls of
/// 1024 frames, then one call for the remainder (rbhost's `render_idle`).
public func renderIdle(_ engine: Engine, _ idleBlocks: UInt32) {
    var buf = [Int16](repeating: 0, count: 2 * realtimeFrames)
    renderIdleInto(engine, idleBlocks, &buf)
}

/// `renderIdle` into the caller's buffer (at least 1024 frames). (`render_idle_into`)
func renderIdleInto(_ engine: Engine, _ idleBlocks: UInt32, _ buf: inout [Int16]) {
    for _ in 0..<(idleBlocks / 16) {
        engine.render(&buf, realtimeFrames)
    }
    let rest = Int(idleBlocks % 16) * blockLen
    if rest > 0 {
        engine.render(&buf, rest)
    }
}

/// The export as rbhost runs it (`tools/rbhost/rbhost.c`, Docs/export_state.md section 4) on a
/// song the caller has loaded (`Engine.load`) and activated (`Engine.activate`): `idleBlocks`
/// idle blocks, stop, locate to the loop start, play, the chunks of `chunkSizes`, then stop, msg
/// 33 and a 0-frame call (which drops the last chunk's leftover). Each message is applied by a
/// 0-frame call that renders nothing, so the messages are applied here directly. Returns
/// interleaved int16 stereo.
///
/// One int16 buffer, zeroed once, serves the idle calls and every chunk, as rbhost's static
/// `chunk_buf` does; the app's export loop `sub_4280D5` likewise renders every chunk into the one
/// buffer `sub_427988` allocates. A render call that ends in a `Fault` writes nothing
/// (`Engine.fault`), so its chunk repeats what the buffer held: the previous chunk's samples, or
/// the idle calls', or zeros. (`export`)
public func export(_ engine: Engine, _ range: ExportRange, _ idleBlocks: UInt32) -> [Int16] {
    let e = Export(range, idleBlocks)
    while !e.step(engine, Int.max) {}
    return e.samples
}

/// `export` in steps: the same engine calls in the same order, on the same one buffer.
/// `Export.step` makes up to a given number of the calls that render frames (the idle calls and
/// the chunks); the 0-frame calls and the messages between them go with the first chunk (the
/// start) and the last chunk (the end). (`Export`)
public final class Export {
    let range: ExportRange
    var buf: [Int16]
    /// The idle calls of 1024 frames, and the frames of the last idle call (0: none).
    let idleCalls: UInt32
    let idleRest: Int
    let chunks: [Int32]
    /// The rendering calls made so far: the idle calls first, then the chunks.
    public private(set) var done = 0
    var out: [Int16]
    var finished = false

    /// The export of `range` after `idleBlocks` idle blocks, of a song the caller has loaded and
    /// activated (as for `export`); nothing is rendered yet.
    public init(_ range: ExportRange, _ idleBlocks: UInt32) {
        self.range = range
        buf = [Int16](repeating: 0, count: 2 * Int(chunkFrames))
        idleCalls = idleBlocks / 16
        idleRest = Int(idleBlocks % 16) * blockLen
        chunks = chunkSizes(range)
        out = []
        out.reserveCapacity(2 * frameCount(range))
    }

    /// The idle calls, the remainder's included.
    var idleTotal: Int {
        Int(idleCalls) + (idleRest > 0 ? 1 : 0)
    }

    /// The rendering calls of the whole export.
    public var total: Int {
        idleTotal + chunks.count
    }

    /// Makes up to `calls` rendering calls; true once the export is complete (the samples are
    /// then `samples`, and a further step does nothing).
    @discardableResult
    public func step(_ engine: Engine, _ calls: Int) -> Bool {
        let idle = idleTotal
        var left = calls
        var none: [Int16] = []
        while !finished && left > 0 {
            if done < Int(idleCalls) {
                engine.render(&buf, realtimeFrames)
            } else if done < idle {
                engine.render(&buf, idleRest)
            } else {
                let i = done - idle
                if i == 0 {
                    engine.stop()
                    engine.render(&none, 0)
                    engine.locate(range.loopStart)
                    engine.play()
                    engine.render(&none, 0)
                }
                if i < chunks.count {
                    // rbhost writes only positive counts; the app would pass a negative byte
                    // count to its writer, which never happens for a loop of positive length
                    let n = Int(max(chunks[i], 0))
                    engine.render(&buf, n)
                    out += buf[0..<(2 * n)]
                }
                if i + 1 >= chunks.count {
                    engine.stop()
                    engine.reset()
                    engine.render(&none, 0)
                    finished = true
                }
            }
            done += 1
            left -= 1
        }
        return finished
    }

    /// The exported samples, interleaved int16 stereo (all of them once `step` has returned
    /// true). (`into_samples`)
    public var samples: [Int16] { out }
}

/// rbhost's whole run on a new song (by default, `--idle-blocks N`): load `song`, activate it over
/// the stopped "Untitled song" (`Activation.replacesCurrent`), then `export` with the range the
/// export queries (msg 20 ids 4, 12, 16, which read the loaded globals). A load the pool refuses
/// gives no export: the app opens no window for the song. (`export_song`)
public func exportSong(_ engine: Engine, _ song: Song, _ idleBlocks: UInt32) throws(LoadRefused) -> [Int16] {
    let e = try exportSongSteps(engine, song, idleBlocks)
    while !e.step(engine, Int.max) {}
    return e.samples
}

/// `exportSong` in steps (`Export`): loads and activates `song` and returns the export, whose
/// rendering calls are its steps'. (`export_song_steps`)
public func exportSongSteps(_ engine: Engine, _ song: Song, _ idleBlocks: UInt32) throws(LoadRefused) -> Export {
    try engine.load(song)
    engine.activate(.replacesCurrent(currentPlaying: false))
    return Export(ExportRange(song.globals), idleBlocks)
}

/// The 44-byte header rbhost and the app write before the samples (16-bit stereo 44100 Hz PCM).
/// (`wav_header`)
public func wavHeader(_ frames: Int) -> [UInt8] {
    let data = UInt32(truncatingIfNeeded: frames * 4)
    func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8),
         UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 24)]
    }
    func le16(_ v: UInt16) -> [UInt8] {
        [UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8)]
    }
    var h: [UInt8] = []
    h += Array("RIFF".utf8)
    h += le32(36 &+ data)
    h += Array("WAVEfmt ".utf8)
    h += le32(16)
    h += le16(1)
    h += le16(2)
    h += le32(44100)
    h += le32(44100 * 4)
    h += le16(4)
    h += le16(16)
    h += Array("data".utf8)
    h += le32(data)
    return h
}

/// The whole WAV file of an export. (`wav_bytes`)
public func wavBytes(_ samples: [Int16]) -> [UInt8] {
    var b: [UInt8] = []
    b.reserveCapacity(44 + 2 * samples.count)
    b += wavHeader(samples.count / 2)
    for s in samples {
        let u = UInt16(bitPattern: s)
        b.append(UInt8(truncatingIfNeeded: u))
        b.append(UInt8(truncatingIfNeeded: u >> 8))
    }
    return b
}
