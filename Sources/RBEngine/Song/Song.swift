// The song as the engine holds it after a song load, before an export starts. Follows
// crates/orb-engine/src/song.rs.
//
// This is what ReBirth.dll receives from Rebirth.exe when a song is loaded
// (Docs/song_load.md): the global struct (song msg 36), one parameter and pattern block per
// device (song msg 41), and the track events (song msg 37). The blocks keep the DLL's own
// layouts, so a device's `params[c]` is the byte that controller `c` of its track sets, and every
// byte the original sends is kept, including the constant ones. `convert` (Load.swift) builds a
// `Song` from an RBS song; the `payload` methods give the bytes of the original's messages.
//
// Swift: these names are the Rust module's own; the RBS model's types of the same names are
// `RBSong.Song`, `RBSong.Mixer`, ... The devices of the same names (`tb303::Tb303`,
// `delay::Delay`) are `Tb303Device` and `DelayDevice`.

/// Engine ticks per quarter note. (`PPQ`)
public let ppq: UInt32 = 192
/// Engine ticks per bar (the unit of the GLOB loop points). (`TICKS_PER_BAR`)
public let ticksPerBar: UInt32 = 4 * ppq
/// Engine ticks per RBS track position (a 32nd note): `tick = pos * 24`. (`TICKS_PER_POS`)
public let ticksPerPos: UInt32 = 24
/// Track events at or beyond this tick (1000 bars) are dropped at load. (`MAX_TICK`)
public let maxTick: UInt32 = 1000 * ticksPerBar

/// The engine's devices. The raw value is the device id of song msg 41 and the TRAK track
/// number (Docs/song_load.md section 1). (`Device`)
public enum Device: UInt8, CaseIterable, Sendable {
    case mixer = 0
    case tb303_1 = 1
    case tb303_2 = 2
    case tr808 = 3
    case tr909 = 4
    case delay = 5
    case distortion = 6
    case pcf = 7
    case compressor = 8

    /// In id (= track) order. (`Device::ALL`)
    public static let all: [Device] = Device.allCases

    public var id: UInt8 { rawValue }

    public static func fromId(_ id: UInt8) -> Device? {
        Device(rawValue: id)
    }

    /// The `sub` byte of the device's data message (song msg 41), which each device's
    /// host-message handler takes as "here is my parameter and pattern block".
    public var dataSub: UInt8 {
        switch self {
        case .mixer: 143
        case .tb303_1, .tb303_2: 39
        case .tr808: 56
        case .tr909: 73
        case .delay: 86
        case .distortion: 94
        case .pcf: 116
        case .compressor: 104
        }
    }

    /// The length of the data block (msg 41 payload after `dev, sub`).
    public var dataLen: Int {
        switch self {
        case .mixer: Mixer.payloadLen
        case .tb303_1, .tb303_2: Tb303.payloadLen
        case .tr808: tr808PayloadLen
        case .tr909: tr909PayloadLen
        case .delay: Delay.payloadLen
        case .distortion: Distortion.payloadLen
        case .pcf: Pcf.payloadLen
        case .compressor: Compressor.payloadLen
        }
    }
}

/// The song's global struct (DLL `song+0x158`), as song msg 36 sets it at load
/// (Docs/song_load.md section 3). Each byte offset is also the msg 35 id that sets the field.
/// (`Globals`)
public struct Globals: Equatable, Sendable {
    /// Byte 0: 0 pattern mode, 1 song mode. In song mode a locate chases the tracks.
    public var songMode: UInt8
    /// Byte 1: play (0 = stopped at load).
    public var play: UInt8
    /// Byte 2: record (msg 35 id 2, DLL `0x10021194`); 0 at load.
    public var byte2: UInt8
    /// Byte 3.
    public var loopOn: UInt8
    /// Bytes 4..7: BPM * 1000.
    public var tempo: UInt32
    /// Bytes 8..11: the tick to locate to (0 at load).
    public var locate: UInt32
    /// Bytes 12..15: in ticks (bar * 768), not scaled.
    public var loopStart: UInt32
    /// Bytes 16..19: in ticks.
    public var loopEnd: UInt32
    /// Byte 20: 0..127.
    public var shuffle: UInt8
    /// Byte 21, DLL `song+0x16D`: the sound model. Zero is "ReBirth 2.0 sound", non-zero is
    /// "Vintage" (the 303 engine of `0x10023F10` and the pan-dependent mixer send).
    public var vintage: UInt8
    /// Byte 22, DLL `song+0x16E`: 1 at load; no reader found in the DLL.
    public var byte22: UInt8

