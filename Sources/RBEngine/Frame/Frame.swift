// The engine frame: the 64-frame block loop, the mixer, the int16 output conversion
// (Docs/initial_investigation.md sections 3 and 4) and, in Export.swift, the export driver.
// Follows crates/orb-engine/src/frame/mod.rs.
//
// The DLL's song object (ctor `sub_10011350`) renders through `sub_100139E0` (one
// `SafeSoundCallback` worth of frames, the leftover buffer and the int16 conversion), which calls
// the mixer block `sub_10013444` once per 64 frames; every 16 blocks that block runs the mixer
// update `sub_10012C14`. `Engine` is that song object: `Engine.render` is `sub_100139E0`,
// `Frame.block` is `sub_10013444`, `Frame.mixerUpdate` is `sub_10012C14`.
//
// The channel devices, the insert effects and the send effect plug in through the protocols
// `ChannelDevice`, `InsertEffect` and `SendEffect`, which share the slots the sequencer and the
// song messages call, `SongDevice`; `Silent`, `Bypass` and `IdleSend` are the placeholders until
// their tasks implement them. The mixer device is `MixerDevice`, and the sequencer
// (`Sequencer`) runs at the start of every block.
//
// Every computation follows the numerics rules: f64 arithmetic in the original's operand order,
// an f32 rounding at every `fstp dword`/`fst dword`, no FMA.
//
// Not ported (out of this port's scope; all off by default, so a render is the same without them): the
// plugin's output routing (`OutputRouting`, `Split`, `process_split`, the taps and
// `render_taps`, the echo lines, `SendEffect::echoes`), the preview's `snap_gains`, the panel's
// live messages (`frame/edit.rs`, `patterns_mut`), the player's `Retired` list of
// `set_samples` (step 7) and the web player's `build_id`.

/// Frames per block. (`BLOCK`)
public let blockLen = 64
/// One block of one mono bus: `blockLen` samples. (`Block`)
public typealias Block = [Float]
/// The most frames one `Engine.render` call renders (`cmp eax, 4000h` at 0x100139ED).
/// (`MAX_FRAMES`)
public let maxFrames = 0x4000
/// The mixer runs its update when `counter & 15 == 0` (0x10013453). (`UPDATE_PERIOD`)
public let updatePeriod: UInt32 = 16
/// The block counter's constructor value (0x1001145A). (`COUNTER_INIT`)
public let counterInit: UInt32 = 10
/// The sample rate (compare.rs `RATE`).
public let sampleRate = 44_100

// The constants of the mixer block, update and conversion, decoded from their bytes.
/// `dbl_10151F48`: the smoothing's "keep" factor.
let keep = Double(bitPattern: 0x3FED_C28F_5C28_F5C3)  // 0.93
/// `dbl_10151F50`: the smoothing's "take" factor.
let take = Double(bitPattern: 0x3FB1_EB85_1EB8_51EC)  // 0.07
/// `dbl_10151F58`: 1/32, the per-pair ramp step factor.
let ramp = Double(bitPattern: 0x3FA0_0000_0000_0000)
/// `dbl_10151F70`: the int16 scale.
let scale: Double = 32768.0
/// `flt_10151F78`, `flt_10151F7C`: the int16 clamp.
let clampHi = Float(bitPattern: 0x46FF_FE00)  // 32767.0
let clampLo = Float(bitPattern: 0xC700_0000)  // -32768.0
/// `flt_10151F30`, `flt_10151F44`: the 1e-6 the update adds to every target.
let offset = guardValue
/// `dbl_10151F20`: the Vintage send's factor.
let vintageSend: Double = 0.5
/// `dbl_10151F28`: 1e-6 as an f32 widened to f64 (`0x3EB0C6F7A0000000`).
let vintageOffset = Double(bitPattern: 0x3EB0_C6F7_A000_0000)
/// `flt_10151F34`: the meters' full scale.
let meterFull: Float = 1.0
/// `flt_10151F38`: the meters' decay per update.
let meterDecay = Float(bitPattern: 0x3F6B_851F)  // 0.92
/// `flt_10151F3C`: the meter byte scale.
let meterScale: Float = 127.0
/// `flt_10151F40`: the master gain factor.
let masterScale: Float = 2.0
/// The meter index step per block (`add eax, 17h` at 0x10013481).
let meterStep: UInt16 = 23

/// What every device and effect may read while it renders a block. (`BlockContext`)
public struct BlockContext {
    public var tables: Tables
    /// The song's meter sample index (`song+0xA0`), already advanced for this block; the
    /// devices' and effects' peak meters read their bus at this index (e.g. the delay,
    /// `sub_10003AD0(this)+160` in 0x1000F940).
    public var meterIndex: Int
    /// The song's tempo, BPM*1000 (`sub_1001FCF0`), which the delay's update reads.
    public var tempo: UInt32
    /// The tick of the song's position (`sub_1001F870`), already advanced by this block's
    /// sequencer step; the PCF's pattern step follows it (0x10016756). With the song stopped and
    /// the note-mode clock on (`Frame.noteClock`, not in the original) it is that clock's tick.
    public var tick: Int32
    /// The dword at an insert's entry `esp - 0x1C` when it is called (`Frame.stackWord`): the
    /// inserts are called from the same `esp` as the channel's audio slot (0x10013580,
    /// 0x100135C3), so it is what the PCF's uninitialised slot `var_1C` holds. nil outside a
    /// channel's inserts, or where it is not known.
    public var stackWord: Int32?

    public init(tables: Tables, meterIndex: Int, tempo: UInt32, tick: Int32, stackWord: Int32?) {
        self.tables = tables
        self.meterIndex = meterIndex
        self.tempo = tempo
        self.tick = tick
        self.stackWord = stackWord
    }
}

/// A block aborted by a CPU exception in the original: the PCF's division by a zero pattern
/// length (0x10016811), or a 303's, the 808's or the 909's (their step functions' `div`, OB-27).
/// `SafeSoundCallback` (0x1001AE40) runs the render inside a C++ `try` with a `catch (...)`
/// (FuncInfo 0x10152AD8, handler 0x1001B055), which catches the divide error; it resumes at
/// 0x1001B03D, past both the render and the zero fill of the buffer, so the call returns with the
/// int16 buffer as the caller left it and with the song's state as far as the block got.
/// (`Fault`)
public enum Fault: Error, Equatable, Sendable, CustomStringConvertible {
    /// The PCF's step `q % len` (`idiv` at 0x10016811) with a pattern length of 0: the 17 waves
    /// 55, 111 and 113..127 read one past the 55 patterns.
    case pcfZeroLength(wave: UInt8)
    /// A 303's, the 808's or the 909's step function with a current pattern of length 0: the
    /// unsigned `(t - base) mod (48*len)` by `div` (303 0x10025423, 808 0x10027713, 909
    /// 0x1002AB49) divides by zero before anything is stored, so the device never leaves the
    /// pattern; the clock's step loop (0x1001F464) is left before the last tick is stored
    /// (0x1001F479), so every later block faults there again (`SongDevice.step`).
    case patternZeroLength(device: Device, pattern: UInt8)

    /// The address of the faulting division.
    public var address: UInt32 {
        switch self {
        case .pcfZeroLength: 0x1001_6811
        case .patternZeroLength(let device, _):
            switch device {
            case .tr808: 0x1002_7713
            case .tr909: 0x1002_AB49
            default: 0x1002_5423
            }
        }
    }

    public var description: String {
        switch self {
        case .pcfZeroLength(let wave):
            return "the PCF's wave \(wave) has pattern length 0 and divides by zero (0x10016811)"
        case .patternZeroLength(let device, let pattern):
            let name =
                switch device {
                case .tb303_1: "303 1"
                case .tb303_2: "303 2"
                case .tr808: "808"
                default: "909"
                }
            let hex = String(address, radix: 16, uppercase: true)
            let padded = String(repeating: "0", count: max(0, 8 - hex.count)) + hex
            return "the \(name)'s pattern \(patternName(pattern)) has length 0 and divides by zero (0x\(padded))"
        }
    }
}

/// A step function's division by a pattern length of 0 (`Fault.patternZeroLength`): the
/// device's current pattern, 0..255. (`ZeroLength`)
public struct ZeroLength: Error, Equatable, Sendable {
    public var pattern: UInt8

    public init(pattern: UInt8) {
        self.pattern = pattern
    }
}

/// A pattern's panel name, `A1`..`D8` for 0..31; past them its number. (`pattern_name`)
func patternName(_ p: UInt8) -> String {
    if p < 32 {
        let letter = Character(UnicodeScalar(UInt8(ascii: "A") + p / 8))
        return "\(letter)\(p % 8 + 1)"
    }
    return "\(p)"
}

/// The faults of an `Engine`'s render calls: the first one and how many calls faulted.
/// (`FaultRecord`)
public struct FaultRecord: Equatable, Sendable {
    /// The first fault.
    public var first: Fault
    /// The block it ended, counted from 0 over every block the engine started (`Frame.blocks`).
    public var block: UInt64
    /// The render calls that faulted (each left its int16 buffer unwritten).
    public var calls: UInt64
}

/// A msg-37 batch the DLL refused (`sub_10021010`: more events than free nodes in the pool,
/// reply `['K', 22]`). The exe then throws `XOutOfMemory` (0x436E95, 1.x 0x430305), sends no
/// further batch and no msg 32, shows the alert "There is not enough memory for opening the
/// Song." and opens no song window (Docs/song_load.md section 5.2). (`LoadRefused`)
public struct LoadRefused: Error, Equatable, Sendable, CustomStringConvertible {
    /// The batch's track.
    public var track: UInt8
    /// The header's `first`: the track's events before the batch.
    public var first: UInt32
    /// The batch's event count (`last - first`).
    public var count: UInt32
    /// The pool's free nodes it was checked against.
    public var free: UInt32

    /// The exe's alert text (sub_40B575, alert id 0x1DCF592A).
    public static let alert = "There is not enough memory for opening the Song."

    public var description: String {
        "There is not enough memory for opening the Song (the engine refused \(count) events of "
            + "track \(track) after its first \(first): \(free) nodes free of \(poolNodes))"
    }
}

