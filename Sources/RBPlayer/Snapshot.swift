// what the UI reads back, as plain data. Follows the
// `Snapshot`, `LiveBlock` and `Tracks` of crates/orb-player/src/lib.rs.
//
// Swift: the snapshot holds no reference. Its rows are tuples (`InlineArray` needs macOS 26 /
// iOS 26), so a copy of it touches no reference count and a store into the writer's slot never
// copies. The engine's own `MixerParams` and `Sounding` hold arrays, so the snapshot has plain
// forms of them, `MixerRow` and `SoundingRow`.

import RBEngine

/// Runs `body` on the `n` elements of the homogeneous tuple `t`, as a buffer.
@inline(__always)
func withRow<T, E, R>(_ t: inout T, _ n: Int, _: E.Type, _ body: (UnsafeMutableBufferPointer<E>) -> R) -> R {
    withUnsafeMutablePointer(to: &t) { p in
        p.withMemoryRebound(to: E.self, capacity: n) { body(UnsafeMutableBufferPointer(start: $0, count: n)) }
    }
}

/// Element `i` of the homogeneous tuple `t` of `n` elements.
@inline(__always)
func rowGet<T, E>(_ t: T, _ n: Int, _: E.Type, _ i: Int) -> E {
    precondition(i >= 0 && i < n, "index \(i) out of 0..<\(n)")
    var t = t
    return withRow(&t, n, E.self) { $0[i] }
}

/// One device's live parameter block, inline. (`LiveBlock`)
public struct LiveBlock: Equatable, Sendable {
    /// The longest block, the TR-909's. (`MAX`)
    public static let max = 33

    var len: UInt8 = 0
    var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
        (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

    public init() {}

    /// The block `b`: its first `max` bytes, the rest zero, so that equal blocks compare equal.
    /// (`set`)
    mutating func set(_ b: [UInt8]) {
        let n = min(b.count, LiveBlock.max)
        withRow(&bytes, LiveBlock.max, UInt8.self) { row in
            for i in 0..<LiveBlock.max {
                row[i] = i < n ? b[i] : 0
            }
        }
        len = UInt8(n)
    }

    /// The block's length.
    public var count: Int { Int(len) }

    /// Byte `i` of the block.
    public subscript(i: Int) -> UInt8 {
        precondition(i < count, "byte \(i) of a \(count)-byte block")
        return rowGet(bytes, LiveBlock.max, UInt8.self, i)
    }

    /// The block as an array (allocates: for the UI). (`as_slice`)
    public var array: [UInt8] {
        (0..<count).map { self[$0] }
    }

    public static func == (a: LiveBlock, b: LiveBlock) -> Bool {
        a.array == b.array
    }
}

/// The mixer's parameters, inline (`MixerParams`, whose channels are an array).
public struct MixerRow: Equatable, Sendable {
    public var master: UInt8 = 0
    public var compId: UInt8 = 0
    public var pcfId: UInt8 = 0
    var channelRow: (ChannelParams, ChannelParams, ChannelParams, ChannelParams) = (ChannelParams(), ChannelParams(), ChannelParams(), ChannelParams())

    public init() {}

    /// Channel `c` (0..3).
    public func channel(_ c: Int) -> ChannelParams {
        rowGet(channelRow, 4, ChannelParams.self, c)
    }

    mutating func setChannel(_ c: Int, _ p: ChannelParams) {
        withRow(&channelRow, 4, ChannelParams.self) { $0[c] = p }
    }