    public init(
        songMode: UInt8, play: UInt8, byte2: UInt8, loopOn: UInt8, tempo: UInt32, locate: UInt32,
        loopStart: UInt32, loopEnd: UInt32, shuffle: UInt8, vintage: UInt8, byte22: UInt8
    ) {
        self.songMode = songMode
        self.play = play
        self.byte2 = byte2
        self.loopOn = loopOn
        self.tempo = tempo
        self.locate = locate
        self.loopStart = loopStart
        self.loopEnd = loopEnd
        self.shuffle = shuffle
        self.vintage = vintage
        self.byte22 = byte22
    }

    public static let payloadLen = 23

    /// Whether the Vintage sound model is selected (the DLL tests the byte against zero,
    /// 0x10023F2D and 0x10012C9F).
    public var isVintage: Bool {
        vintage != 0
    }

    /// The msg 36 payload (multi-byte values big-endian).
    public func payload() -> [UInt8] {
        var b = [UInt8](repeating: 0, count: Globals.payloadLen)
        b[0] = songMode
        b[1] = play
        b[2] = byte2
        b[3] = loopOn
        b.replaceSubrange(4..<8, with: beBytes(tempo))
        b.replaceSubrange(8..<12, with: beBytes(locate))
        b.replaceSubrange(12..<16, with: beBytes(loopStart))
        b.replaceSubrange(16..<20, with: beBytes(loopEnd))
        b[20] = shuffle
        b[21] = vintage
        b[22] = byte22
        return b
    }

    /// The globals of a msg 36 payload (`payload` read back); `b` is `payloadLen` bytes.
    public static func fromPayload(_ b: [UInt8]) -> Globals {
        precondition(b.count == payloadLen, "a msg 36 payload is 23 bytes")
        func u32At(_ i: Int) -> UInt32 {
            UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
        }
        return Globals(
            songMode: b[0], play: b[1], byte2: b[2], loopOn: b[3], tempo: u32At(4),
            locate: u32At(8), loopStart: u32At(12), loopEnd: u32At(16), shuffle: b[20],
            vintage: b[21], byte22: b[22])
    }
}

/// `to_be_bytes` of a u32.
func beBytes(_ v: UInt32) -> [UInt8] {
    [UInt8(v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8),
     UInt8(truncatingIfNeeded: v)]
}

/// One mixer channel. Channel c is 0 TB-303 #1, 1 TB-303 #2, 2 TR-808, 3 TR-909.
/// (`MixerChannel`)
public struct MixerChannel: Equatable, Sendable {
    /// Not automatable.
    public var enabled: UInt8 = 0
    public var level: UInt8 = 0
    public var pan: UInt8 = 0
    public var delaySend: UInt8 = 0
    /// The distortion insert on this channel (0/1).
    public var dist: UInt8 = 0

    public init(enabled: UInt8 = 0, level: UInt8 = 0, pan: UInt8 = 0, delaySend: UInt8 = 0, dist: UInt8 = 0) {
        self.enabled = enabled
        self.level = level
        self.pan = pan
        self.delaySend = delaySend
        self.dist = dist
    }
}

/// The mixer block (Docs/song_load.md section 4.1; DLL unpack `sub_10019DE0`). (`Mixer`)
public struct Mixer: Equatable, Sendable {
    /// Not automatable.
    public var master: UInt8
    /// 0 off, 1 the stereo compressor on the master, 2..5 the mono compressor on channel 0..3.
    public var compId: UInt8
    /// 0 off, 1..4 the PCF on channel 0..3.
    public var pcfId: UInt8
    /// Exactly 4.
    public var channels: [MixerChannel]

    public init(master: UInt8, compId: UInt8, pcfId: UInt8, channels: [MixerChannel]) {
        self.master = master
        self.compId = compId
        self.pcfId = pcfId
        self.channels = channels
    }

    public static let payloadLen = 29
    /// Mixer track controller of the compressor id.
    public static let ctrlCompId: UInt8 = 1
    /// Mixer track controller of the PCF id.
    public static let ctrlPcfId: UInt8 = 2