/// The device vtable slots that the sequencer and the song messages call (`CDevice`, vtable
/// 0x10032DB4; the 303 0x10033FD4, the 808 0x10034154, the 909 0x10034294). (`SongDevice`)
///
/// **Timing.** Every call arrives between two blocks: the sequencer runs at the start of a block,
/// after the mixer update and before any device renders (0x1001346A), and song messages are
/// applied at the start of a `SafeSoundCallback` call. A step, a note and a parameter change
/// therefore take effect at sample 0 of the next block the device renders; the original has no
/// sub-block positions. Within one block the sequencer makes every set-param call (track order,
/// then list order) before any step call (song order).
///
/// Slots 1..3 are no-ops (`retn` at 0x10010380, 0x1001BF40, 0x10012C00) for the mixer, the delay
/// and the inserts; only the 303s, the 808 and the 909 override them.
///
/// Swift: the devices are classes, shared by reference as Rust's `Box<dyn ...>`; the protocol
/// extension gives the Rust trait's default bodies.
public protocol SongDevice: AnyObject {
    /// Slot 1: the clock reached a new tick (0x1001F464): `tick` is `trunc(pos)`, `shuffled` its
    /// shuffled tick (`shuffled(_:_:)`), `tempo` the song's BPM*1000. Called in every block whose
    /// tick passed the last one, playing, in either mode; the 303's step function uses
    /// `shuffled` when the pattern's shuffle flag is set (0x100253D0). A current pattern of
    /// length 0 is the original's divide error (`Fault.patternZeroLength`): it throws, with
    /// nothing changed.
    func step(_ tick: Int32, _ shuffled: Int32, _ tempo: Int32) throws(ZeroLength)
    /// Slot 2: the position moved to `tick` (locate, the loop wrap, pattern mode). `now` is
    /// `trunc(pos)` of the song's position at the call (`sub_1001F870`), which the 303's slot 2
    /// reads instead of its argument (0x100255E9); it differs from `tick` at the loop wrap and
    /// when pattern mode is entered.
    func relocate(_ tick: Int32, _ now: Int32)
    /// Slot 3: play started (0x1001F7E4); `now` is `trunc(pos)` (the 303 reads it, 0x100255B9).
    func start(_ now: Int32)
    /// Slot 4: stop (`sub_10021840`, only when the song was playing).
    func stop()
    /// Slot 5: msg 33's reset (0x100141D2).
    func reset()
    /// Slot 6: note-off and silence (song switch, `sub_10013D40`). The delay's slot 6
    /// (0x100100E0) clears the process-global delay buffer only.
    func silence()
    /// Slot 9: the song mode changed (`sub_10013FB0`).
    func setSongMode(_ on: Bool)
    /// Slot 10 with the device's data `sub` (song msg 41): the parameter and pattern block of
    /// `Song.devicePayload`. `songMode` is the global byte 0 (`sub_1001FCB0`), which decides
    /// whether the block also goes live (Docs/song_load.md section 4).
    func data(_ payload: [UInt8], _ songMode: Bool)
    /// Slot 11: set controller `ctrl` (a track event, the chase).
    func setParam(_ ctrl: UInt8, _ value: UInt8)
    /// Slot 10 with the device's `{ctrl, v}` sub, the panel's knobs and switches
    /// (Docs/song_load.md section 4.10): for every controller slot 11 accepts, the same store.
    /// The 303, 808 and 909 override it for their one extra byte.
    func paramMessage(_ ctrl: UInt8, _ value: UInt8)
    /// Not a slot: the song's sound-model byte (`song+0x16D`, msg 36 byte 21) changed. The 303
    /// reads the byte at note-on, note-off and in its audio (`sub_10013DA0()+0x15`).
    func setSoundModel(_ vintage: Bool)
    /// Slots 7 and 8, called once on every device by the song ctor (0x10011941, 0x10011985,
    /// slot 8 with tick 0) with the device's own track: `quantise`, then `insertPattern` at tick
    /// 0.
    func initTrack(_ track: inout TrackMut)
    /// Slot 7 (the song ctor, 0x10011941): the 303s', 808's and 909's (0x10026C40) quantise
    /// controllers 0 and 1 of the track to a bar; every other device's is the no-op 0x1000F4E0.
    func quantise(_ track: inout TrackMut)
    /// Slot 8: an event at `tick` of every automatable controller with the pattern-mode copy's
    /// value, into the device's own track (`sub_1001F900` → `sub_10014750`, in the device's
    /// controller order). The song ctor calls it with tick 0 (0x10011985), song msg 28 with 0
    /// (0x10012405) and msg 29 with the loop start (0x100124B5).
    func insertPattern(_ track: inout TrackMut, _ tick: Int32)
    /// Not a slot: the live parameter block, the bytes the audio reads and the panel polls
    /// (controllers by number, plus the bytes the device writes itself: the 303's, 808's and
    /// 909's last step at 9, 29 and 30, the delay's meter at 5). Empty for a placeholder; the
    /// mixer's live set is `MixerDevice.live`.
    var live: [UInt8] { get }
    /// Not a slot: the pattern-mode copy of the parameter block (the 303's, 808's and 909's
    /// `+0x30`, the delay's `+0x3A`, the distortion's and the compressor's `+0x3D`, the PCF's
    /// `+0x40`), indexed as `live`. Empty for a placeholder.
    var patternParams: [UInt8] { get }
    /// Not a slot: the parameter block the device's whole-block query replies with, which the
    /// exe's save writes into the song file (Docs/song_load.md section 4.10): in pattern mode the
    /// query first copies the live block into the pattern copy, so it is the live block; in song
    /// mode it is the pattern copy as it is.
    func savedBlock(_ songMode: Bool) -> [UInt8]
}

extension SongDevice {
    public func step(_ tick: Int32, _ shuffled: Int32, _ tempo: Int32) throws(ZeroLength) {}
    public func relocate(_ tick: Int32, _ now: Int32) {}
    public func start(_ now: Int32) {}
    public func stop() {}
    public func reset() {}
    public func silence() {}
    public func setSongMode(_ on: Bool) {}
    public func data(_ payload: [UInt8], _ songMode: Bool) {}
    public func setParam(_ ctrl: UInt8, _ value: UInt8) {}
    public func paramMessage(_ ctrl: UInt8, _ value: UInt8) {
        setParam(ctrl, value)
    }
    public func setSoundModel(_ vintage: Bool) {}
    public func initTrack(_ track: inout TrackMut) {
        quantise(&track)
        insertPattern(&track, 0)
    }
    public func quantise(_ track: inout TrackMut) {}
    public func insertPattern(_ track: inout TrackMut, _ tick: Int32) {}
    public var live: [UInt8] { [] }
    public var patternParams: [UInt8] { [] }
    public func savedBlock(_ songMode: Bool) -> [UInt8] {
        songMode ? patternParams : live
    }
}

/// A mixer channel's sound source: TB-303 #1, #2, TR-808 or TR-909. (`ChannelDevice`)
public protocol ChannelDevice: SongDevice {
    /// Vtable slot 14 (0x10013580): render one block into `bus`, overwriting all of it.
    func process(_ bus: inout Block, _ ctx: BlockContext)
    /// Song msg 19 (the mod change, `sub_10028290` on the 808): the drum machines take the sample
    /// table `samples` (the voices fall silent first); the old table and the samples the voices
    /// held go into `retired`. The 303s and the placeholders ignore it.
    func setSamples(_ samples: SampleSet, _ retired: inout Retired)
    /// Not a slot: the pattern the device plays (the 303's `+0xC94`, the 808's `+0x18D0`, the
    /// 909's `+0x18D3`), latched from controller 1 at a bar line. nil for a placeholder.
    var playingPattern: UInt8? { get }
    /// Not a slot: the dword slot 14 leaves at its entry `esp - 0x1C` in every block, whatever
    /// the device's state (the return address of its last call, which is made from
    /// `esp0 - 0x18`), or nil when the audio slot does not write that stack address: the 303s'
    /// 0x10023F10 (task-072). `Frame.stackWord` takes it.
    var stackWord: Int32? { get }
    /// Not in the original (task-200, the plugin's note mode, Docs/plugin.md section 9): a MIDI
    /// note-on (`velocity` 1..127) plays the device through its own step machinery, by the note
    /// mapping of Docs/midi.md section 5. Only for a stopped song (`Engine.liveNote`).
    func liveNoteOn(_ note: UInt8, _ velocity: UInt8)
    /// Not in the original: a MIDI note-off for `liveNoteOn`.
    func liveNoteOff(_ note: UInt8)
    /// Not in the original (task-258): every note `liveNoteOn` holds is let go (the plugin's
    /// all-notes-off and all-sound-off, the host's stop).
    func liveNotesOff()
    /// Not in the original: which of the device's sounds are sounding after the last block and
    /// whether their last hit had accent (the plugin's note-mode lights, task-202). Empty for
    /// the 303s and the placeholders.
    var sounding: Sounding { get }
    /// `sounding`'s parts, read without making a `Sounding` (whose hit counts are an array), for
    /// the player's snapshot in the audio callback: the mask, the
    /// accent bits, and the hit counts as the device keeps them (empty for the 303s and the
    /// placeholders).
    var soundingMask: UInt32 { get }
    var soundingAccent: UInt32 { get }
    var soundingHits: [UInt32] { get }
    /// Not in the original (task-218): the device's `Gate`. Off for the placeholders.
    var gate: Gate { get }
    /// Not in the original (task-218, `Engine.setGate`): the device's gate becomes `g` at the
    /// song's position `c`. Off: the original's path. On and closed: the device steps no more;
    /// `Frame.block` fades its bus out over the next block, then runs slot 6 and zeroes the bus.
    /// On and open (opening, or another pattern): the gate's pattern plays from the position
    /// (the pattern, `patStart` and the enable latch as slot 2 sets them; a 303's sounding note
    /// ends), and the bar line and slot 2 latch it instead of controller 1. The step at the
    /// position triggers at once (slot 1 runs while the song plays; a 303's note then ends by the
    /// step's end), unless the next step is within the snap window (`gateArm`), which then
    /// triggers on time. The placeholders ignore it.
    func setGate(_ g: Gate, _ c: GateClock)
    /// Not a slot: runs `body` on the 32 patterns as the data block holds them (the 303's
    /// `+0x3C`, the 808's `+0x50`, the 909's `+0x51`), which the panel's pattern messages write
    /// (`PatternShape`); false, without running it, for a placeholder. (`patterns_mut`)
    func patternsMut(_ body: (inout [UInt8]) -> Void) -> Bool
}

