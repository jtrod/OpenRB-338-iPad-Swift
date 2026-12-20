// The TR-909 (`CTR909Device`, vtable 0x10034294, 0x1920 bytes, ctor `sub_1002A380`;
// Docs/initial_investigation.md sections 5 (flam) and 7.1..7.3). Follows
// crates/orb-engine/src/tr909.rs.
//
// The step function (slot 1, 0x1002AAC0) plays the current pattern on the sequencer's ticks: on
// each new step it computes the accent and triggers the step's instruments in descending column
// order, each at the accent times 0.8 (step value 1 or 3) or 2.0 (value 2 or 4). A new step also
// arms the flam: the first later call whose tick is past the flam tick retriggers every
// instrument whose value is above 2 at the accent times 1.5. Each instrument plays on its own
// voice of the classes in Drums.swift; the bass drum alternates between two voices through a
// process-global flag, and the snare's noise sample follows SEQ909 at a process-global counter
// (both in `ProcessState`). The audio (slot 14, 0x1002B6F0) zeroes the bus and adds the voices in
// a fixed order.
//
// The parameter blocks keep the DLL's internal order, which differs from the RBS and controller
// order in bytes 20..22: the DLL holds the hi-hat level at 20, the rim shot's at 21 and the clap's
// at 22 (msg 73's parse `sub_100196F4`, its inverse `sub_10019624`, set-param 0x1002C6D0). Each
// field's doc names its offset.
//
// Swift: the device is `Tr909Device` (the song model already has `Tr909`); the constants of the
// triggers are in the namespace `K909`. Not ported (out of this port's scope): the per-instrument
// outputs (`OUTPUTS`, `VOICE_OUTPUT`, `process_split`), the panel's `patterns_mut`, and the
// `Retired` list of `set_samples`.

/// The parameter block (`+0x30` pattern-mode copy, `+0x1891` live) in the DLL's order:
/// controllers 0..29 (bytes 20..22 permuted), the step function's last step at byte 30 and two
/// unused bytes. 33 bytes. (`Params`)
public typealias Tr909Params = [UInt8]

// The step function (0x10154348..) and the triggers (0x101545D0.., 0x101545F8.., 0x10154638..).
enum K909 {
    /// `dbl_10154348`. (`ACC_BASE`)
    static let accBase: Double = 1.0
    /// `flt_10154368`: the accent step. (`ACC_STEP`)
    static let accStep: Float = 0.03125
    /// `dbl_10154358`: the gain of step values 1 and 3. (`GAIN_ON`)
    static let gainOn = Double(bitPattern: 0x3FE9_9999_9999_999A)  // 0.8
    /// `dbl_10154360`: the gain of step values 2 and 4. (`GAIN_ACCENT`)
    static let gainAccent: Double = 2.0
    /// `dbl_10154350`: the gain of the flam's retrigger. (`GAIN_FLAM`)
    static let gainFlam: Double = 1.5
    /// `mov ebx, 0AAE60h` at 0x1002ABBC: the flam interval's divisor. (`FLAM_DIV`)
    static let flamDiv: Int32 = 700_000
    /// `flt_10154644`, `flt_1015464C`: f32 1/127. (`K`)
    static let k = Float(bitPattern: 0x3C01_0204)
    /// `flt_101545D8`, `flt_10154600`: the level scale of the SIMPLE and PITCHED instruments.
    /// (`LEVEL_SCALE`)
    static let levelScale = Float(bitPattern: 0x3882_0610)  // 6.2e-5
    /// `flt_101545D4`: the rim shot's and the open hi-hat's factor. (`C_RS_OH`)
    static let cRsOh = Float(bitPattern: 0x3F8C_CCCD)  // 1.1
    /// `flt_101545E4`: the clap's factor. (`C_CP`)
    static let cCp = Float(bitPattern: 0x4013_3333)  // 2.3
    /// `flt_101545DC`: the closed hi-hat's factor. (`C_CH`)
    static let cCh = Float(bitPattern: 0x3F4C_CCCD)  // 0.8
    /// `mov eax, 3F7EF9DBh` at 0x1002D92A: the open hi-hat's multiplier after a closed hi-hat.
    /// (`CHOKE`)
    static let choke = Float(bitPattern: 0x3F7E_F9DB)  // 0.996
    /// `flt_1015460C`, `flt_10154608`, `dword_10154604`, `flt_101545FC`: the toms' and cymbals'
    /// kv. (`KV_LT` .. `KV_CY`)
    static let kvLT = Float(bitPattern: 0x3F99_999A)  // 1.2
    static let kvMT = Float(bitPattern: 0x3F8C_CCCD)  // 1.1
    static let kvHT = Float(bitPattern: 0x3FB3_3333)  // 1.4
    static let kvCY = Float(bitPattern: 0x3F19_999A)  // 0.6
    /// `dbl_10154638`: `1 - c` of the bass drum. (`ONE`)
    static let one: Double = 1.0
    /// `mov eax, 3F7D70A4h` at 0x1002DB59: the bass drum's fade of its other voice. (`BD_FADE`)
    static let bdFade = Float(bitPattern: 0x3F7D_70A4)  // 0.99
    /// `flt_10154648`: the snare's snappy scale. (`SNAPPY_SCALE`)
    static let snappyScale = Float(bitPattern: 0x3C23_D70A)  // 0.01
    /// `mov [esp+..], 3F7F7CEEh` at 0x1002DC6B: the snare's noise multiplier. (`SD_DECAY_M`)
    static let sdDecayM = Float(bitPattern: 0x3F7F_7CEE)  // 0.998
    /// `add ebx, 1Eh` at 0x1002DD1F: the snare's hold is `tone + 30` blocks. (`SD_HOLD`)
    static let sdHold: UInt32 = 30
    /// The decay argument the step function passes for RS, CP, crash and ride (`mov ecx, 7Fh`).
    /// (`FIXED_DECAY`)
    static let fixedDecay: UInt8 = 127
}