    /// The mixer track controller of channel `c`'s field `k` (0 level, 1 pan, 2 delay send,
    /// 3 dist): `6 + 6c + k`. The DLL's setParam (`0x10015C00`) decodes `(ctrl-5)/6` and
    /// `(ctrl-5)%6`.
    public static func channelCtrl(_ c: Int, _ k: Int) -> UInt8 {
        UInt8(truncatingIfNeeded: 6 + 6 * c + k)
    }

    /// The msg 41 `0/143` payload: master, comp id, PCF id, two zero bytes, then per channel
    /// enabled, level, pan, delay send, dist and a zero byte.
    public func payload() -> [UInt8] {
        var b = [UInt8](repeating: 0, count: Mixer.payloadLen)
        b[0] = master
        b[1] = compId
        b[2] = pcfId
        for (c, ch) in channels.prefix(4).enumerated() {
            let o = 5 + 6 * c
            b.replaceSubrange(o..<(o + 5), with: [ch.enabled, ch.level, ch.pan, ch.delaySend, ch.dist])
        }
        return b
    }
}

/// The delay (Docs/song_load.md section 4.2). Byte 5 is 0. (`Delay`, `param_block!`)
public struct Delay: Equatable, Sendable {
    /// The block as the DLL receives it; controller `c` of the track sets `params[c]`.
    public var params: [UInt8]
    public init(params: [UInt8]) { self.params = params }
    public static let payloadLen = 6
    public static let enabled = 0
    /// 1..32.
    public static let steps = 1
    /// 0 = triplet steps (1/3 beat), 1 = sixteenths (1/4 beat).
    public static let mode = 2
    public static let feedback = 3
    public static let pan = 4
    public func payload() -> [UInt8] { params }
}

/// The PCF (Docs/song_load.md section 4.3). Byte 7 is 0. (`Pcf`)
public struct Pcf: Equatable, Sendable {
    public var params: [UInt8]
    public init(params: [UInt8]) { self.params = params }
    public static let payloadLen = 8
    public static let enabled = 0
    public static let frequency = 1
    public static let resonance = 2
    public static let amount = 3
    public static let wave = 4
    public static let decay = 5
    /// 0 band-pass, 1 low-pass.
    public static let mode = 6
    public func payload() -> [UInt8] { params }
}

/// The distortion (Docs/song_load.md section 4.4). Byte 3 is 0. (`Distortion`)
public struct Distortion: Equatable, Sendable {
    public var params: [UInt8]
    public init(params: [UInt8]) { self.params = params }
    public static let payloadLen = 4
    public static let enabled = 0
    public static let amount = 1
    public static let shape = 2
    public func payload() -> [UInt8] { params }
}

/// The compressor (Docs/song_load.md section 4.5). Bytes 3 and 4 are always 127 and 0 (the
/// exe's defaults, `sub_42311F`); no file field or controller sets them. (`Compressor`)
public struct Compressor: Equatable, Sendable {
    public var params: [UInt8]
    public init(params: [UInt8]) { self.params = params }
    public static let payloadLen = 5
    public static let enabled = 0
    public static let amount = 1
    public static let threshold = 2
    public func payload() -> [UInt8] { params }
}

/// A TB-303 step as the DLL stores it: six bytes, each 0 or 1 except the note. (`Step303`)
public struct Step303: Equatable, Sendable {
    /// 0..12.
    public var note: UInt8 = 0
    public var slide: UInt8 = 0
    public var accent: UInt8 = 0
    /// Transpose up.
    public var up: UInt8 = 0
    /// Transpose down.
    public var down: UInt8 = 0
    /// 1 = rest: the note-on plays only when this is 0 (DLL 0x10023E04).
    public var rest: UInt8 = 0

    public init(note: UInt8 = 0, slide: UInt8 = 0, accent: UInt8 = 0, up: UInt8 = 0, down: UInt8 = 0, rest: UInt8 = 0) {
        self.note = note
        self.slide = slide
        self.accent = accent
        self.up = up
        self.down = down
        self.rest = rest
    }
}

/// A TB-303 pattern: 98 bytes in the DLL. (`Pattern303`)
public struct Pattern303: Equatable, Sendable {
    /// 0 = shuffle off (the step function then uses the unshuffled tick, 0x100253D0).
    public var shuffle: UInt8 = 0
    public var length: UInt8 = 0
    /// Exactly 16.
    public var steps: [Step303] = [Step303](repeating: Step303(), count: 16)