extension ChannelDevice {
    public func patternsMut(_ body: (inout [UInt8]) -> Void) -> Bool { false }
    public var playingPattern: UInt8? { nil }
    public var stackWord: Int32? { nil }
    public func setSamples(_ samples: SampleSet, _ retired: inout Retired) {}
    public func liveNoteOn(_ note: UInt8, _ velocity: UInt8) {}
    public func liveNoteOff(_ note: UInt8) {}
    public func liveNotesOff() {}
    public var sounding: Sounding { Sounding() }
    public var soundingMask: UInt32 { 0 }
    public var soundingAccent: UInt32 { 0 }
    public var soundingHits: [UInt32] { [] }
    public var gate: Gate { Gate() }
    public func setGate(_ g: Gate, _ c: GateClock) {}
}

/// Not in the original (task-218): the song's position when a gate changes (`Engine.setGate`).
/// (`GateClock`)
public struct GateClock: Equatable, Sendable {
    /// The tick, its shuffled tick, and the tempo, as the step loop passes them to slot 1.
    public var now: Int32
    public var shuffled: Int32
    public var tempo: Int32
    /// The song plays.
    public var playing: Bool
    /// How far the position is past `now` (the fractional tick) plus the snap window, in ticks:
    /// a step that starts within this many ticks of `now` is the one that plays.
    public var lead: Double

    public init(now: Int32, shuffled: Int32, tempo: Int32, playing: Bool, lead: Double) {
        self.now = now
        self.shuffled = shuffled
        self.tempo = tempo
        self.playing = playing
        self.lead = lead
    }
}

/// The snap window of a gate opening (task-218, the user's choice of 2026-11-16): a note-on
/// within this time before a step boundary takes that step instead of the one it falls in.
/// (`GATE_SNAP_MS`)
public let gateSnapMs: Double = 5.0
/// The window's cap in ticks, a quarter of a step: at very fast tempos 5 ms would be most of a
/// step (at 999 BPM a step lasts 15 ms). (`GATE_SNAP_MAX_TICKS`)
public let gateSnapMaxTicks: Double = 12.0

/// Not in the original (task-218): whether a gate opening in pattern `p` (its header: the
/// shuffle flag, the length) of a step device whose pattern starts at tick `base`, at `c`, plays
/// the step at the position (nil; also for a pattern of no length) or waits for the next step,
/// which starts within `c.lead` ticks (`v`, the pattern position as slot 1 computes it).
/// (`gate_arm`, whose `Ok(())` is nil and `Err(v)` is `v`)
func gateArm(_ p: ArraySlice<UInt8>, _ base: Int32, _ c: GateClock) -> Int32? {
    let p0 = p[p.startIndex]
    let p1 = p[p.startIndex + 1]
    let t = p0 != 0 ? c.shuffled : c.now
    let period = 48 * UInt32(p1)
    if period == 0 {
        return nil
    }
    let v = Int32(bitPattern: UInt32(bitPattern: t &- base) % period)
    if Double(48 - v % 48) <= c.lead {
        return v
    }
    return nil
}

/// The plugin's Gate Pattern Mode on one pattern section (not in the original; task-218,
/// Docs/plugin.md section 11): the section sounds only while the gate is open, and then plays the
/// gate's pattern, from the moment it opens. (`Gate`)
public struct Gate: Equatable, Sendable {
    /// The gate is in use; off (the default) is the original's behavior.
    public var on = false
    /// The gate is open (only read when `on`).
    public var open = false
    /// The pattern it plays while open, 0..31.
    public var pattern: UInt8 = 0

    public init(on: Bool = false, open: Bool = false, pattern: UInt8 = 0) {
        self.on = on
        self.open = open
        self.pattern = pattern
    }

    /// On and closed: the device is silent and does not step.
    public var closed: Bool { on && !open }

    /// The pattern the bar line and slot 2 latch: the gate's while it is on and open, else the
    /// pattern controller's `ctrl`.
    public func latch(_ ctrl: UInt8) -> UInt8 {
        on && open ? pattern : ctrl
    }

    /// The change from `old` to `self` opens the gate or switches it to another pattern.
    public func starts(_ old: Gate) -> Bool {
        on && open && (!old.on || !old.open || old.pattern != pattern)
    }

    /// The change from `old` to `self` closes an open (or unused) gate.
    public func stops(_ old: Gate) -> Bool {
        closed && !old.closed
    }
}

/// What a drum machine sounds (not in the original; task-200): bit `n` of `mask` is set while
/// sound `n` is sounding; bit `n` of `ac` is set when the sound's last hit had accent. `hits[n]`
/// counts the hits of sound `n` (wrapping). (`Sounding`)
public struct Sounding: Equatable, Sendable {
    public var mask: UInt32 = 0
    public var ac: UInt32 = 0
    public var hits = [UInt32](repeating: 0, count: 16)

    public init() {}
}

/// The gain from which a drum voice counts as sounding: -60 dB of full scale. (`AUDIBLE`)
public let audible: Double = 0.001

/// An insert effect: the distortion, the PCF or the compressor. (`InsertEffect`)
public protocol InsertEffect: SongDevice {
    /// Slot 15 (0x100135C3): process a channel bus in place.
    func process(_ bus: inout Block, _ ctx: BlockContext)
    /// Slot 14 (0x100138AC): process the master in place (only the compressor sits there).
    func processStereo(_ l: inout Block, _ r: inout Block, _ ctx: BlockContext)
    /// Slot 16 (0x100130B2): the parameter update, run by every mixer update.
    func update(_ ctx: BlockContext)
    /// Not a slot: the fault of the last `process`, if it faulted; reading it clears it. Only
    /// the PCF faults.
    func faulted() -> Fault?
    /// Not a slot: the dword the last `process` left at its entry `esp - 0x1C`
    /// (`Frame.stackWord`), `prev` when it did not write there.
    func stackWord(_ prev: Int32?) -> Int32?
}

extension InsertEffect {
    public func processStereo(_ l: inout Block, _ r: inout Block, _ ctx: BlockContext) {}
    public func update(_ ctx: BlockContext) {}
    public func faulted() -> Fault? { nil }
    public func stackWord(_ prev: Int32?) -> Int32? { prev }
}

/// The send effect (the delay). (`SendEffect`)
public protocol SendEffect: SongDevice {
    /// Slot 14 (0x10013865): read the send bus, add into the master and refill the send bus with
    /// `guardValue` (the delay does that in both its enabled and disabled paths, 0x1000F940).
    func process(_ send: inout Block, _ l: inout Block, _ r: inout Block, _ ctx: BlockContext)
    /// Not a slot: the dword the last `process` left at the channel slots' `esp - 0x1C`
    /// (`Frame.stackWord`), `prev` when it did not write there; `outEnd` is `Frame.outEnd`.
    func stackWord(_ outEnd: Int32?, _ prev: Int32?) -> Int32?
}

extension SendEffect {
    public func stackWord(_ outEnd: Int32?, _ prev: Int32?) -> Int32? { prev }
}

/// The song's devices, in the roles the mixer gives them. (`Devices`)
public final class Devices {
    /// Device 0, the mixer device (`CMixerDevice`, vtable 0x10033214), whose parameters the
    /// mixer update reads.
    public var mixer: MixerDevice
    /// Channel c's source: 0 TB-303 #1, 1 TB-303 #2, 2 TR-808, 3 TR-909 (`song+0x1C8` list,
    /// filled by `sub_10014064` in the ctor's order).
    public var channels: [any ChannelDevice]
    public var dist: any InsertEffect
    public var pcf: any InsertEffect
    public var comp: any InsertEffect
    public var delay: any SendEffect
    /// The process globals the devices share (the drum counters, the delay line); a caller may
    /// preset them before an export (`ProcessState.setDrumCounters`).
    public var process: ProcessState

    public init(
        mixer: MixerDevice, channels: [any ChannelDevice], dist: any InsertEffect,
        pcf: any InsertEffect, comp: any InsertEffect, delay: any SendEffect, process: ProcessState
    ) {
        self.mixer = mixer
        self.channels = channels
        self.dist = dist
        self.pcf = pcf
        self.comp = comp
        self.delay = delay
        self.process = process
    }

    /// Placeholders everywhere: silent sources, bypassing inserts, an idle send.
    public static func placeholders() -> Devices {
        Devices(
            mixer: MixerDevice(), channels: (0..<4).map { _ in Silent() }, dist: Bypass(),
            pcf: Bypass(), comp: Bypass(), delay: IdleSend(), process: ProcessState())
    }

    /// The engine's devices: `implementedWith(samples:_:)`'s on a new process state. The drum
    /// machines need the sample set `samples`; without one they stay silent placeholders.
    /// (`implemented`)
    public static func implemented(samples: SampleSet? = nil) -> Devices {
        implementedWith(samples: samples, ProcessState())
    }

    /// `Devices.implemented` sharing the process globals `process` (the drum counters and the
    /// delay line) with the songs already built on it: in the original every song of the
    /// process shares the DLL's globals (Process.swift). Every device is the engine's own: the
    /// TB-303s, the delay, the distortion, the PCF and the compressor always; with `samples`,
    /// channel 2 is the TR-808 and channel 3 the TR-909, and without, both stay silent
    /// placeholders. (`implemented_with`)
    public static func implementedWith(samples: SampleSet? = nil, _ process: ProcessState) -> Devices {
        let d = placeholders()
        d.process = process
        d.channels[0] = Tb303Device()
        d.channels[1] = Tb303Device()
        d.delay = DelayDevice(process)
        d.dist = DistDevice()
        d.pcf = PcfDevice()
        d.comp = CompDevice()
        if let samples {
            d.channels[2] = Tr808Device(samples, process)
            d.channels[3] = Tr909Device(samples, process)
        }
        return d
    }