/// An `fstp dword`: the Double value rounded to Float. (tr909.rs `st`)
@inline(__always)
fileprivate func st(_ x: Double) -> Float {
    Float(x)
}

/// Not in the original (task-245): a flam a note-mode note armed on its instrument (`keyOn`),
/// fired by `noteFlams`. (`NoteFlam`)
public struct NoteFlam: Equatable, Sendable {
    /// The note's AC byte, for the retrigger's accent.
    public var ac: UInt8
    /// The tick the flam waits to pass, set by the first block after the note (nil until then),
    /// as the step's flamTick (0x1002ABBC).
    public var tick: Int32?

    public init(ac: UInt8, tick: Int32?) {
        self.ac = ac
        self.tick = tick
    }
}

/// A TR-909. (tr909.rs `Tr909`)
public final class Tr909Device: ChannelDevice {
    /// Live/param byte indices, in the DLL's order. (`ENABLED` .. `FLAM`)
    public static let ctrlEnabled = 0
    public static let ctrlPattern = 1
    public static let ctrlAccent = 2
    public static let bdLevel = 3
    public static let bdTune = 4
    public static let bdAttack = 5
    public static let bdDecay = 6
    public static let sdLevel = 7
    public static let sdTune = 8
    public static let sdTone = 9
    public static let sdSnappy = 10
    /// The toms' level, tuning and decay: low at 11, mid at 14, high at 17.
    public static let ltLevel = 11
    public static let mtLevel = 14
    public static let htLevel = 17
    /// Byte 20 of the DLL's block: the hi-hat level (controller 22).
    public static let hhLevel = 20
    /// Byte 21: the rim shot's level (controller 20).
    public static let rsLevel = 21
    /// Byte 22: the clap's level (controller 21).
    public static let cpLevel = 22
    public static let chDecay = 23
    public static let ohDecay = 24
    public static let ccLevel = 25
    public static let ccTune = 26
    public static let rcLevel = 27
    public static let rcTune = 28
    /// Byte 29: the flam interval (controller 29).
    public static let flam = 29
    /// Byte 30 of the live block (`+0x18AF`): the last step the step function played.
    /// (`LAST_STEP`)
    static let lastStep = 30
    /// The last controller set-param takes (0x1002C6D7: `cmp edx, 1Dh; ja`; case 29 at
    /// 0x1002C80B, which Hex-Rays drops, stores the flam interval). (`LAST_CTRL`)
    public static let lastCtrl = flam
    /// The controllers whose tick-0 events slot 8 inserts (0x1002D4A6: `i < 30`). (`INIT_CTRLS`)
    static let initCtrls = 30
    /// One pattern: shuffle flag, length, 16 steps of 12 columns. (`PATTERN_LEN`)
    public static let patternLen = 194
    /// (`PATTERNS`)
    public static let patternCount = 32
    /// The step columns: 0 the accent, then the instruments (triggered from 11 down to 1).
    /// (`AC` .. `RC`)
    public static let ac = 0
    public static let bd = 1
    public static let sd = 2
    public static let lt = 3
    public static let mt = 4
    public static let ht = 5
    public static let rs = 6
    public static let cp = 7
    public static let ch = 8
    public static let oh = 9
    public static let cc = 10
    public static let rc = 11

    /// The sounds of `Sounding` (not in the original; task-200): bit `column - 1`. (`sound`)
    public enum Sound {
        public static let bd: UInt32 = 0
        public static let sd: UInt32 = 1
        public static let lt: UInt32 = 2
        public static let mt: UInt32 = 3
        public static let ht: UInt32 = 4
        public static let rs: UInt32 = 5
        public static let cp: UInt32 = 6
        public static let ch: UInt32 = 7
        public static let oh: UInt32 = 8
        public static let cc: UInt32 = 9
        public static let rc: UInt32 = 10
    }

    /// The device's sample slots (`+0x18DC`, the mod's table: slot `n` at `+4n`), with the
    /// built-in kit slot `n` = resource `1000 + n` (`sub_1001A030`). (`slot`)
    public enum Slot {
        /// bd1..bd4 (25..28), sd1..sd5 (29..33), sdn1..sdn3 (34..36).
        public static let bd1 = 25
        public static let lt = 37
        public static let mt = 38
        public static let ht = 39
        public static let rs = 40
        /// `hc`, the hand clap.
        public static let cp = 41
        public static let ch = 42
        public static let oh = 43
        public static let cc = 44
        public static let rc = 45
    }

    /// The instrument column a General MIDI drum note plays (Docs/midi.md section 5.4).
    /// (`gm_note`)
    public static func gmNote(_ note: UInt8) -> Int? {
        switch note {
        case 36: bd
        case 37: rs
        case 38: sd
        case 39: cp
        case 42: ch
        case 43: lt
        case 46: oh
        case 47: mt
        case 49: cc
        case 50: ht
        case 51: rc
        default: nil
        }
    }