    public static func == (a: MixerRow, b: MixerRow) -> Bool {
        a.master == b.master && a.compId == b.compId && a.pcfId == b.pcfId
            && (0..<4).allSatisfy { a.channel($0) == b.channel($0) }
    }
}

/// A channel device's sounding sounds, inline (`Sounding`, whose hit counts are an array).
public struct SoundingRow: Equatable, Sendable {
    public var mask: UInt32 = 0
    public var ac: UInt32 = 0
    var hitRow: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) =
        (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

    public init() {}

    /// The hit count of sound bit `b`.
    public func hits(_ b: Int) -> UInt32 {
        rowGet(hitRow, 16, UInt32.self, b)
    }

    /// The device's sounding parts, copied in place.
    mutating func set(_ d: any ChannelDevice) {
        mask = d.soundingMask
        ac = d.soundingAccent
        let h = d.soundingHits
        withRow(&hitRow, 16, UInt32.self) { row in
            for i in 0..<16 {
                row[i] = i < h.count ? h[i] : 0
            }
        }
    }

    public static func == (a: SoundingRow, b: SoundingRow) -> Bool {
        a.mask == b.mask && a.ac == b.ac && (0..<16).allSatisfy { a.hits($0) == b.hits($0) }
    }
}

/// What the UI reads back: the current song's state after the last engine call. (`Snapshot`,
/// without the plugin's `host_sync` and the MIDI input's `midi_in`)
public struct Snapshot: Sendable {
    /// The frames the engine has rendered (44.1 kHz), a multiple of the call size.
    public var frames: UInt64 = 0
    /// The songs made current so far (0: the initial empty song).
    public var generation: UInt32 = 0
    /// A loaded song waits for Play (the current one is playing).
    public var pending = false
    /// The song position in ticks (768 per bar).
    public var tick: Int32 = 0
    public var playing = false
    /// Record (globals byte 2): set by `.record`, cleared by it and by the song end.
    public var recording = false
    public var songMode = false
    public var loopOn = false
    public var loopStart: UInt32 = 0
    public var loopEnd: UInt32 = 0
    /// `.stopAtLoopEnd` is on.
    public var stopAtLoopEnd = false
    /// The loop ends the current song was stopped at while `stopAtLoopEnd` was on.
    public var loopEnds: UInt32 = 0
    /// A waiting song (`.next`) is queued.
    public var nextWaiting = false
    /// The id of the waiting song the player started last; 0 before any.
    public var nextStarted: UInt32 = 0
    /// The generation that song got when it started.
    public var nextGeneration: UInt32 = 0
    /// BPM*1000.
    public var tempo: UInt32 = 0
    public var shuffle: UInt8 = 0
    public var vintage = false
    /// The mixer's live parameters (what the mixer update reads, automation included).
    public var mixer = MixerRow()
    var channelMeterRow: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
    /// The master meter bytes, left and right.
    public var masterMeters: (UInt8, UInt8) = (0, 0)
    var patternRow: (UInt8?, UInt8?, UInt8?, UInt8?) = (nil, nil, nil, nil)
    var soundingRow: (SoundingRow, SoundingRow, SoundingRow, SoundingRow) = (SoundingRow(), SoundingRow(), SoundingRow(), SoundingRow())
    var gateClosedRow: (Bool, Bool, Bool, Bool) = (false, false, false, false)
    var liveRow: (LiveBlock, LiveBlock, LiveBlock, LiveBlock, LiveBlock, LiveBlock, LiveBlock, LiveBlock, LiveBlock) =
        (LiveBlock(), LiveBlock(), LiveBlock(), LiveBlock(), LiveBlock(), LiveBlock(), LiveBlock(), LiveBlock(), LiveBlock())
    var savedRow: (LiveBlock, LiveBlock, LiveBlock, LiveBlock, LiveBlock, LiveBlock, LiveBlock, LiveBlock, LiveBlock) =
        (LiveBlock(), LiveBlock(), LiveBlock(), LiveBlock(), LiveBlock(), LiveBlock(), LiveBlock(), LiveBlock(), LiveBlock())
    /// What the original's save would write for the mixer now. (`saved_mixer`)
    public var savedMixer = MixerRow()
    /// The engine calls that faulted; a faulting call outputs silence here.
    public var faultedCalls: UInt64 = 0
    /// The device callbacks that output silence instead of the engine's frames.
    public var outputErrors: UInt64 = 0
    /// The render calls (`renderI16`, `renderF32`) that took longer than their frames last at
    /// 44.1 kHz. Not in the Rust player: the Rust app counts its
    /// overruns in its own render function.
    public var lateCalls: UInt64 = 0

    public init() {}

    /// Channel `c`'s meter byte (0..127) of the last mixer update.
    public func channelMeter(_ c: Int) -> UInt8 { rowGet(channelMeterRow, 4, UInt8.self, c) }
    /// The pattern channel device `c` plays (0 303-1, 1 303-2, 2 808, 3 909).
    public func pattern(_ c: Int) -> UInt8? { rowGet(patternRow, 4, UInt8?.self, c) }
    /// Channel device `c`'s sounding sounds after the last block (the 303s' are empty).
    public func sounding(_ c: Int) -> SoundingRow { rowGet(soundingRow, 4, SoundingRow.self, c) }
    /// Channel device `c`'s pattern gate is closed.
    public func gateClosed(_ c: Int) -> Bool { rowGet(gateClosedRow, 4, Bool.self, c) }
    /// Device `d`'s live block (the mixer's is empty: see `mixer`). The playing step of the
    /// 303s, the 808 and the 909 is their byte 9, 29 and 30.
    public func live(_ d: Device) -> LiveBlock { rowGet(liveRow, 9, LiveBlock.self, Int(d.id)) }
    /// What the original's save would write for device `d`'s parameters now (the mixer's is
    /// empty: see `savedMixer`).
    public func saved(_ d: Device) -> LiveBlock { rowGet(savedRow, 9, LiveBlock.self, Int(d.id)) }
}

/// The current song's track events, as the callback last copied them. (`Tracks`)
public struct Tracks: Equatable, Sendable {
    /// The `Snapshot.generation` of the song copied.
    public var generation: UInt32 = 0
    /// Its `Sequencer.revision`.
    public var revision: UInt64 = 0
    /// Its `Sequencer.merges`: non-zero when recording changed the tracks.
    public var merges: UInt64 = 0
    /// Tracks 0..8 (by device id), in list order (the recording lists are empty), in a pool
    /// with the room of every node a song can have.
    public var events = Pool()

    public init() {}