    /// The device with id `d` (`sub_10011E60`, `sub_10012B40`: the device list searched by id).
    /// (`device_mut`)
    public func device(_ d: Device) -> any SongDevice {
        switch d {
        case .mixer: mixer
        case .tb303_1: channels[0]
        case .tb303_2: channels[1]
        case .tr808: channels[2]
        case .tr909: channels[3]
        case .delay: delay
        case .distortion: dist
        case .pcf: pcf
        case .compressor: comp
        }
    }

    /// Calls `f` on every device in the song's device order (`song+0x18C`, `song+0x1C4`
    /// entries, filled in the ctor's order: mixer, 303, 303, 808, 909, delay, dist, PCF, comp),
    /// which every loop over the devices uses.
    public func forEach(_ f: (any SongDevice) -> Void) {
        f(mixer)
        for d in channels {
            f(d)
        }
        f(delay)
        f(dist)
        f(pcf)
        f(comp)
    }

    /// Slot 1 on every device in `forEach`'s order (the clock's step loop
    /// 0x1001F433..0x1001F473): a step that divides by zero ends the loop there, as the
    /// original's exception does, so the devices after it do not step.
    public func stepAll(_ tick: Int32, _ shuffled: Int32, _ tempo: Int32) throws(Fault) {
        func run(_ d: any SongDevice, _ id: Device) throws(Fault) {
            do {
                try d.step(tick, shuffled, tempo)
            } catch {
                throw .patternZeroLength(device: id, pattern: error.pattern)
            }
        }
        try run(mixer, .mixer)
        for (c, d) in channels.enumerated() {
            try run(d, Device.fromId(1 + UInt8(c))!)
        }
        try run(delay, .delay)
        try run(dist, .distortion)
        try run(pcf, .pcf)
        try run(comp, .compressor)
    }

    /// Slot 4 on every device.
    public func stopAll() {
        forEach { $0.stop() }
    }

    /// Slot 5 on every device (msg 33, 0x100141BA..0x100141E5).
    public func resetAll() {
        forEach { $0.reset() }
    }

    /// Slot 6 on every device (`sub_10013D40`).
    public func silenceAll() {
        forEach { $0.silence() }
    }
}

/// A placeholder source that outputs zeros: what an idle TR-808 or TR-909 outputs (their audio
/// slots 0x100280B0 and 0x1002B6F0 zero the bus, and a voice that is not active adds nothing: the
/// tests of its byte `+8` at 0x1001E4D7, 0x1001E707, 0x1001E9A7; task-023). (`Silent`)
public final class Silent: ChannelDevice {
    public init() {}

    public func process(_ bus: inout Block, _ ctx: BlockContext) {
        for i in bus.indices {
            bus[i] = 0
        }
    }
}

/// A placeholder insert that leaves the signal alone. (`Bypass`)
public final class Bypass: InsertEffect {
    public init() {}

    public func process(_ bus: inout Block, _ ctx: BlockContext) {}
}

/// A placeholder send effect that only refills the send bus, as the delay does (0x1000F940; the
/// disabled delay adds nothing to the master). (`IdleSend`)
public final class IdleSend: SendEffect {
    public init() {}

    public func process(_ send: inout Block, _ l: inout Block, _ r: inout Block, _ ctx: BlockContext) {
        for i in send.indices {
            send[i] = guardValue
        }
    }
}

/// One mixer channel's parameters (the mixer device's channel block, `sub_10015D10`: mixer
/// `+0x40 + 6c`). (`ChannelParams`)
public struct ChannelParams: Equatable, Sendable {
    public var enabled: UInt8
    public var level: UInt8
    public var pan: UInt8
    public var send: UInt8
    public var dist: UInt8

    /// The mixer device ctor's values (`sub_10019D50`): enabled, level 100, centered, no send, no
    /// distortion.
    public init(enabled: UInt8 = 1, level: UInt8 = 100, pan: UInt8 = 64, send: UInt8 = 0, dist: UInt8 = 0) {
        self.enabled = enabled
        self.level = level
        self.pan = pan
        self.send = send
        self.dist = dist
    }
}

/// The mixer device's parameters, which the mixer update reads (`sub_10015D30`: mixer `+0x30`).
/// (`MixerParams`)
public struct MixerParams: Equatable, Sendable {
    public var master: UInt8
    /// 0 off, 1 the master, 2..5 channel 0..3.
    public var compId: UInt8
    /// 0 off, 1..4 channel 0..3.
    public var pcfId: UInt8
    /// Exactly 4.
    public var channels: [ChannelParams]

    /// The mixer device ctor's values (`sub_10015400` → `sub_10019CC0`: master 100, comp and PCF
    /// off).
    public init() {
        master = 100
        compId = 0
        pcfId = 0
        channels = [ChannelParams](repeating: ChannelParams(), count: 4)
    }

    /// `From<&song::Mixer>`.
    public init(_ m: Mixer) {
        master = m.master
        compId = m.compId
        pcfId = m.pcfId
        channels = m.channels.map {
            ChannelParams(enabled: $0.enabled, level: $0.level, pan: $0.pan, send: $0.delaySend, dist: $0.dist)
        }
    }

    /// The msg 41 `0/143` block (`sub_10019DE0`): master, comp id, PCF id, two unused bytes,
    /// then per channel enabled, level, pan, send, dist and an unused byte.
    static func fromPayload(_ b: [UInt8]) -> MixerParams {
        var p = MixerParams()
        p.setPayload(b)
        return p
    }

    /// `fromPayload` into this set's own storage (the audio callback runs it: a new set would
    /// allocate its channels).
    mutating func setPayload(_ b: [UInt8]) {
        master = b[0]
        compId = b[1]
        pcfId = b[2]
        for c in 0..<4 {
            let o = 5 + 6 * c
            channels[c] = ChannelParams(
                enabled: b[o], level: b[o + 1], pan: b[o + 2], send: b[o + 3], dist: b[o + 4])
        }
    }

    /// `self = p` into this set's own storage (an assignment would share the channels, and the
    /// next write into them would copy them in the audio callback).
    mutating func copy(from p: MixerParams) {
        master = p.master
        compId = p.compId
        pcfId = p.pcfId
        copyInto(&channels, p.channels)
    }
}

/// The mixer device (`CMixerDevice`, vtable 0x10033214, ctor `sub_10015400`): the live
/// parameters at `+0x30`, which the mixer update reads, and the pattern-mode copy at `+0x58`.
/// (`MixerDevice`)
public final class MixerDevice: SongDevice {
    public var live = MixerParams()
    public var pattern = MixerParams()

    public init() {}

    /// The set the mixer's whole-block query 138 (0x100155DA) replies with, which the exe's save
    /// (`sub_438BCE`, 0x438C1A) writes into the song file: pattern mode first copies the whole
    /// live set into the pattern copy (0x100155F4), song mode only the live master and channel
    /// enables (0x10015635..0x10015662), which no controller reaches; the reply is the pattern
    /// copy (0x10015671). The mixer view's query 137 (0x10015589) replies the live set.
    public func saved(_ songMode: Bool) -> MixerParams {
        if !songMode {
            return live
        }
        var p = pattern
        p.master = live.master
        for c in 0..<4 {
            p.channels[c].enabled = live.channels[c].enabled
        }
        return p
    }

    /// Slot 9, 0x10016280: entering song mode saves the live set into the pattern copy; leaving
    /// it carries the live master and channel enables into the pattern copy, then restores the
    /// live set from it.
    public func setSongMode(_ on: Bool) {
        if on {
            pattern.copy(from: live)
        } else {
            pattern.master = live.master
            for c in 0..<4 {
                pattern.channels[c].enabled = live.channels[c].enabled
            }
            live.copy(from: pattern)
        }
    }

    /// Msg 143, 0x1001588F: the block goes into the pattern copy; then song mode copies only the
    /// master and the channel enables live (no controller reaches them), pattern mode all of it.
    public func data(_ payload: [UInt8], _ songMode: Bool) {
        pattern.setPayload(payload)
        if songMode {
            live.master = pattern.master
            for c in 0..<4 {
                live.channels[c].enabled = pattern.channels[c].enabled
            }
        } else {
            live.copy(from: pattern)
        }
    }

    /// Slot 8, 0x100160F0, at `tick` (slot 7 is the no-op 0x1000F4E0): the pattern copy's
    /// compressor id (controller 1, `+0x5C`) and PCF id (2, `+0x60`), then for each channel c its
    /// level, pan, send and dist (`6..9 + 6c`, `+0x69..+0x6C + 6c`) inserted into the mixer's
    /// track (`sub_1001F900`). The master and the enables have no controller.
    public func insertPattern(_ track: inout TrackMut, _ tick: Int32) {
        let p = pattern
        track.insert(tick, 1, p.compId)
        track.insert(tick, 2, p.pcfId)
        for (c, ch) in p.channels.enumerated() {
            let base = 5 + 6 * UInt8(c)
            track.insert(tick, base + 1, ch.level)
            track.insert(tick, base + 2, ch.pan)
            track.insert(tick, base + 3, ch.send)
            track.insert(tick, base + 4, ch.dist)
        }
    }

    /// Slot 11, 0x10015C00: controller 1 is the compressor id, 2 the PCF id, and `5 + 6c + k`
    /// sets channel c's field k (1 level, 2 pan, 3 send, 4 dist); field 0 (enabled) and the
    /// controllers below 5 are not set. The exe accepts only 1, 2 and `6..9 + 6c` (c = 0..3) on
    /// track 0 at load (`sub_42F8F0`, Docs/song_load.md section 5; `controlRange`), so c is at
    /// most 3 (a larger c would write past the channel blocks in the original).
    public func setParam(_ ctrl: UInt8, _ value: UInt8) {
        switch ctrl {
        case 1: live.compId = value
        case 2: live.pcfId = value
        default:
            let x = Int32(ctrl) - 5
            // `(x / 6) as u8 as usize`, `(x % 6) as u8`
            let c = Int(UInt8(truncatingIfNeeded: x / 6))
            let k = UInt8(truncatingIfNeeded: x % 6)
            if c < live.channels.count {
                switch k {
                case 1: live.channels[c].level = value
                case 2: live.channels[c].pan = value
                case 3: live.channels[c].send = value
                case 4: live.channels[c].dist = value
                default: break
                }
            }
        }
    }