    /// Note mode's velocity bands (task-200, task-245; Docs/midi.md section 5.5): the step value
    /// (1 low, 2 high, 3 low + flam, 4 high + flam, as the pattern's step bytes) and the AC byte
    /// (0, or 2 as the panel's AC row stores it) a velocity 1..127 plays as. Four bands, each with
    /// a flam slice at its bottom (velocity 0 is the note-off, never a band: `keyOn`):
    /// 1..7 low + flam, 8..47 low; 48..55 high + flam, 56..95 high;
    /// 96..99 low + AC + flam, 100..111 low + AC; 112..115 high + AC + flam, 116..127 high + AC.
    /// (`velocity_band`)
    public static func velocityBand(_ velocity: UInt8) -> (UInt8, UInt8) {
        switch velocity {
        case 0...7: (3, 0)
        case 8...47: (1, 0)
        case 48...55: (4, 0)
        case 56...95: (2, 0)
        case 96...99: (3, 2)
        case 100...111: (1, 2)
        case 112...115: (4, 2)
        default: (2, 2)
        }
    }

    /// The parameter block of `sub_100195A0` (ctor, both copies), in the DLL's order.
    /// (`DEFAULT_PARAMS`)
    public static let defaultParams: Tr909Params = [
        1, 0, 32, 100, 64, 64, 127, 100, 64, 64, 64, 100, 64, 127, 100, 64, 127, 100, 64, 127, 100,
        100, 100, 32, 127, 100, 64, 100, 64, 64, 0, 0, 0,
    ]

    /// The byte of the DLL's block that controller (and RBS byte) `c` maps to: 20..22 are
    /// permuted. (`internal_index`)
    public static func internalIndex(_ c: Int) -> Int {
        switch c {
        case 20: rsLevel
        case 21: cpLevel
        case 22: hhLevel
        default: c
        }
    }

    /// The indices of the voices in their arrays. (`SIMPLE_RS` .. `FILTER_BD_B`)
    static let simpleRS = 0
    static let simpleCP = 1
    static let simpleCH = 2
    static let simpleOH = 3
    static let filterBdA = 0
    static let filterBdB = 1

    /// `+4` (CDevice): the tick of the bar the pattern started at (song mode).
    public var patStart: Int32 = 0
    /// `+0x30`: the pattern-mode parameter copy (the DLL's order).
    public var params: Tr909Params = Tr909Device.defaultParams
    /// `+0x51`: the 32 patterns, 194 bytes each, as msg 73 sends them.
    public var patterns: [UInt8]
    /// `+0x1891`: the live parameters (the DLL's order).
    public var live: Tr909Params = Tr909Device.defaultParams
    /// `+0x18D3`: the playing pattern.
    public var curPattern: UInt8 = 0
    /// `+0x18D4`: the enable flag latched at the bar line.
    public var enabled: UInt8 = 1
    /// `+0x18D5`: set by a pattern wrap and by play; forces the next step to trigger.
    public var wrapped = false
    /// `+0x18D8`: the pattern position of the last step call.
    public var lastPos: Int32 = 0
    /// `+0x18E0`: the SIMPLE voices of RS, CP, CH and OH.
    public var simple = [SimpleVoice](repeating: SimpleVoice(), count: 4)
    /// `+0x18F0`: the PITCHED voices of LT, MT, HT, crash and ride.
    public var pitched = [PitchedVoice](repeating: PitchedVoice(), count: 5)
    /// `+0x1904`: the FILTER voices of the two bass drums.
    public var filter = [FilterVoice](repeating: FilterVoice(), count: 2)
    /// `+0x190C`: the snare's DUAL voice.
    public var dual = DualVoice()
    /// `+0x1910`: a new step armed the flam (cleared when it fires).
    public var flamPending = false
    /// `+0x1914`: the tick the flam waits to pass.
    public var flamTick: Int32 = 0
    /// `+0x1918`: the accent of the last step played.
    public var accent: Float = 0
    /// `+0x191C`: the gain of the instrument being triggered (accent times 0.8, 2.0 or 1.5).
    public var gain: Float = 0
    /// The song's global byte 0 (`sub_1001FCB0`), followed through slot 9.
    public var songMode = false
    /// `+0x18DC`: the sample table.
    var samples: SampleSet
    /// The process globals (the BD toggle `word_1014E544`, the snare counter `word_1014E548`).
    let process: ProcessState
    /// T909 (`word_1014E54C`, built by the first 909 ctor, `tr909TomStep`).
    let tomStep: [UInt16]
    /// DT (`flt_1014E64C`, the same ctor, `tr909Decay`).
    let decay: [Float]
    /// Not in the original (task-200): the hit being triggered has accent; `Sounding.ac` by
    /// sound.
    var hitAc = false
    var acBits: UInt32 = 0
    /// Not in the original (task-218): the plugin's pattern gate (`ChannelDevice.setGate`).
    public var patternGate = Gate()
    /// The hits per sound (`Sounding.hits`).
    var hits = [UInt32](repeating: 0, count: 16)
    /// Not in the original (task-245): the flams note-mode notes armed, by instrument column.
    public var noteFlam = [NoteFlam?](repeating: nil, count: 12)