    public init(shuffle: UInt8 = 0, length: UInt8 = 0, steps: [Step303] = [Step303](repeating: Step303(), count: 16)) {
        self.shuffle = shuffle
        self.length = length
        self.steps = steps
    }

    public static let len = 98
}

/// A TB-303 (Docs/song_load.md section 4.6; DLL unpack `sub_10018EF0`). (`Tb303`)
public struct Tb303: Equatable, Sendable {
    /// Controllers 0..8 (enabled, pattern, tune, cutoff, resonance, envmod, decay, accent,
    /// waveform 0 saw / 1 square), then three zero bytes. Exactly 12.
    public var params: [UInt8]
    /// Exactly 32.
    public var patterns: [Pattern303]

    public init(params: [UInt8], patterns: [Pattern303]) {
        self.params = params
        self.patterns = patterns
    }

    public static let payloadLen = 12 + 32 * Pattern303.len
    public static let enabled = 0
    public static let pattern = 1
    public static let tune = 2
    public static let cutoff = 3
    public static let resonance = 4
    public static let envmod = 5
    public static let decay = 6
    public static let accent = 7
    public static let waveform = 8

    /// The msg 41 `1/39` (or `2/39`) payload.
    public func payload() -> [UInt8] {
        var b: [UInt8] = []
        b.reserveCapacity(Tb303.payloadLen)
        b += params
        for p in patterns {
            b += [p.shuffle, p.length]
            for s in p.steps {
                b += [s.note, s.slide, s.accent, s.up, s.down, s.rest]
            }
        }
        return b
    }
}

/// A drum pattern: 194 bytes in the DLL; `steps[s][i]` is step s of instrument column i.
/// (`DrumPattern`)
public struct DrumPattern: Equatable, Sendable {
    public var shuffle: UInt8 = 0
    public var length: UInt8 = 0
    /// 16 steps of 12 columns.
    public var steps: [[UInt8]] = [[UInt8]](repeating: [UInt8](repeating: 0, count: 12), count: 16)

    public init(shuffle: UInt8 = 0, length: UInt8 = 0, steps: [[UInt8]] = [[UInt8]](repeating: [UInt8](repeating: 0, count: 12), count: 16)) {
        self.shuffle = shuffle
        self.length = length
        self.steps = steps
    }

    public static let len = 194
}

/// A drum machine (`DrumMachine<P>`): the TR-808's parameter block is 32 bytes, the TR-909's 33
/// (Rust tells them apart by the const generic; here by `params.count`).
public struct DrumMachine: Equatable, Sendable {
    /// Controller c sets `params[c]`; the bytes after the last controller are 0.
    public var params: [UInt8]
    /// Exactly 32.
    public var patterns: [DrumPattern]

    public init(params: [UInt8], patterns: [DrumPattern]) {
        self.params = params
        self.patterns = patterns
    }

    public func payload() -> [UInt8] {
        var b: [UInt8] = []
        b.reserveCapacity(params.count + 32 * DrumPattern.len)
        b += params
        for p in patterns {
            b += [p.shuffle, p.length]
            for s in p.steps {
                b += s
            }
        }
        return b
    }
}

/// The TR-808 (Docs/song_load.md section 4.7): controllers 0..28 in RBS42 order, then three
/// zero bytes. Step columns AC, BD, SD, LT, MT, HT, RS, CP, CB, CY, OH, CH, each 0 or 1.
/// (`Tr808`)
public typealias Tr808 = DrumMachine
/// `Tr808::PAYLOAD_LEN`
public let tr808PayloadLen = 32 + 32 * DrumPattern.len
/// The TR-909 (Docs/song_load.md section 4.8): controllers 0..29 in RBS42 order, then three
/// zero bytes. Step columns AC, BD, SD, LT, MT, HT, RS, CP, CH, OH, CC, RC, each 0 off, 1 on,
/// 2 accented, 3 flam (the DLL step function `0x1002AAC0` reads them raw). (`Tr909`)
public typealias Tr909 = DrumMachine
/// `Tr909::PAYLOAD_LEN`
public let tr909PayloadLen = 33 + 32 * DrumPattern.len