    /// The mixer has no `{ctrl, v}` message: its live messages are 145 and 147 (`setMaster`,
    /// `setEnabled`).
    public func paramMessage(_ ctrl: UInt8, _ value: UInt8) {}

    /// Msg 145 `{0, v}` (0x10015928): the live master level. It has no controller, so the record
    /// hook is not called.
    public func setMaster(_ v: UInt8) {
        live.master = v
    }

    /// Msg 147 `{c, 0, v}` (0x10015A12): channel c's live enabled byte (the panel's mute). It has
    /// no controller, so the record hook is not called. A channel above 3 is ignored (the
    /// original would write past the channel blocks; the panel sends only 0..3).
    public func setEnabled(_ c: Int, _ v: UInt8) {
        if c < live.channels.count {
            live.channels[c].enabled = v
        }
    }
}

/// The insert slots a mixer channel routes its bus through, in processing order. (`Routing`)
public struct Routing: Equatable, Sendable {
    /// `+0xC4` of the channel block.
    public var dist = false
    /// `+0xC8`.
    public var pcf = false
    /// `+0xCC`.
    public var comp = false

    public init(dist: Bool = false, pcf: Bool = false, comp: Bool = false) {
        self.dist = dist
        self.pcf = pcf
        self.comp = comp
    }
}

/// One mixer channel's state: the 44-byte block at `song+0xA4 + 44c`. (`ChannelState`)
public struct ChannelState: Equatable, Sendable {
    /// `+0xA8`: the left gain's target.
    public var targetL: Float = guardValue
    /// `+0xA4`: the right gain's target.
    public var targetR: Float = guardValue
    /// `+0xB0`: the left gain at the start of the next block.
    public var gainL: Float = guardValue
    /// `+0xAC`.
    public var gainR: Float = guardValue
    /// `+0xB4`: the send gain (no smoothing).
    public var send: Float = guardValue
    /// `+0xB8`: the peak meter (display only).
    public var peak: Float = 0
    /// The meter byte the update writes into the mixer device's channel block (`+5`).
    public var meter: UInt8 = 0
    public var routing = Routing()

    /// The song ctor's values (0x100113AF..0x100113D1): every gain 1e-6, no peak, no insert.
    public init() {}
}

/// The mixer's state in the song object. (`MixerState`)
public struct MixerState: Equatable, Sendable {
    /// `song+0x188`: the block counter; the update runs when `counter & 15 == 0`.
    public var counter: UInt32 = counterInit
    /// `song+0xA0`: the meter sample index, `(i + 23) & 63` per block.
    public var meterIndex: UInt16 = 0
    /// Exactly 4.
    public var channels = [ChannelState](repeating: ChannelState(), count: 4)
    /// `song+0x17C`.
    public var masterTarget: Float = 1.0
    /// `song+0x180`.
    public var master: Float = 1.0
    /// `song+0x184` non-null: the compressor on the master.
    public var masterComp = false
    /// `song+0`, `song+4`: the master peak meters (display only).
    public var masterPeak = [Float](repeating: 0, count: 2)
    /// The master meter bytes (mixer device `+0x3C`, `+0x3D`).
    public var masterMeter = [UInt8](repeating: 0, count: 2)
    /// `song+0x160C`: the send bus (the delay's input), filled with 1e-6 at load and by msg 33.
    public var send = Block(repeating: guardValue, count: blockLen)

    /// The song ctor's values, before its one mixer update (0x100119D4).
    public init() {}
}

/// The output side of `sub_100139E0`: the leftover block and its position. (`OutputState`)
public struct OutputState: Equatable, Sendable {
    /// `song+0x208`: `L > 0` means samples `L..64` of the leftover block are still to be output.
    public var leftoverPos: Int32 = 0
    /// `song+0x20C`, channels 0 (L) and 1 (R) of the 18 (the others are never enabled).
    public var leftover = [Block](repeating: Block(repeating: 0, count: blockLen), count: 2)

    /// The song ctor's values (0x10011406, 0x10011519): position 0, zeros.
    public init() {}
}

/// The frame's whole state, which a caller may set to reproduce a capture protocol
/// (Docs/export_state.md). (`EngineState`)
public struct EngineState: Equatable, Sendable {
    public var mixer = MixerState()
    public var output = OutputState()

    public init() {}
}

/// An `fstp dword`: the Double value rounded to Float. (frame/mod.rs `st`)
@inline(__always)
fileprivate func st(_ x: Double) -> Float {
    Float(x)
}

/// `cmp dword, 80000000h; jbe` then `fchs`: the sign cleared for every negative value.
/// (`abs_bits`)
@inline(__always)
func absBits(_ x: Float) -> Float {
    Float(bitPattern: x.bitPattern & 0x7FFF_FFFF)
}

/// The meter byte: `0x7F` above full scale, else `trunc(x * 127)` (`fistp` with truncation; the
/// low byte is stored). (`meter_byte`)
func meterByte(_ x: Double, _ full: Bool) -> UInt8 {
    full ? 0x7F : UInt8(truncatingIfNeeded: asI64(x * Double(meterScale)))
}

/// What `Engine.setNoteClock` does to the note-mode clock (`Frame.noteClock`). (`NoteClock`)
public enum NoteClock: Equatable, Sendable {
    /// Off: the blocks see the song's tick.
    case off
    /// Running on from where it is; a clock that was off starts at the song's position.
    case run
    /// At this fractional tick (the host's position), running.
    case at(Double)
}

/// The gain of sample `i` (0..64) of a closed gate's fade-out block: `(63 - i) / 64`, from 63/64
/// to 0 (task-222: one 64-frame block, 1.45 ms, linear). (`gate_fade_gain`)
public func gateFadeGain(_ i: Int) -> Double {
    Double(blockLen - 1 - i) / Double(blockLen)
}

/// `unk_100F012C`: the right channel's float output of a render call (0x10013A3A), at the
/// preferred base 0x10000000. (`OUT_RIGHT`)
public let outRight: Int32 = 0x100F_012C

/// What the render call's try-lock (`sub_10009450` at 0x10013A5E: `WaitForSingleObject(h, 0)`
/// through `[0x1002F00C]`) leaves at `Frame.stackWord`'s address: the system DLLs' code below it
/// writes there, last a 0 (ntdll; measured with a write watchpoint on Windows 11 in every render
/// call, task-072). It is the slot's value at the start of every call's first block.
/// (`LOCK_WORD`)
public let lockWord: Int32 = 0

/// The mixer and its devices: everything one block touches. (`Frame`)
public final class Frame {
    public var state = MixerState()
    /// `song+0x16D`, the sound-model byte non-zero: the pan-dependent send.
    public var vintage = false
    public var devices: Devices
    /// `song+8`, run by every block.
    public var seq = Sequencer()
    let tables: Tables
    /// `unk_1010012C`: the channel bus every device renders into in turn (a process global).
    var bus = Block(repeating: 0, count: blockLen)
    /// Not in the original: the blocks started so far, for `FaultRecord.block`.
    public var blocks: UInt64 = 0
    /// The dword at the mixer block's `esp - 0x24`, which is the entry `esp - 0x1C` of the
    /// channel devices' and inserts' slots and so the PCF's uninitialised `var_1C`
    /// (`BlockContext.stackWord`); nil where the original leaves a heap address or something
    /// else the engine cannot know. Every code that writes that address sets it, in the
    /// original's order (`Frame.block`, `Engine.render`).
    public var stackWord: Int32?
    /// The address of the last right-channel sample the current block renders into, at the
    /// preferred base: `unk_100F012C + 4*(pos + 63)` for a whole block at frame `pos` of the
    /// call, nil for the partial block, which renders into the leftover block in the song object
    /// (`song+0x30C`, a heap address). Set by `Engine.render`; the delay leaves it on the stack
    /// (`SendEffect.stackWord`).
    public var outEnd: Int32?
    /// Not in the original (task-218, the user's decision of task-222): channel c's pattern gate
    /// has just closed; its next block fades the bus out linearly (`gateFadeGain`), then slot 6
    /// runs on the device.
    public var gateFade = [Bool](repeating: false, count: 4)
    /// Not in the original (task-242): the note-mode clock, a fractional tick, or nil (off, as
    /// every song starts). While it runs and the song is stopped, each block advances it as the
    /// song's clock advances its position and the inserts see its tick (`BlockContext.tick`) in
    /// place of the stopped song's (`Engine.setNoteClock`).
    public var noteClock: Double?

    public init(_ tables: Tables, _ devices: Devices) {
        self.tables = tables
        self.devices = devices
    }

    /// The tick the block's devices and inserts see (`BlockContext.tick`), after the song's
    /// clock ran: the song's tick, or, with the note-mode clock on and the song stopped, the
    /// note-mode clock's after this block's advance (not in the original, task-242; the advance
    /// is the song clock's, `tempo * TEMPO_STEP` added to the position, 0x1001EF51).
    func blockTick() -> Int32 {
        if var c = noteClock, seq.globals.play == 0 {
            let tempo = Int32(bitPattern: seq.globals.tempo)
            c += Double(tempo) * tempoStep
            noteClock = c
            return trunc(c)
        }
        return seq.tickPos
    }

    public var tablesRef: Tables { tables }