    /// The ctor `sub_1002A380`: the parameter defaults in both copies, every pattern 16 empty
    /// steps (`sub_10018D20`, `sub_100197C0`), pattern 0, the enable latch 1, the flam unarmed,
    /// the voices silent. (`Tr909::new`)
    public init(_ samples: SampleSet, _ process: ProcessState) {
        var p = [UInt8](repeating: 0, count: Tr909Device.patternCount * Tr909Device.patternLen)
        for k in 0..<Tr909Device.patternCount {
            p[k * Tr909Device.patternLen + 1] = 16
        }
        patterns = p
        self.samples = samples
        self.process = process
        tomStep = tr909TomStep()
        decay = tr909Decay()
    }

    /// The accent of the step function (0x1002ACAF): `f32(AC * accent level * 0.03125f + 1.0)`.
    /// (`set_accent`)
    func setAccent(_ ac: UInt8) {
        accent = st((Double(ac) * Double(live[Tr909Device.ctrlAccent])) * Double(K909.accStep) + K909.accBase)
        hitAc = ac != 0
    }

    /// Note mode's hit (task-200): the General MIDI drum note's instrument as a step with it alone
    /// would play it, at the step value and AC byte of the velocity's band (`velocityBand`): the
    /// gain `f32(accent * 0.8)` or `f32(accent * 2.0)` of 0x1002B011 and 0x1002AD02. A flam band
    /// (value 3 or 4) arms the instrument's own flam, which `noteFlams` fires as the step's flam
    /// pass; any other band clears it, as a new step disarms the step's flam (task-245). The step
    /// function's flam is not touched. Velocity 0 is the note-off, which does nothing (the engine
    /// sends it to the note-off already): it neither plays nor arms a flam. (`key_on`)
    public func keyOn(_ note: UInt8, _ velocity: UInt8) {
        guard velocity > 0, let i = Tr909Device.gmNote(note) else { return }
        let (value, ac) = Tr909Device.velocityBand(velocity)
        setAccent(ac)
        let k = value == 1 || value == 3 ? K909.gainOn : K909.gainAccent
        gain = st(Double(accent) * k)
        trigger(i)
        noteFlam[i] = value > 2 ? NoteFlam(ac: ac, tick: nil) : nil
    }

    /// Not in the original (task-245): the note-mode flams at the block's tick and tempo (the
    /// note-mode clock's, Docs/plugin.md section 9.5), before the block's audio, where the step
    /// function's flam runs in a playing song. A flam armed since the last block takes its tick as
    /// the step does at 0x1002ABB0..0x1002ABC9: `tick + (flam * tempo) / 700000 + 1` (32-bit
    /// `imul`, `idiv`), with the Flam knob of that block; a later block whose tick is past it
    /// (signed, 0x1002AB87) retriggers the instrument at `f32(accent * 1.5)` with the note's AC
    /// byte (the flam pass, 0x1002B320, `dbl_10154350`), columns from 11 down to 1 as there.
    /// (`note_flams`)
    public func noteFlams(_ tick: Int32, _ tempo: Int32) {
        for i in stride(from: 11, through: 1, by: -1) {
            guard let f = noteFlam[i] else { continue }
            if let at = f.tick {
                if tick > at {
                    noteFlam[i] = nil
                    setAccent(f.ac)
                    gain = st(Double(accent) * K909.gainFlam)
                    trigger(i)
                }
            } else {
                let d = (Int32(live[Tr909Device.flam]) &* tempo) / K909.flamDiv
                noteFlam[i] = NoteFlam(ac: f.ac, tick: tick &+ d &+ 1)
            }
        }
    }

    /// The sounding mask and the AC flags of `Sounding`. (`sounding`)
    public var sounding: Sounding {
        var s = Sounding()
        s.mask = soundingMask
        s.ac = acBits
        s.hits = hits
        return s
    }

    /// `sounding`'s mask, made without an array (the snapshot reads it in the audio callback).
    public var soundingMask: UInt32 {
        typealias D = Tr909Device
        var mask: UInt32 = 0
        func on(_ bit: UInt32, _ audible: Bool) {
            if audible {
                mask |= 1 << bit
            }
        }
        on(Sound.bd, filter[D.filterBdA].isAudible() || filter[D.filterBdB].isAudible())
        on(Sound.sd, dual.isAudible())
        on(Sound.lt, pitched[0].isAudible())
        on(Sound.mt, pitched[1].isAudible())
        on(Sound.ht, pitched[2].isAudible())
        on(Sound.rs, simple[D.simpleRS].isAudible())
        on(Sound.cp, simple[D.simpleCP].isAudible())
        on(Sound.ch, simple[D.simpleCH].isAudible())
        on(Sound.oh, simple[D.simpleOH].isAudible())
        on(Sound.cc, pitched[3].isAudible())
        on(Sound.rc, pitched[4].isAudible())
        return mask
    }

    public var soundingAccent: UInt32 { acBits }
    public var soundingHits: [UInt32] { hits }

    /// Pattern `p`'s 194 bytes (test only in the Rust code).
    func pattern(_ p: UInt8) -> ArraySlice<UInt8> {
        let at = Int(p) * Tr909Device.patternLen
        return patterns[at..<(at + Tr909Device.patternLen)]
    }