    /// A deep copy, in storage of its own (the UI's copy: `Player.tracks()`).
    func deepCopy() -> Tracks {
        var t = Tracks()
        t.generation = generation
        t.revision = revision
        t.merges = merges
        t.events.copyFrom(events)
        return t
    }
}

extension Audio {
    /// Fills the writer's snapshot field by field from the current song and publishes it; then
    /// the tracks, when they changed, copied into the writer's pool, within its room. Nothing
    /// here allocates: the snapshot is plain data, and every engine value is read in place.
    /// (`publish`)
    func publish() {
        let e = current
        let f = e.frame
        let g = f.seq.globals
        let s = snapshots.buffer
        s.pointee.frames = frames
        s.pointee.generation = generation
        s.pointee.pending = pending != nil
        s.pointee.tick = f.seq.tickPos
        s.pointee.playing = g.play != 0
        s.pointee.recording = g.byte2 != 0
        s.pointee.songMode = g.songMode != 0
        s.pointee.loopOn = g.loopOn != 0
        s.pointee.loopStart = g.loopStart
        s.pointee.loopEnd = g.loopEnd
        s.pointee.stopAtLoopEnd = stopAtLoopEnd
        s.pointee.loopEnds = f.seq.loopEnds
        s.pointee.nextWaiting = next != nil
        s.pointee.nextStarted = nextStarted
        s.pointee.nextGeneration = nextGeneration
        s.pointee.tempo = g.tempo
        s.pointee.shuffle = g.shuffle
        s.pointee.vintage = f.vintage
        let d = f.devices
        Audio.setMixer(&s.pointee.mixer, d.mixer.live)
        withRow(&s.pointee.channelMeterRow, 4, UInt8.self) { row in
            for c in 0..<4 {
                row[c] = f.state.channels[c].meter
            }
        }
        s.pointee.masterMeters = (f.state.masterMeter[0], f.state.masterMeter[1])
        withRow(&s.pointee.patternRow, 4, UInt8?.self) { row in
            for c in 0..<4 {
                row[c] = d.channels[c].playingPattern
            }
        }
        withRow(&s.pointee.soundingRow, 4, SoundingRow.self) { row in
            for c in 0..<4 {
                row[c].set(d.channels[c])
            }
        }
        withRow(&s.pointee.gateClosedRow, 4, Bool.self) { row in
            for c in 0..<4 {
                row[c] = d.channels[c].gate.closed
            }
        }
        let sm = s.pointee.songMode
        withRow(&s.pointee.liveRow, 9, LiveBlock.self) { row in
            row[0] = LiveBlock()
            for c in 0..<4 {
                row[1 + c].set(d.channels[c].live)
            }
            row[Int(Device.delay.id)].set(d.delay.live)
            row[Int(Device.distortion.id)].set(d.dist.live)
            row[Int(Device.pcf.id)].set(d.pcf.live)
            row[Int(Device.compressor.id)].set(d.comp.live)
        }
        withRow(&s.pointee.savedRow, 9, LiveBlock.self) { row in
            row[0] = LiveBlock()
            for c in 0..<4 {
                row[1 + c].set(d.channels[c].savedBlock(sm))
            }
            row[Int(Device.delay.id)].set(d.delay.savedBlock(sm))
            row[Int(Device.distortion.id)].set(d.dist.savedBlock(sm))
            row[Int(Device.pcf.id)].set(d.pcf.savedBlock(sm))
            row[Int(Device.compressor.id)].set(d.comp.savedBlock(sm))
        }
        // `MixerDevice.saved(sm)`, read in place: in song mode the pattern copy with the live
        // master and channel enables (`saved` would copy the set and allocate its channels)
        Audio.setMixer(&s.pointee.savedMixer, sm ? d.mixer.pattern : d.mixer.live)
        if sm {
            s.pointee.savedMixer.master = d.mixer.live.master
            for c in 0..<4 {
                var ch = s.pointee.savedMixer.channel(c)
                ch.enabled = d.mixer.live.channels[c].enabled
                s.pointee.savedMixer.setChannel(c, ch)
            }
        }
        s.pointee.faultedCalls = e.fault?.calls ?? 0
        s.pointee.outputErrors = outputErrors
        s.pointee.lateCalls = lateCalls
        lastSnapshot = s.pointee
        snapshots.publish()
        // the tracks, when they changed: copied into the writer's pool, which has the room
        let now = (generation: generation, revision: f.seq.revision)
        if tracksPublished?.generation != now.generation || tracksPublished?.revision != now.revision {
            let t = trackCopies.buffer
            t.pointee.generation = now.generation
            t.pointee.revision = now.revision
            t.pointee.merges = f.seq.merges
            t.pointee.events.copyTracksFrom(f.seq.pool)
            trackCopies.publish()
            tracksPublished = now
        }
    }

    /// `row` becomes the mixer set `p`, field by field.
    static func setMixer(_ row: inout MixerRow, _ p: MixerParams) {
        row.master = p.master
        row.compId = p.compId
        row.pcfId = p.pcfId
        for c in 0..<4 {
            row.setChannel(c, p.channels[c])
        }
    }
}