    /// The mixer update `sub_10012C14`, every 16 blocks and once at the end of the song ctor.
    public func mixerUpdate() {
        let t = tables.level
        let pan = tables.pan
        let p = devices.mixer.live
        let ctx = BlockContext(
            tables: tables, meterIndex: Int(state.meterIndex), tempo: seq.globals.tempo,
            tick: seq.tickPos, stackWord: nil)
        for c in 0..<4 {
            var ch = state.channels[c]
            let cp = p.channels[c]
            // 0x10012C9A..0x10012CA7 `PAN[level*128 + pan]`, 0x10012CCD/0x10012D1A `T[level]`,
            // 0x10012CD4 `T[send]`, no bound: each byte above 127 is clamped to 127 (OB-29,
            // task-340 A)
            let lev = Int(cp.enabled != 0 ? min(cp.level, 127) : 0)
            let pg = pan[lev][Int(min(cp.pan, 127))]
            // 0x10012C8C..0x10012CBC: fld 1e-6; fadd PAN[0] → +0xA8; fadd PAN[1] → +0xA4
            ch.targetL = st(Double(offset) + Double(pg[0]))
            ch.targetR = st(Double(offset) + Double(pg[1]))
            let ts = Double(t[Int(min(cp.send, 127))])
            if !vintage {
                // 0x10012CCD: T[lev] * T[send] + 1e-6
                ch.send = st(Double(t[lev]) * ts + Double(offset))
            } else {
                // 0x10012CF2: (PAN[0] + PAN[1]) * T[send] * 0.5 + 1e-6
                ch.send = st((Double(pg[0]) + Double(pg[1])) * ts * vintageSend + vintageOffset)
            }
            // 0x10012D1A..0x10012D96: the meter byte, then the peak decays
            let m = Double(t[lev]) * Double(ch.peak)
            ch.meter = meterByte(m, m > Double(meterFull))
            ch.peak = st(Double(ch.peak) * Double(meterDecay))
            ch.routing = Routing(
                dist: cp.dist != 0, pcf: Int(p.pcfId) == c + 1, comp: Int(p.compId) == c + 2)
            state.channels[c] = ch
        }
        // 0x100130A4: slot 16 of every insert, in list order (`song+0x1EC`: dist, PCF, comp)
        devices.dist.update(ctx)
        devices.pcf.update(ctx)
        devices.comp.update(ctx)
        // 0x100130D7: 2 * T[master] + 1e-6; 0x100130DF reads `T[master]` with no bound: a byte
        // above 127 is clamped to 127 (OB-29)
        state.masterTarget = st(Double(masterScale) * Double(t[Int(min(p.master, 127))]) + Double(offset))
        state.masterComp = p.compId == 1
        // 0x10013189..0x100131FD: the master meters (an integer compare of the float bits)
        for k in 0..<2 {
            let pk = state.masterPeak[k]
            if Int32(bitPattern: pk.bitPattern) > Int32(bitPattern: Float(1).bitPattern) {
                state.masterPeak[k] = 1.0
                state.masterMeter[k] = 0x7F
            } else {
                state.masterMeter[k] = meterByte(Double(pk), false)
            }
        }
        for k in 0..<2 {
            state.masterPeak[k] = st(Double(state.masterPeak[k]) * Double(meterDecay))
        }
    }

    /// The mixer block `sub_10013444`: one block into the master buses `l` and `r`. A `Fault`
    /// ends it where the original's exception does, right after the faulting insert: the rest of
    /// the block (later channels, the send, the master) does not run.
    public func block(_ l: inout Block, _ r: inout Block) throws(Fault) {
        blocks += 1
        if state.counter & (updatePeriod - 1) == 0 {
            mixerUpdate()
            // 0x10012C3A: the compressor id (the dword at the mixer data's +4) into its local at
            // the slot's address
            stackWord = Int32(devices.mixer.live.compId)
        }
        state.counter = state.counter &+ 1
        if try seq.tick(devices) {
            // 0x1001F3B3: the tempo (globals +4) the step loop passes, into its local there
            stackWord = Int32(bitPattern: seq.globals.tempo)
        }
        let mi16 = (state.meterIndex + meterStep) & 63
        state.meterIndex = mi16
        let mi = Int(mi16)
        for i in 0..<blockLen {
            l[i] = guardValue
            r[i] = guardValue
        }
        let tick = blockTick()
        var ctx = BlockContext(
            tables: tables, meterIndex: mi, tempo: seq.globals.tempo, tick: tick, stackWord: nil)
        for c in 0..<4 {
            var ch = state.channels[c]
            let dev = devices.channels[c]
            dev.process(&bus, ctx)
            if dev.gate.closed {
                // not in the original (task-218): a gate that has just closed fades the section
                // out over this block (task-222), then its voices are silenced (slot 6); a closed
                // gate's section is silent
                if gateFade[c] {
                    gateFade[c] = false
                    for i in 0..<blockLen {
                        bus[i] = st(Double(bus[i]) * gateFadeGain(i))
                    }
                    dev.silence()
                } else {
                    for i in 0..<blockLen {
                        bus[i] = 0
                    }
                }
            }
            // the word the audio slot leaves at its esp0 - 0x1C (the 303s leave the slot as it
            // was); the distortion (0x10010A50: no local there, calls only below its esp) leaves
            // it for the PCF after it
            if let w = dev.stackWord {
                stackWord = w
            }
            // the inserts in order: distortion, PCF, compressor (three calls, not a list of
            // pairs, whose tuple type the runtime would build in the audio callback)
            func insert(_ routed: Bool, _ ins: any InsertEffect) throws(Fault) {
                if !routed {
                    return
                }
                ctx.stackWord = stackWord
                ins.process(&bus, ctx)
                if let f = ins.faulted() {
                    state.channels[c] = ch
                    throw f
                }
                stackWord = ins.stackWord(stackWord)
            }
            try insert(ch.routing.dist, devices.dist)
            try insert(ch.routing.pcf, devices.pcf)
            try insert(ch.routing.comp, devices.comp)
            // 0x100135FA: the channel's peak meter
            let v = absBits(bus[mi])
            if v > ch.peak {
                ch.peak = v
            }
            // 0x1001364A..0x1001369D (entered at 0x10013650): send += bus * sendGain
            let sg = Double(ch.send)
            for i in 0..<blockLen {
                state.send[i] = st(Double(bus[i]) * sg + Double(state.send[i]))
            }
            // 0x100136B7: smoothing, n = old*0.93 + target*0.07 stored as f32; the ramp steps
            // from the stored old value by (n_unrounded - old)/32 every two samples
            let oldL = Double(ch.gainL)
            let oldR = Double(ch.gainR)
            let newL = oldL * keep + Double(ch.targetL) * take
            let newR = oldR * keep + Double(ch.targetR) * take
            ch.gainL = st(newL)
            ch.gainR = st(newR)
            let dl = (newL - oldL) * ramp
            let dr = (newR - oldR) * ramp
            // 0x10013742: the pan and mix loop
            var (gl, gr) = (oldL, oldR)
            var i = 0
            while i < blockLen {
                for j in i..<(i + 2) {
                    let b = Double(bus[j])
                    l[j] = st(b * gl + Double(l[j]))
                    r[j] = st(b * gr + Double(r[j]))
                }
                gl += dl
                gr += dr
                i += 2
            }
            state.channels[c] = ch
        }
        // 0x10013844: the send effect
        ctx.stackWord = nil
        devices.delay.process(&state.send, &l, &r, ctx)
        stackWord = devices.delay.stackWord(outEnd, stackWord)
        // 0x10013883: the compressor on the master
        if state.masterComp {
            devices.comp.processStereo(&l, &r, ctx)
        }
        // 0x100138AE: the master gain, constant over the block, unrounded
        let m = Double(state.master) * keep + Double(state.masterTarget) * take
        state.master = st(m)
        for i in 0..<blockLen {
            l[i] = st(Double(l[i]) * m)
        }
        for i in 0..<blockLen {
            r[i] = st(Double(r[i]) * m)
        }
        // 0x10013960: the master peak meters
        let vl = absBits(l[mi])
        if vl > state.masterPeak[0] {
            state.masterPeak[0] = vl
        }
        let vr = absBits(r[mi])
        if vr > state.masterPeak[1] {
            state.masterPeak[1] = vr
        }
    }
}

/// The float-to-int16 conversion of `sub_100139E0` (0x10013C4E): `x = f * 32768` in f64, clamped
/// to the f32 constants 32767 and -32768 (a NaN takes the lower bound), truncated toward zero
/// (`fistp` under a truncating control word). (`to_i16`)
public func toI16(_ f: Float) -> Int16 {
    var x = Double(f) * scale
    if x > Double(clampHi) {
        x = Double(clampHi)
    } else if x.isNaN || x < Double(clampLo) {
        x = Double(clampLo)
    }
    return Int16(truncatingIfNeeded: asI64(x))
}

/// What top-level msg 53 finds when it makes a song current (`sub_1001BDA4`). (`Activation`)
public enum Activation: Equatable, Sendable {
    /// Another song was current: in the app always ("Untitled song" exists from the start, and an
    /// opened song replaces it), and in rbhost by default. `currentPlaying` is the current song's
    /// play flag (`sub_10013DA0()+1`, its globals byte 1 at `song+0x159`), tested at 0x1001BDC7;
    /// `false` in every corpus capture: the untitled song is never played.
    case replacesCurrent(currentPlaying: Bool)
    /// No song was current (rbhost `--no-untitled`).
    case noneCurrent
}

/// The song object as `SafeSoundCallback` drives it. (`Engine`)
public final class Engine {
    public let frame: Frame
    public var output: OutputState
    /// `unk_100E012C`, `unk_100F012C`: the float output of the current call.
    var outL = [Float](repeating: 0, count: maxFrames)
    var outR = [Float](repeating: 0, count: maxFrames)
    /// Swift only: the master buses of one whole block, copied into `outL` and `outR`.
    var blockL = Block(repeating: 0, count: blockLen)
    var blockR = Block(repeating: 0, count: blockLen)
    /// Not in the original: the render calls that ended in a `Fault`.
    var faultRecord: FaultRecord?
    /// Not in the original: the batch `Engine.load` stopped at.
    var refused: LoadRefused?
    /// Not in the original (task-306): the track lists before the last Initialize command, for
    /// orb's Undo (`keepUndo`, `undoInit`).
    var undo: PoolBox?

    /// A new song as the ctor `sub_10011350` leaves it: the constructor state, every device's
    /// slot 7 then slot 8 with its own track (`SongDevice.initTrack`, 0x10011941 and
    /// 0x10011985), the tempo 140000 (`sub_1001FCD0`, 0x100119BF), a locate to 0 (0x100119CC,
    /// which relocates every device), then one mixer update with the mixer device's default
    /// parameters (0x100119D4).
    public convenience init(_ tables: Tables, _ devices: Devices) {
        self.init(tables, devices, state: EngineState())
        let f = frame
        for d in Device.all {
            let dev = f.devices.device(d)
            f.seq.withTrackMut(Int(d.id)) { dev.initTrack(&$0) }
        }
        f.seq.setTempo(140_000)
        f.seq.locate(0, f.devices)
        f.mixerUpdate()
    }