    /// The header (shuffle flag, length) of pattern `p`, 0..255, read as the step function reads
    /// it (`objectByte`): a pattern number above 31 reads past the 32 patterns (OB-29).
    func header(_ p: UInt8) -> [UInt8] {
        let at = Int(p) * Tr909Device.patternLen
        return [objectByte(at), objectByte(at + 1)]
    }

    /// The byte at `off` from the patterns' start (`+0x51`) as the step function reads it, with
    /// no bound (OB-27, task-337): the 32 patterns, then the live block (`+0x1891`, laid out as
    /// `live`), then 0. Past the live block the original reads the panel's changed flags
    /// (`+0x18B2`) and the object's run-time state, which orb does not hold (task-339, option A: a
    /// deviation [G]). (`object_byte`)
    /// Not in the original: the step's 12 bytes as `step` reads them, kept here so that the step
    /// allocates nothing in the audio callback.
    var row = [UInt8](repeating: 0, count: 12)

    func objectByte(_ off: Int) -> UInt8 {
        if off < patterns.count {
            return patterns[off]
        }
        let i = off - patterns.count
        return i < live.count ? live[i] : 0
    }

    /// The sample in slot `n`. (`sample`)
    func sample(_ n: Int) -> Sample? {
        samples.get(1000 + UInt16(n))
    }

    static func barOf(_ now: Int32) -> Int32 {
        768 * (now / 768)
    }

    /// `DT[(d << 4) >> 7]`, the index the triggers compute from a decay byte, with no bound
    /// (0x1002D8E3, 0x1002DADD, 0x1002DC00); a byte above 127 is clamped to 127 (OB-29). (`dt`)
    func dt(_ d: UInt8) -> Float {
        decay[(Int(min(d, 127)) << 4) >> 7]
    }

    /// Instrument `i` (the switches at 0x1002AD2D, 0x1002B03C and 0x1002B359, cases 1..11) at the
    /// gain in `gain`. (`trigger`)
    func trigger(_ i: Int) {
        typealias D = Tr909Device
        let lv = live
        switch i {
        case D.bd: bass(lv[D.bdLevel], lv[D.bdDecay], lv[D.bdTune], lv[D.bdAttack])
        case D.sd: snare(lv[D.sdLevel], lv[D.sdTone], lv[D.sdTune], lv[D.sdSnappy])
        case D.lt: pitched(i, Slot.lt, lv[D.ltLevel], lv[D.ltLevel + 1], lv[D.ltLevel + 2])
        case D.mt: pitched(i, Slot.mt, lv[D.mtLevel], lv[D.mtLevel + 1], lv[D.mtLevel + 2])
        case D.ht: pitched(i, Slot.ht, lv[D.htLevel], lv[D.htLevel + 1], lv[D.htLevel + 2])
        case D.cc: pitched(i, Slot.cc, lv[D.ccLevel], lv[D.ccTune], K909.fixedDecay)
        case D.rc: pitched(i, Slot.rc, lv[D.rcLevel], lv[D.rcTune], K909.fixedDecay)
        case D.rs: simple(i, Slot.rs, lv[D.rsLevel], K909.fixedDecay)
        case D.cp: simple(i, Slot.cp, lv[D.cpLevel], K909.fixedDecay)
        case D.ch: simple(i, Slot.ch, lv[D.hhLevel], lv[D.chDecay])
        case D.oh: simple(i, Slot.oh, lv[D.hhLevel], lv[D.ohDecay])
        default: return
        }
        // not in the original: the hit's accent for `sounding` (sound = column - 1)
        let bit: UInt32 = 1 << UInt32(i - 1)
        hits[i - 1] = hits[i - 1] &+ 1
        if hitAc {
            acBits |= bit
        } else {
            acBits &= ~bit
        }
    }

    /// `sub_1002D8B4(sample, level, decay, i)`: RS, CP, CH and OH on their SIMPLE voices,
    /// `g = f32((((6.2e-5f*L)*L)*c)*gain)`, hold 0. The multiplier is `DT[d]` (RS, CP with
    /// d = 127: 1.0; OH), or for CH `f32(DT[d]^8)` (three squarings in the x87); CH first sets the
    /// open hi-hat's multiplier to 0.996 (the choke). (`simple`)
    func simple(_ i: Int, _ sample: Int, _ level: UInt8, _ decay: UInt8) {
        typealias D = Tr909Device
        let dt = self.dt(decay)
        let voice: Int
        let c: Float
        let m: Float
        switch i {
        case D.rs:
            (voice, c, m) = (D.simpleRS, K909.cRsOh, dt)
        case D.cp:
            (voice, c, m) = (D.simpleCP, K909.cCp, dt)
        case D.ch:
            // 0x1002D935: fld f32 DT; fmul st, st; fmul st, st; fmul st, st
            let x = Double(dt)
            let x2 = x * x
            let x4 = x2 * x2
            let x8 = x4 * x4
            // 0x1002D958: sub_1001E3D0(0.996) on the OH voice
            self.simple[D.simpleOH].setM(K909.choke)
            (voice, c, m) = (D.simpleCH, K909.cCh, st(x8))
        default:
            (voice, c, m) = (D.simpleOH, K909.cRsOh, dt)
        }
        let l = Double(level)
        let g = st((((Double(K909.levelScale) * l) * l) * Double(c)) * Double(gain))
        let s = self.sample(sample)
        self.simple[voice].trigger(s, g, m, 0)
    }