/// A track event in engine ticks, as msg 37 delivers it. (`TrackEvent`)
public struct TrackEvent: Equatable, Sendable {
    /// A multiple of 24 below `maxTick`.
    public var tick: UInt32
    public var ctrl: UInt8
    public var value: UInt8

    public init(tick: UInt32, ctrl: UInt8, value: UInt8) {
        self.tick = tick
        self.ctrl = ctrl
        self.value = value
    }
}

/// One msg-37 batch as the exe sends it: `len` events of track `track`, the next ones after the
/// track's earlier batches. `len` is the header's `last - first`, the count the DLL checks
/// against the node pool (`sub_10021010`, Docs/song_load.md section 5). (`Batch`)
public struct Batch: Equatable, Sendable {
    public var track: UInt8
    public var len: UInt32

    public init(track: UInt8, len: UInt32) {
        self.track = track
        self.len = len
    }
}

/// Which reader of the exe built the song, which decides the device messages of the load.
/// (`LoadForm`)
public enum LoadForm: Equatable, Sendable {
    /// An RBS file (`sub_434D05`): the nine msg-41 blocks in `deviceBlocks` order.
    case rbs
    /// A ReBirth 1.x MIDI file (`sub_430BA0`, Docs/song_load.md section 12): no compressor and
    /// no 909 block (both keep the constructor's state), and after the 808 block the 909's
    /// `4/74 {0, 0}`, which sets its live enabled byte to 0 (DLL 0x1002BF12, like slot 11).
    /// RB1x.swift (`load1x`) builds it.
    case rb1x

    /// The devices whose msg-41 data block the load sends, in the exe's order.
    public var deviceBlocks: [Device] {
        switch self {
        case .rbs:
            [.mixer, .delay, .pcf, .distortion, .compressor, .tb303_1, .tb303_2, .tr808, .tr909]
        // sub_431747
        case .rb1x:
            [.mixer, .delay, .distortion, .pcf, .tb303_1, .tb303_2, .tr808]
        }
    }
}

/// Everything the engine holds for a song after the load. (`Song`)
public struct Song: Equatable, Sendable {
    /// The reader that built it.
    public var form: LoadForm
    /// The mod named in GLOB ("Standard ReBirth" for the built-in sounds). The message stream
    /// does not carry it; it selects the sample set the song is opened with (msg 52, m-2).
    public var modName: String
    public var globals: Globals
    public var mixer: Mixer
    public var delay: Delay
    public var pcf: Pcf
    public var dist: Distortion
    public var comp: Compressor
    /// Exactly 2.
    public var tb303: [Tb303]
    public var tr808: Tr808
    public var tr909: Tr909
    /// By track number (= `Device` id), sorted by tick as in the file; each track holds only
    /// the events the load accepted. Exactly 9.
    public var tracks: [[TrackEvent]]
    /// The msg-37 batches in the exe's send order (`Loaded.order`): batches of 1284 file events,
    /// track by track for an RBS file (`sub_436B6F`). `Engine.load` sends the events of `tracks`
    /// in these batches; events a batch does not cover (a song edited after the load, or a model
    /// built by hand with no batches) go as one more batch per track.
    public var batches: [Batch]

    /// The data block of device `dev` (the msg 41 payload after `dev, sub`).
    public func devicePayload(_ dev: Device) -> [UInt8] {
        switch dev {
        case .mixer: mixer.payload()
        case .tb303_1: tb303[0].payload()
        case .tb303_2: tb303[1].payload()
        case .tr808: tr808.payload()
        case .tr909: tr909.payload()
        case .delay: delay.payload()
        case .distortion: dist.payload()
        case .pcf: pcf.payload()
        case .compressor: comp.payload()
        }
    }
}

/// What `Engine.load` reads of a song: the load's messages are made of these alone. `Song` is
/// one. (`LoadSource`)
public protocol LoadSource {
    /// The reader that built the song, which decides the device messages.
    var form: LoadForm { get }
    /// The msg 36 globals.
    var globals: Globals { get }
    /// The msg 41 data block of `dev` (`Song.devicePayload`); asked only for the devices of
    /// `LoadForm.deviceBlocks`.
    func devicePayload(_ dev: Device) -> [UInt8]
    /// The tracks by number, as `Song.tracks`.
    var tracks: [[TrackEvent]] { get }
    /// The msg-37 batches, as `Song.batches`.
    var batches: [Batch] { get }
}

extension Song: LoadSource {}