    /// A song with an explicit frame state, the sequencer's ctor state and no constructor
    /// update. (`with_state`)
    public init(_ tables: Tables, _ devices: Devices, state: EngineState) {
        frame = Frame(tables, devices)
        frame.state = state.mixer
        output = state.output
    }

    /// The faults of the render calls so far: the first, and how many calls faulted. A faulting
    /// call leaves its int16 buffer as the caller had it, as the original does.
    public var fault: FaultRecord? { faultRecord }

    /// The batch the last `Engine.load` stopped at, if the pool refused one.
    public var loadRefused: LoadRefused? { refused }

    /// The song load's messages (Docs/song_load.md section 2, steps 5 and 6), in order: msg 36,
    /// the msg-41 device blocks of the song's `LoadForm` in the exe's order (for a 1.x song then
    /// the 909's msg 74), the msg-37 batches of `Song.batches`, then msg 32. None of them runs a
    /// mixer update.
    ///
    /// A batch the pool refuses (`Sequencer.addEvents`) ends the load there, as the exe's
    /// `XOutOfMemory` does: no later batch and no msg 32. The engine keeps the events of the
    /// batches before it, as the DLL's song does (the exe never closes that song,
    /// Docs/original_bugs.md OB-20); the exe opens no window for it, so the caller should not
    /// play it. The refusal is thrown and kept (`loadRefused`).
    public func load(_ song: some LoadSource) throws(LoadRefused) {
        refused = nil
        setGlobals(song.globals)
        for d in song.form.deviceBlocks {
            deviceData(d, song.devicePayload(d))
        }
        if song.form == .rb1x {
            // 909 msg 74 {0, 0} (0x1002BF12): the live enabled byte, then the record hook, which
            // does nothing with record off
            setParam(.tr909, 0, 0)
        }
        // the batches, then what they leave of each track as one more batch
        let tracks = song.tracks
        let plan = song.batches.map { (Int($0.track), Int($0.len)) }
        let rest = (0..<tracks.count).map { ($0, Int.max) }
        var sent = [Int](repeating: 0, count: 9)
        for (t, len) in plan + rest {
            let left = tracks[t][sent[t]...]
            let batch = left.prefix(min(len, left.count))
            // sub_436B6F and sub_430163 send no batch without events
            if batch.isEmpty {
                continue
            }
            let free = frame.seq.freeNodes
            if !frame.seq.addEvents(t, batch) {
                let r = LoadRefused(
                    track: UInt8(t), first: UInt32(sent[t]), count: UInt32(batch.count),
                    free: UInt32(free))
                refused = r
                throw r
            }
            sent[t] += batch.count
        }
        relocate()
    }

    /// Song msg 36, 0x100126B2: the global struct, applied field by field in this order: song
    /// mode, play or stop, record, loop on, tempo, locate, loop start, loop end, shuffle, then
    /// the stores of byte 21 (`+0x16D`, the sound model) and byte 22 (`+0x16E`).
    public func setGlobals(_ g: Globals) {
        let f = frame
        let d = f.devices
        f.seq.setSongMode(g.songMode, d)
        if g.play == 0 {
            f.seq.stop(d)
        } else {
            f.seq.play(d)
        }
        f.seq.setRecord(g.byte2, d)
        f.seq.setLoopOn(g.loopOn)
        f.seq.setTempo(g.tempo)
        f.seq.locate(Int32(bitPattern: g.locate), d)
        f.seq.setLoopStart(g.loopStart)
        f.seq.setLoopEnd(g.loopEnd)
        f.seq.setShuffle(g.shuffle)
        f.seq.globals.vintage = g.vintage
        f.seq.globals.byte22 = g.byte22
        f.vintage = g.isVintage
        let v = f.vintage
        f.devices.forEach { $0.setSoundModel(v) }
    }

    /// Song msg 41 (0x1001285E): device `d`'s data block, with the current song mode.
    public func deviceData(_ d: Device, _ payload: [UInt8]) {
        let songMode = frame.seq.globals.songMode != 0
        frame.devices.device(d).data(payload, songMode)
    }

    /// Song msg 32 (0x10012526): locate to the current tick, which chases the tracks in song mode
    /// and relocates the devices.
    public func relocate() {
        let t = frame.seq.tickPos
        frame.seq.locate(t, frame.devices)
    }

    /// Top-level msg 53, `sub_1001BDA4`, making this song the pending one (0x1001BDB6) and,
    /// unless the current song is playing, the current one.
    public func activate(_ a: Activation) {
        switch a {
        case .replacesCurrent(currentPlaying: true):
            // 0x1001BDC7..0x1001BDCC: the current song is playing, so the routine returns at
            // 0x1001BE03 with no slot 6 and no switch; the switch is made later by
            // `sub_1001BE74`, when the pending song is played (msg 35 `{1,1}`, `sub_1001BF50`) or
            // on a MIDI Start (`sub_1001C524`). The engine holds one song, so this case leaves
            // the new song not current (Docs/export_state.md section 3)
            break
        case .replacesCurrent(currentPlaying: false):
            // 0x1001BDD0: the old song's slot 6 (`sub_10013D40`); of it only the delay's
            // 0x100100E0 reaches this song: it refills the process-global delay line and sets its
            // gate. Every delay's slot 6 does only that, so this song's delay stands in for the
            // old one's (the delay refills `ProcessState`'s line)
            frame.devices.delay.silence()
        case .noneCurrent:
            // 0x1001BDF3: slot 6 on this song's own devices
            frame.devices.silenceAll()
        }
    }

    /// The process globals of this song's devices.
    public var processState: ProcessState { frame.devices.process }

    public var state: EngineState {
        var s = EngineState()
        s.mixer = frame.state
        s.output = output
        return s
    }

    /// `sub_100139E0(song, buf, n)`: renders `n` frames (clamped to 16384) of interleaved int16
    /// stereo into `buf[..2n]`, through the leftover block. A call with `n = 0` renders nothing
    /// but drops a pending leftover (`L` becomes `L - 64`). (`render`, `render_with` without
    /// the taps)
    public func render(_ buf: inout [Int16], _ n: Int) {
        let n = min(n, maxFrames)
        // 0x10013A5E: the song's try-lock, before the leftover and the first block
        frame.stackWord = lockWord
        let lp = output.leftoverPos
        var pos = 0
        var rem = Int32(n)
        if lp > 0 {
            // 0x10013AE6: samples L..63 of the leftover block first, refilled with the guard
            let lp = Int(lp)
            for i in lp..<blockLen {
                outL[i - lp] = output.leftover[0][i]
                outR[i - lp] = output.leftover[1][i]
                output.leftover[0][i] = guardValue
                output.leftover[1][i] = guardValue
            }
            pos = blockLen - lp
            rem -= Int32(pos)
        }
        while rem > 0 {
            let whole = rem > 63
            do {
                if whole {
                    frame.outEnd = outRight + 4 * Int32(pos + blockLen - 1)
                    try frame.block(&blockL, &blockR)
                    for i in 0..<blockLen {
                        outL[pos + i] = blockL[i]
                        outR[pos + i] = blockR[i]
                    }
                } else {
                    // 0x10013BAA: the partial block is rendered whole into the leftover block
                    // (Swift: through the scratch buses, copied in and out, so that a fault leaves
                    // the leftover block as far as the block wrote it, as in place)
                    frame.outEnd = nil
                    // (element by element: an assignment would share the storage, and the block's
                    // first write would copy it)
                    copyInto(&blockL, output.leftover[0])
                    copyInto(&blockR, output.leftover[1])
                    defer {
                        copyInto(&output.leftover[0], blockL)
                        copyInto(&output.leftover[1], blockR)
                    }
                    try frame.block(&blockL, &blockR)
                }
            } catch {
                // a fault (`Fault`): the call ends here, before the leftover position is stored
                // (0x10013BBA) and before the int16 conversion, so `buf` keeps what the caller had
                // in it
                let block = frame.blocks - 1
                var r = faultRecord ?? FaultRecord(first: error, block: block, calls: 0)
                r.calls += 1
                faultRecord = r
                return
            }
            if !whole {
                break
            }
            pos += blockLen
            rem -= Int32(blockLen)
        }
        output.leftoverPos = rem
        if rem > 0 {
            let k = Int(rem)
            for i in 0..<k {
                outL[pos + i] = output.leftover[0][i]
                outR[pos + i] = output.leftover[1][i]
                output.leftover[0][i] = guardValue
                output.leftover[1][i] = guardValue
            }
        }
        for i in 0..<n {
            buf[2 * i] = toI16(outL[i])
            buf[2 * i + 1] = toI16(outR[i])
        }
    }

    /// Song msg 35 `{1,0}` (`sub_1001E100`).
    public func stop() {
        frame.seq.stop(frame.devices)
    }

    /// Song msg 35 `{8,tick}` (`sub_1001BF70`; the u32 is used as a signed tick).
    public func locate(_ tick: UInt32) {
        frame.seq.locate(Int32(bitPattern: tick), frame.devices)
    }

    /// The position alone (`sub_1001F8B0`; `Sequencer.setPos`).
    public func setPosition(_ pos: Double) {
        frame.seq.setPos(pos)
    }

    /// Not in the original (task-242): the note-mode clock (`Frame.noteClock`), which the
    /// plugin's note mode runs so that the PCF steps through its wave while the song is stopped:
    /// at the host's position while the host plays (`NoteClock.at`, set before each block as
    /// `setPosition` in pattern mode), free-running at the tempo otherwise (`NoteClock.run`).
    public func setNoteClock(_ c: NoteClock) {
        let f = frame
        switch c {
        case .off: f.noteClock = nil
        case .run: f.noteClock = f.noteClock ?? f.seq.pos
        case .at(let t): f.noteClock = t
        }
    }

    /// Slot 2 on one device at the current tick (`Sequencer.relocateDevice`).
    public func relocateDevice(_ d: Device) {
        frame.seq.relocateDevice(d, frame.devices)
    }