    /// `sub_1002DA24(sample, level, tune, decay, i)`: a tom or cymbal on its PITCHED voice,
    /// `g = f32(((L*(L*6.2e-5f))*kv)*gain)`, `m = DT[decay]`, hold 0, `step = T909[tune]`.
    /// (`pitched`)
    func pitched(_ i: Int, _ sample: Int, _ level: UInt8, _ tune: UInt8, _ decay: UInt8) {
        typealias D = Tr909Device
        let (voice, kv): (Int, Float) =
            switch i {
            case D.lt: (0, K909.kvLT)
            case D.mt: (1, K909.kvMT)
            case D.ht: (2, K909.kvHT)
            case D.cc: (3, K909.kvCY)
            default: (4, K909.kvCY)
            }
        let l = Double(level)
        let g = st(((l * (l * Double(K909.levelScale))) * Double(kv)) * Double(gain))
        let m = dt(decay)
        // 0x1002DAFB `mov dx, word_1014E54C[eax*2]`, the byte unmasked (128..255 would read DT
        // and on): clamped to 127 (OB-29, task-340 A)
        let step = UInt32(tomStep[Int(min(tune, 127))])
        let s = self.sample(sample)
        self.pitched[voice].trigger(s, g, m, 0, step)
    }

    /// `sub_1002DB24(level, decay, tune, attack)`: the bass drum on a FILTER voice. The sample is
    /// bd1..bd4 by `tune >> 5`; the global toggle picks the voice and fades the other one;
    /// `g = f32(((((L*k)*L)*k)*gain)*(1 - c))` with `c = C8[attack >> 4]`, `m = DT[decay]`.
    /// (`bass`)
    func bass(_ level: UInt8, _ decay: UInt8, _ tune: UInt8, _ attack: UInt8) {
        typealias D = Tr909Device
        // 0x1002DB3E: a signed divide by 32 of a byte; not clamped (the slots 29..32 for
        // 128..255, as the original)
        let sample = Slot.bd1 + (Int(tune) >> 5)
        let voice: Int
        if process.bd909 != 0 {
            filter[D.filterBdA].setM(K909.bdFade)
            process.bd909 = 0
            voice = D.filterBdB
        } else {
            filter[D.filterBdB].setM(K909.bdFade)
            process.bd909 = 1
            voice = D.filterBdA
        }
        let l = Double(level)
        let x = (l * (l * Double(K909.k))) * Double(K909.k)
        // 0x1002DBBC: `(attack << 3) >> 7`, no bound: a byte above 127 is clamped (OB-29)
        let c = tr909BdAttack[(Int(min(attack, 127)) << 3) >> 7]
        let g = st((x * Double(gain)) * (K909.one - Double(c)))
        let m = dt(decay)
        let s = self.sample(sample)
        filter[voice].trigger(s, g, m, 0, c)
    }

    /// `sub_1002DC54(level, tone, tune, snappy, i)`: the snare on the DUAL voice. A is sd1..sd5 by
    /// `(tune*5) >> 7`, B the noise sample of SEQ909 at the global counter;
    /// `g1 = f32((((L*k)*L)*k)*gain)`, `g2 = f32(snappy*0.01f)`, `m = 0.998`, hold `tone + 30`.
    /// (`snare`)
    func snare(_ level: UInt8, _ tone: UInt8, _ tune: UInt8, _ snappy: UInt8) {
        let g2 = st(Double(snappy) * Double(K909.snappyScale))
        let l = Double(level)
        let g1 = st(((l * (l * Double(K909.k))) * Double(K909.k)) * Double(gain))
        // 0x1002DCCD `SD[(tune*5) >> 7]`, no bound: clamped to 127 (OB-29)
        let a = Slot.bd1 + Int(tr909SdSample[(Int(min(tune, 127)) * 5) >> 7])
        let c = process.nextSnare909()
        let b = Slot.bd1 + Int(tr909SdNoiseSample[Int(tr909SdNoiseSeq[Int(c)])])
        let (sa, sb) = (self.sample(a), self.sample(b))
        dual.trigger(sa, g1, K909.sdDecayM, UInt32(tone) + K909.sdHold, sb, g2)
    }

    /// The live parameters from the pattern-mode copy. (`params_live`)
    func paramsLive() {
        copyInto(&live, params)
    }

    /// The pattern-mode block in RBS (controller) order (`sub_10019624`). (`params_rbs_order`)
    public func paramsRbsOrder() -> Tr909Params {
        (0..<params.count).map { params[Tr909Device.internalIndex($0)] }
    }

    // SongDevice

    public var patternParams: [UInt8] { params }