    /// The channel of a channel device: 0 and 1 the 303s, 2 the 808, 3 the 909.
    func channel(_ d: Device) -> Int? {
        switch d {
        case .tb303_1: 0
        case .tb303_2: 1
        case .tr808: 2
        case .tr909: 3
        default: nil
        }
    }

    /// Not in the original (task-200): a MIDI note for channel device `d` (a 303, the 808 or the
    /// 909; nothing for the others), `velocity` 0 a note-off (`ChannelDevice.liveNoteOn`).
    /// Ignored while the song plays: note mode is the stopped song's, and the step machinery owns
    /// the devices while it plays.
    public func liveNote(_ d: Device, _ note: UInt8, _ velocity: UInt8) {
        if playing {
            return
        }
        guard let c = channel(d) else { return }
        let dev = frame.devices.channels[c]
        if velocity == 0 {
            dev.liveNoteOff(note)
        } else {
            dev.liveNoteOn(note, velocity)
        }
    }

    /// Not in the original (task-258): every live note channel device `d` holds is let go
    /// (`ChannelDevice.liveNotesOff`; a 303's gate closes as at its last note-off). Ignored while
    /// the song plays, as `liveNote`.
    public func liveNotesOff(_ d: Device) {
        if playing {
            return
        }
        guard let c = channel(d) else { return }
        frame.devices.channels[c].liveNotesOff()
    }

    /// Not in the original (task-218): the gate of channel device `d` (a 303, the 808 or the 909;
    /// nothing for the others) becomes `g` at the song's position (`ChannelDevice.setGate`). An
    /// opening or a switch plays the step at the position at once (the device runs slot 1 with
    /// the current tick, as the step loop calls it), unless the next step boundary is within
    /// `gateSnapMs` (at most `gateSnapMaxTicks`) of the position. A close starts the one-block
    /// fade-out (`Frame.gateFade`); anything else cancels a fade that has not run.
    public func setGate(_ d: Device, _ g: Gate) {
        guard let c = channel(d) else { return }
        let seq = frame.seq
        let now = seq.tickPos
        let tempo = seq.globals.tempo
        // ticks per frame: the clock's advance of a 64-frame block over 64
        let perFrame = Double(tempo) * tempoStep / Double(blockLen)
        let frames = gateSnapMs / 1000.0 * Double(sampleRate)
        let window = min(frames * perFrame, gateSnapMaxTicks)
        let clock = GateClock(
            now: now, shuffled: shuffled(now, seq.globals.shuffle),
            tempo: Int32(bitPattern: tempo), playing: seq.globals.play != 0,
            lead: (seq.pos - Double(now)) + window)
        let dev = frame.devices.channels[c]
        frame.gateFade[c] = g.stops(dev.gate)
        dev.setGate(g, clock)
    }

    /// Song msg 35 `{1,1}` (`sub_1001BF50`).
    public func play() {
        frame.seq.play(frame.devices)
    }

    /// The song's play flag (`song+0x159`, globals byte 1): what msg 53 and `sub_1001BE74` test
    /// on the current song.
    public var playing: Bool { frame.seq.globals.play != 0 }

    /// `sub_100218A0`: the stop of `sub_1001BE74`'s song switch, without the bar locate of msg 35
    /// `{1,0}`: when playing, clear the play flag and run slot 4; prune every track; in song mode
    /// chase every track to the current tick.
    public func halt() {
        frame.seq.halt(frame.devices)
    }

    /// Song msg 19 (the mod change): the TR-808 and the TR-909 take the sample table `samples`
    /// (`ChannelDevice.setSamples`), in that order. Nothing else changes: no new song, the
    /// transport, position and play state, the 303s, the effects, the mixer and the shared delay
    /// line stay as they are. What the drum machines let go of goes into `retired`.
    /// (`set_samples`)
    public func setSamples(_ samples: SampleSet, _ retired: inout Retired) {
        let d = frame.devices
        d.channels[2].setSamples(samples, &retired)
        d.channels[3].setSamples(samples, &retired)
    }

    /// Song msg 35 `{0,m}` (`sub_1001FBE0`): song mode (1) or pattern mode (0).
    public func setSongMode(_ mode: UInt8) {
        frame.seq.setSongMode(mode, frame.devices)
    }

    /// Song msg 35 `{2,v}` (`sub_10021194`): record on (non-zero) or off. Off while on merges
    /// every track's recording and, in song mode, chases (`Sequencer.setRecord`).
    public func setRecord(_ v: UInt8) {
        frame.seq.setRecord(v, frame.devices)
    }

    /// Song msg 28 (0x100123C7), the Edit menu's "Initialize Song from Pattern Mode" (command
    /// 307, Docs/ui_spec.md section 12): every track loses every event but those at tick 0
    /// (`Sequencer.clearTracks`), every device inserts its pattern-mode copy at tick 0 (slot 8,
    /// 0x10012405, `SongDevice.insertPattern`), which replaces the tick-0 values of its
    /// controllers, then in song mode every track is chased to the current tick
    /// (`Sequencer.refresh`).
    public func initSong() {
        let f = frame
        f.seq.clearTracks()
        for d in Device.all {
            let dev = f.devices.device(d)
            f.seq.withTrackMut(Int(d.id)) { dev.insertPattern(&$0, 0) }
        }
        f.seq.refresh(f.devices)
    }

    /// Song msg 29 (0x1001243A), the Edit menu's "Initialize Loop from Pattern Mode" (command
    /// 306): every track's state at the loop end is inserted there and the events of `loop start
    /// <= tick < loop end` but those at tick 0 are removed (`Sequencer.clearRange`), every device
    /// inserts its pattern-mode copy at the loop start (slot 8 with `sub_1001F8C0`, the globals'
    /// loop start, 0x100124B5), then in song mode every track is chased to the current tick. The
    /// loop switch is not read.
    public func initLoop() {
        let f = frame
        // sub_1001F8E0 / sub_1001F8C0: the global struct's dwords +4 and +3 as int
        let start = Int32(bitPattern: f.seq.globals.loopStart)
        let end = Int32(bitPattern: f.seq.globals.loopEnd)
        f.seq.clearRange(start, end)
        for d in Device.all {
            let dev = f.devices.device(d)
            f.seq.withTrackMut(Int(d.id)) { dev.insertPattern(&$0, start) }
        }
        f.seq.refresh(f.devices)
    }

    /// Not in the original (task-306): before an Initialize command, the track lists as they are
    /// (every list, the recordings too) are copied into `snapshot` and kept for `undoInit`.
    /// Returns the snapshot it replaces.
    ///
    /// Swift: the snapshot is a `PoolBox` (Rust's `Box<Pool>`), made with its room off the audio
    /// thread, so the copy writes into the box's own storage and allocates nothing.
    @discardableResult
    public func keepUndo(_ snapshot: PoolBox) -> PoolBox? {
        snapshot.pool.copyFrom(frame.seq.pool)
        let old = undo
        undo = snapshot
        return old
    }

    /// Not in the original (task-306): orb's Undo of the last Initialize command. The kept lists
    /// come back in one swap (`Sequencer.swapPool`), and in song mode the tracks are applied at
    /// the current tick, as the command's last step does. Returns the lists the swap let go of
    /// (the song as it was before the Undo); nil when nothing was kept.
    @discardableResult
    public func undoInit() -> PoolBox? {
        guard let box = undo else { return nil }
        undo = nil
        frame.seq.swapPool(&box.pool, frame.devices)
        return box
    }

    /// Globals byte 2: record is on.
    public var recording: Bool { frame.seq.globals.byte2 != 0 }

    /// Song msg 35 `{3,v}`: the loop switch.
    public func setLoopOn(_ v: UInt8) {
        frame.seq.setLoopOn(v)
    }

    /// Song msg 35 `{4,v}`: the tempo, BPM*1000.
    public func setTempo(_ v: UInt32) {
        frame.seq.setTempo(v)
    }

    /// Not in the original (task-347): the song stops at the loop end instead of wrapping
    /// (`Sequencer.stopAtLoopEnd`).
    public func setStopAtLoopEnd(_ on: Bool) {
        frame.seq.stopAtLoopEnd = on
    }

    /// Song msg 35 `{12,v}`: the loop start in ticks.
    public func setLoopStart(_ v: UInt32) {
        frame.seq.setLoopStart(v)
    }

    /// Song msg 35 `{16,v}`: the loop end in ticks.
    public func setLoopEnd(_ v: UInt32) {
        frame.seq.setLoopEnd(v)
    }

    /// Song msg 35 `{20,v}`: the shuffle amount.
    public func setShuffle(_ v: UInt8) {
        frame.seq.setShuffle(v)
    }

    /// Song msg 35 `{21,v}`: the sound-model byte (`song+0x16D`; the menu's "Vintage ReBirth
    /// Synth Sound", Docs/song_load.md section 3), stored as msg 36 stores it; the 303s read it
    /// at note-on, note-off and in their audio, the mixer update in its send.
    public func setVintage(_ v: UInt8) {
        let f = frame
        f.seq.globals.vintage = v
        f.vintage = v != 0
        let on = f.vintage
        f.devices.forEach { $0.setSoundModel(on) }
    }

    /// Slot 11 of device `d` with controller `ctrl` (`sub_10012B40`): what a track event does.
    /// The panel's knob and switch messages store as slot 11 does and then call the record hook;
    /// this does not.
    public func setParam(_ d: Device, _ ctrl: UInt8, _ value: UInt8) {
        frame.devices.device(d).setParam(ctrl, value)
    }

    /// Song msg 33, `sub_10014140`: the master's current gain and peaks to 0, the send buses to
    /// the guard, the leftover blocks to 0 (not its position), then slot 5 on every device. The
    /// three send buses are `song+0x160C + 0x100k`, one per send-effect slot registered by
    /// `sub_100140B4`; the ctor registers only the delay, so buses 1 and 2 are never read and
    /// are not modelled.
    public func reset() {
        frame.state.master = 0
        frame.state.masterPeak = [0, 0]
        frame.state.send = Block(repeating: guardValue, count: blockLen)
        output.leftover = [Block](repeating: Block(repeating: 0, count: blockLen), count: 2)
        frame.devices.resetAll()
    }
}