    /// Slot 1, 0x1002AAC0.
    public func step(_ tick: Int32, _ shuffled: Int32, _ tempo: Int32) throws(ZeroLength) {
        typealias D = Tr909Device
        if patternGate.closed {
            // not in the original (task-218): a closed gate does not step
            return
        }
        var pat = curPattern
        // the header of a pattern 0..255 (the byte at `curPattern`, unbounded)
        let head = Int(pat) * D.patternLen
        let (shuffle, len) = (objectByte(head), objectByte(head + 1))
        let t = shuffle != 0 ? shuffled : tick
        let base = songMode ? patStart : 0
        let period = 48 * UInt32(len)
        if period == 0 {
            // 0x1002AB49: `div` by zero, a divide error before anything is stored (OB-27)
            throw ZeroLength(pattern: pat)
        }
        // 0x1002AB49: unsigned (t - base) % (48*len); the step is the signed quotient by 48
        let v = Int32(bitPattern: UInt32(bitPattern: t &- base) % period)
        if lastPos &- v > 24 {
            wrapped = true
        }
        lastPos = v
        let step = (v / 48) & 0xFFFF
        let flam: Bool
        if step == Int32(live[D.lastStep]) && !wrapped {
            // 0x1002AB87: the same step: only an armed flam whose tick has passed (the
            // unshuffled tick, signed) goes on
            if !(flamPending && tick > flamTick) {
                return
            }
            flamPending = false
            flam = true
        } else {
            // 0x1002ABB0
            live[D.lastStep] = UInt8(truncatingIfNeeded: step)
            // imul (32 bits), cdq, idiv 700000
            let d = (Int32(live[D.flam]) &* tempo) / K909.flamDiv
            flamTick = tick &+ d &+ 1
            wrapped = false
            flamPending = true
            let q = tick / 48
            let s16 = q < 0 ? 0 &- ((0 &- q) & 15) : q & 15
            if s16 == 0 {
                // the bar line: the pending pattern (an open gate's, task-218) and the enable
                // flag
                let p = patternGate.latch(live[D.ctrlPattern])
                if p != curPattern {
                    curPattern = p
                    patStart = 768 * (tick / 768)
                    pat = p
                }
                enabled = live[D.ctrlEnabled]
            }
            flam = false
        }
        // 0x1002AC74
        if enabled == 0 {
            return
        }
        // 0x1002AC98: pattern + 2 + 12*step, unbounded: a step past the 16th (a length of
        // 17..255) reads the bytes after the pattern (OB-27)
        let at = Int(pat) * D.patternLen + 2 + 12 * Int(step)
        for k in 0..<12 {
            row[k] = objectByte(at + k)
        }
        // 0x1002ACAF: f32(AC * accent level * 0.03125f + 1.0)
        setAccent(row[D.ac])
        for i in stride(from: 11, through: 1, by: -1) {
            let v = row[i]
            let k: Double
            if flam {
                // 0x1002B320: values above 2 retrigger at x1.5
                if v <= 2 {
                    continue
                }
                k = K909.gainFlam
            } else {
                switch v {
                case 1, 3: k = K909.gainOn
                case 2, 4: k = K909.gainAccent
                default: continue
                }
            }
            gain = st(Double(accent) * k)
            trigger(i)
        }
    }

    /// Slot 2, 0x1002B670: the argument is not read; the bar of the song's position, the pending
    /// pattern and the enable flag.
    public func relocate(_ tick: Int32, _ now: Int32) {
        patStart = Tr909Device.barOf(now)
        // an open gate's pattern instead of the controller's (task-218)
        let p = patternGate.latch(live[Tr909Device.ctrlPattern])
        if p != curPattern {
            curPattern = p
        }
        enabled = live[Tr909Device.ctrlEnabled]
    }

    /// Slot 3, 0x1002B6C0.
    public func start(_ now: Int32) {
        wrapped = true
        patStart = Tr909Device.barOf(now)
        // not in the original (task-245): Play forgets note mode's flams
        for i in noteFlam.indices {
            noteFlam[i] = nil
        }
    }

    /// Slot 4, 0x100106C0: slot 6.
    public func stop() {
        silence()
    }

    /// Slot 5, 0x1000F4F0: slot 6.
    public func reset() {
        silence()
    }

    /// Slot 6, 0x1002DD40: slot 1 (0x1001EB30) on every voice.
    public func silence() {
        for k in simple.indices {
            simple[k].silence()
        }
        for k in filter.indices {
            filter[k].silence()
        }
        for k in pitched.indices {
            pitched[k].silence()
        }
        dual.silence()
        // not in the original (task-245): and note mode's flams
        for i in noteFlam.indices {
            noteFlam[i] = nil
        }
    }

    /// Slot 9, 0x1002D510: entering song mode saves the live block into the pattern-mode copy,
    /// leaving it restores it (all 33 bytes).
    public func setSongMode(_ on: Bool) {
        if on {
            copyInto(&params, live)
        } else {
            paramsLive()
        }
        songMode = on
    }

    /// Msg 73 (0x1002BE90 → `sub_100199A0`): the parameter block (RBS order, permuted into the
    /// DLL's by `sub_100196F4`) into the pattern-mode copy, and the patterns; in pattern mode the
    /// block also goes live (bytes 30..32 included).
    public func data(_ payload: [UInt8], _ songMode: Bool) {
        for c in 0..<33 {
            params[Tr909Device.internalIndex(c)] = payload[c]
        }
        let n = Tr909Device.patternCount * Tr909Device.patternLen
        // (into the array's own storage: the audio callback runs it)
        copyInto(&patterns, payload[33..<(33 + n)])
        if !songMode {
            paramsLive()
        }
    }

    /// Slot 11, 0x1002C6D0: controllers 0..29 set the live byte (20..22 permuted), every
    /// controller also the panel's "changed" flag at `+0x18B2 + ctrl` (not modelled).
    public func setParam(_ ctrl: UInt8, _ value: UInt8) {
        if Int(ctrl) <= Tr909Device.lastCtrl {
            live[Tr909Device.internalIndex(Int(ctrl))] = value
        }
    }

    /// Msg 74 `{ctrl, v}` (0x1002BF12, sender `sub_445C41`): controllers 0..29 as slot 11, with
    /// the same permutation of 20..22 (0x1002C359, 0x1002C38D, 0x1002C3C1 store `+0x18A6`,
    /// `+0x18A7`, `+0x18A5`), 30 nothing (0x1002C555: the last-step byte stays), 31 the unused live
    /// byte 31 (`+0x18B0`, 0x1002C557); then the changed flag `+0x18B2 + ctrl` is cleared (not
    /// modelled).
    /// The pattern array, for the panel's pattern messages. (`patterns_mut`)
    public func patternsMut(_ body: (inout [UInt8]) -> Void) -> Bool {
        body(&patterns)
        return true
    }

    public func paramMessage(_ ctrl: UInt8, _ value: UInt8) {
        if ctrl == 31 {
            live[31] = value
        } else {
            setParam(ctrl, value)
        }
    }

    /// Slot 7 (0x10026C40, the 303's): controllers 0 and 1 of the track are quantised to a bar.
    public func quantise(_ track: inout TrackMut) {
        track.setQuant(UInt8(Tr909Device.ctrlEnabled), 32)
        track.setQuant(UInt8(Tr909Device.ctrlPattern), 32)
    }

    /// Slot 8 (0x1002D480): an event at `tick` of every controller 0..29 with the pattern-mode
    /// copy's value in RBS order (`sub_10019624`) is inserted (`sub_1001F900`).
    public func insertPattern(_ track: inout TrackMut, _ tick: Int32) {
        // `paramsRbsOrder()[c]`, read in place (the audio callback runs it)
        for c in 0..<Tr909Device.initCtrls {
            track.insert(tick, UInt8(c), params[Tr909Device.internalIndex(c)])
        }
    }

    // ChannelDevice

    public var playingPattern: UInt8? { curPattern }

    /// `sub_1002B8C0`: slot 6 (`[eax+18h]`), then the table `+0x18DC`. The old table and the samples
    /// the voices held go into `retired` (`Voice::retire`), for the player to free off the audio
    /// thread. (`set_samples`)
    public func setSamples(_ samples: SampleSet, _ retired: inout Retired) {
        silence()
        for i in simple.indices {
            simple[i].retire(&retired)
        }
        for i in filter.indices {
            filter[i].retire(&retired)
        }
        for i in pitched.indices {
            pitched[i].retire(&retired)
        }
        dual.retire(&retired)
        let old = self.samples
        self.samples = samples
        // no room: dropped here (`Retired.setRoom` has room for both drum machines)
        _ = retired.keepSet(old)
    }

    public func liveNoteOn(_ note: UInt8, _ velocity: UInt8) {
        keyOn(note, velocity)
    }

    public var gate: Gate { patternGate }

    public func setGate(_ g: Gate, _ c: GateClock) {
        let old = patternGate
        patternGate = g
        if !g.starts(old) {
            // a close: the fade-out and slot 6 are `Frame.block`'s
            return
        }
        // slot 2 with the gate's pattern
        relocate(c.now, c.now)
        let base = songMode ? patStart : 0
        if let v = gateArm(header(curPattern)[...], base, c) {
            // the next step triggers, on time; no flam of the step skipped
            live[Tr909Device.lastStep] = UInt8((v / 48) & 0xFF)
            lastPos = v
            wrapped = false
            flamPending = false
        } else {
            // the step triggers, its flam state anew
            wrapped = true
            if c.playing {
                // a length of 0 changes nothing (the original's step faults before any store; the
                // gate is not in the original)
                try? step(c.now, c.shuffled, c.tempo)
            }
        }
    }

    /// Slot 14 ends with an unconditional `call sub_1001E9A0` at 0x1002B8AF from `esp0 - 0x18`
    /// (four register pushes, `push esi` 0x1002B6F8, `push edi` 0x1002B8A5), whose return address
    /// 0x1002B8B4 stays at `esp0 - 0x1C` (measured, task-069). The value holds at the DLL's
    /// preferred base 0x10000000 (it moves with the load address), which the corpus and rbhost
    /// assume.
    public var stackWord: Int32? { 0x1002_B8B4 }

    /// Slot 14, 0x1002B6F0: the bus is zeroed, then the voices add in this order: BD A, BD B, SD,
    /// LT, MT, HT, RS, CP, CH, OH, crash, ride (every per-instrument output is null in the export,
    /// so all go to bus 0). Not in the original (task-245): first the flams note-mode notes armed
    /// (`noteFlams`); only notes arm them, so a playing song never runs one. (`process`, with
    /// `voices`)
    public func process(_ bus: inout Block, _ ctx: BlockContext) {
        typealias D = Tr909Device
        if noteFlam.contains(where: { $0 != nil }) {
            noteFlams(ctx.tick, Int32(bitPattern: ctx.tempo))
        }
        bus.withUnsafeMutableBufferPointer { out in
            out.update(repeating: 0.0)
            filter[D.filterBdA].process(out)
            filter[D.filterBdB].process(out)
            dual.process(out)
            pitched[0].process(out)
            pitched[1].process(out)
            pitched[2].process(out)
            simple[D.simpleRS].process(out)
            simple[D.simpleCP].process(out)
            simple[D.simpleCH].process(out)
            simple[D.simpleOH].process(out)
            pitched[3].process(out)
            pitched[4].process(out)
        }
    }
}
