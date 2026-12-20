// The TR-808 (`CTR808Device`, vtable 0x10034154, 0x1910 bytes, ctor `sub_10026F70`;
// Docs/initial_investigation.md sections 7.1..7.3). Follows crates/orb-engine/src/tr808.rs.
//
// The step function (slot 1, 0x10027690) plays the current pattern on the sequencer's ticks: on
// each new step it computes the accent and triggers the step's instruments in ascending column
// order (`sub_10027894`). Each instrument plays on its own voice of the classes in Drums.swift;
// the bass drum alternates between two voices through a process-global flag, and the snare's
// noise sample follows a fixed sequence indexed by a process-global counter (both in
// `ProcessState`). The audio (slot 14, 0x100280B0) zeroes the bus and adds the voices in a fixed
// order.
//
// The device keeps the DLL's fields; each field's doc names its offset.
//
// Swift: the device is `Tr808Device` (the song model already has `Tr808`); the constants of the
// triggers are in the namespace `K808`. Not ported (out of this port's scope): the per-instrument
// outputs (`OUTPUTS`, `VOICE_OUTPUT`, `process_split`), the panel's `patterns_mut`, and the
// `Retired` list of `set_samples`.

/// The parameter block (`+0x30` pattern-mode copy, `+0x1890` live): controllers 0..28 in RBS42
/// order, then the step function's last step at byte 29 and two unused bytes. 32 bytes.
/// (`Params`)
public typealias Tr808Params = [UInt8]

enum K808 {
    // The step function and the triggers (0x10153F40.., 0x10154200..).
    /// `flt_10153F48`: the accent step. (`ACC_STEP`)
    static let accStep: Float = 0.03125
    /// `dbl_10153F40`. (`ACC_BASE`)
    static let accBase: Double = 1.0
    /// `flt_10153F4C`, `flt_10154200`, `flt_10154224`, `flt_1015422C`: f32 1/127. (`K`)
    static let k = Float(bitPattern: 0x3C01_0204)
    /// `flt_10153F50`, `flt_10154228`: the level scale of BD, CY, RS, CP, CB, OH and CH.
    /// (`LEVEL_SCALE`)
    static let levelScale = Float(bitPattern: 0x3BA3_D70A)  // 0.005
    /// `flt_10154230`: the snare's level scale. (`SD_SCALE`)
    static let sdScale = Float(bitPattern: 0x3CCC_CCCD)  // 0.025
    /// `dbl_10154218`: `1 - c` of the bass drum. (`ONE`)
    static let one: Double = 1.0
    /// The bass drum's fade of its other voice (`mov eax, 3F7D70A4h` at 0x1002A0E5). (`BD_FADE`)
    static let bdFade = Float(bitPattern: 0x3F7D_70A4)  // 0.99
    /// The open hi-hat's multiplier (`mov esi, 3F7F7CEEh` at 0x10027E4F). (`OH_DECAY_M`)
    static let ohDecayM = Float(bitPattern: 0x3F7F_7CEE)  // 0.998
    /// `mov ecx, 3F800000h` at 0x100278BF: the multiplier of every other instrument.
    /// (`NO_DECAY`)
    static let noDecay: Float = 1.0
}

/// An `fstp dword`: the Double value rounded to Float. (tr808.rs `st`)
@inline(__always)
fileprivate func st(_ x: Double) -> Float {
    Float(x)
}

/// A TR-808. (tr808.rs `Tr808`)
public final class Tr808Device: ChannelDevice {
    /// Live/param byte indices. (`ENABLED` .. `CH_LEVEL`)
    public static let ctrlEnabled = 0
    public static let ctrlPattern = 1
    public static let ctrlAccent = 2
    public static let bdLevel = 3
    public static let bdTone = 4
    public static let bdDecay = 5
    public static let sdLevel = 6
    public static let sdTone = 7
    public static let sdSnappy = 8
    /// The toms' level, tuning and selector: low at 9, mid at 12, high at 15.
    public static let ltLevel = 9
    public static let mtLevel = 12
    public static let htLevel = 15
    public static let rsLevel = 18
    public static let rsSelect = 19
    public static let cpLevel = 20
    public static let cpSelect = 21
    public static let cbLevel = 22
    public static let cyLevel = 23
    public static let cyTone = 24
    public static let cyDecay = 25
    public static let ohLevel = 26
    public static let ohDecay = 27
    public static let chLevel = 28
    /// The last controller. (`LAST_CTRL`)
    public static let lastCtrl = chLevel
    /// Byte 29 of the live block (`+0x18AD`): the last step the step function played.
    /// (`LAST_STEP`)
    static let lastStep = 29
    /// One pattern: shuffle flag, length, 16 steps of 12 columns. (`PATTERN_LEN`)
    public static let patternLen = 194
    /// (`PATTERNS`)
    public static let patternCount = 32
    /// The step columns: 0 the accent, then the instruments in trigger order. (`AC` .. `CH`)
    public static let ac = 0
    public static let bd = 1
    public static let sd = 2
    public static let lt = 3
    public static let mt = 4
    public static let ht = 5
    public static let rs = 6
    public static let cp = 7
    public static let cb = 8
    public static let cy = 9
    public static let oh = 10
    public static let ch = 11

    /// The sounds of `Sounding` (not in the original; task-200): bit `column - 1` for the
    /// instrument columns (the shared slots' tom, rim shot and clap), then the shared slots' other
    /// sounds. (`sound`)
    public enum Sound {
        public static let bd: UInt32 = 0
        public static let sd: UInt32 = 1
        public static let lt: UInt32 = 2
        public static let mt: UInt32 = 3
        public static let ht: UInt32 = 4
        public static let rs: UInt32 = 5
        public static let cp: UInt32 = 6
        public static let cb: UInt32 = 7
        public static let cy: UInt32 = 8
        public static let oh: UInt32 = 9
        public static let ch: UInt32 = 10
        public static let lc: UInt32 = 11
        public static let mc: UInt32 = 12
        public static let hc: UInt32 = 13
        public static let cl: UInt32 = 14
        public static let ma: UInt32 = 15
    }

    /// The device's sample slots (`+0x18D8`, the mod's table: slot `n` at `+4n`), with the
    /// built-in kit slot `n` = resource `999 + n` (`sub_1001A030`). (`slot`)
    public enum Slot {
        public static let bd = 1
        public static let cb = 11
        public static let ch = 12
        public static let cl = 13
        public static let cp = 14
        public static let cy = 15
        public static let hc = 16
        public static let ht = 17
        public static let lc = 18
        public static let lt = 19
        public static let ma = 20
        public static let mc = 21
        public static let mt = 22
        public static let oh = 23
        public static let rs = 24
    }

    /// Note mode's velocity from which a hit has accent (task-200, Docs/midi.md section 5.5).
    /// (`ACCENT_VELOCITY`)
    public static let accentVelocity: UInt8 = 100

    /// The instrument column a General MIDI drum note plays (Docs/midi.md section 5.4), with the
    /// shared slot's sound it names: true the tom, rim shot or clap, false the conga, claves or
    /// maracas, nil for an instrument with one sound. (`gm_note`)
    public static func gmNote(_ note: UInt8) -> (Int, Bool?)? {
        switch note {
        case 36: (bd, nil)
        case 37: (rs, true)
        case 38: (sd, nil)
        case 39: (cp, true)
        case 42: (ch, nil)
        case 43: (lt, true)
        case 46: (oh, nil)
        case 47: (mt, true)
        case 49: (cy, nil)
        case 50: (ht, true)
        case 56: (cb, nil)
        case 62: (ht, false)
        case 63: (mt, false)
        case 64: (lt, false)
        case 70: (cp, false)
        case 75: (rs, false)
        default: nil
        }
    }

    /// The parameter block of `sub_10018FB0` (ctor, both copies). (`DEFAULT_PARAMS`)
    public static let defaultParams: Tr808Params = [
        1, 0, 40, 100, 64, 64, 100, 64, 64, 100, 64, 0, 100, 64, 0, 100, 64, 0, 100, 0, 100, 0, 100,
        100, 0, 100, 100, 100, 100, 0, 0, 0,
    ]

    /// The indices of the voices in their arrays. (`SIMPLE_RS` .. `FILTER_CY`)
    static let simpleRS = 0
    static let simpleCP = 1
    static let simpleCB = 2
    static let simpleOH = 3
    static let simpleCH = 4
    static let filterBdA = 0
    static let filterBdB = 1
    static let filterCY = 2

    /// `+4` (CDevice): the tick of the bar the pattern started at (song mode).
    public var patStart: Int32 = 0
    /// `+0x30`: the pattern-mode parameter copy.
    public var params: Tr808Params = Tr808Device.defaultParams
    /// `+0x50`: the 32 patterns, 194 bytes each, as msg 56 sends them.
    public var patterns: [UInt8]
    /// `+0x1890`: the live parameters.
    public var live: Tr808Params = Tr808Device.defaultParams
    /// `+0x18D0`: the playing pattern.
    public var curPattern: UInt8 = 0
    /// `+0x18D1`: the enable flag latched at the bar line.
    public var enabled: UInt8 = 1
    /// `+0x18D2`: set by a pattern wrap and by play; forces the next step to trigger.
    public var wrapped = false
    /// `+0x18D4`: the pattern position of the last step call.
    public var lastPos: Int32 = 0
    /// `+0x18DC`: the SIMPLE voices of RS/CL, CP/MA, CB, OH and CH.
    public var simple = [SimpleVoice](repeating: SimpleVoice(), count: 5)
    /// `+0x18F0`: the PITCHED voices of LT/LC, MT/MC and HT/HC.
    public var pitched = [PitchedVoice](repeating: PitchedVoice(), count: 3)
    /// `+0x18FC`: the FILTER voices of the two bass drums and CY.
    public var filter = [FilterVoice](repeating: FilterVoice(), count: 3)
    /// `+0x1908`: the snare's DUAL voice.
    public var dual = DualVoice()
    /// `+0x190C`: the accent of the last step played.
    public var accent: Float = 0
    /// The song's global byte 0 (`sub_1001FCB0`), followed through slot 9.
    public var songMode = false
    /// `+0x18D8`: the sample table.
    var samples: SampleSet
    /// The process globals (the BD toggle `word_1014CBD0`, the snare counter `word_1014CBD4`).
    let process: ProcessState
    /// T808 (`word_1014CBD8`, built by the first 808 ctor, `tr808TomStep`).
    let tomStep: [UInt16]
    /// Not in the original (task-200): the shared slots LT/LC, MT/MC, HT/HC, RS/CL, CP/MA last
    /// played their second sound (conga, claves, maracas).
    var alt = [Bool](repeating: false, count: 5)
    /// Not in the original: the hit being triggered has accent; `Sounding.ac` by sound.
    var hitAc = false
    var acBits: UInt32 = 0
    /// Not in the original (task-218): the plugin's pattern gate (`ChannelDevice.setGate`).
    public var patternGate = Gate()
    /// The hits per sound (`Sounding.hits`).
    var hits = [UInt32](repeating: 0, count: 16)

    /// The ctor `sub_10026F70`: the parameter defaults in both copies, every pattern 16 empty
    /// steps (`sub_10018D20`, `sub_100197C0`), pattern 0, the enable latch 1, the voices silent.
    /// (`Tr808::new`)
    public init(_ samples: SampleSet, _ process: ProcessState) {
        var p = [UInt8](repeating: 0, count: Tr808Device.patternCount * Tr808Device.patternLen)
        for k in 0..<Tr808Device.patternCount {
            p[k * Tr808Device.patternLen + 1] = 16
        }
        patterns = p
        self.samples = samples
        self.process = process
        tomStep = tr808TomStep()
    }

    /// The accent of the step function (0x10027821): `f32(AC * accent level * 0.03125f + 1.0)`.
    /// (`set_accent`)
    func setAccent(_ ac: UInt8) {
        accent = st((Double(ac) * Double(live[Tr808Device.ctrlAccent])) * Double(K808.accStep) + K808.accBase)
        hitAc = ac != 0
    }

    /// Note mode's hit (task-200): the General MIDI drum note's instrument as a step with it alone
    /// would play it, with AC (1, as the 808's AC row) at velocity `accentVelocity` and up. A
    /// shared slot plays the sound the note names, whatever its switch says; the switch is not
    /// changed. (`key_on`)
    public func keyOn(_ note: UInt8, _ velocity: UInt8) {
        guard let (i, select) = Tr808Device.gmNote(note) else { return }
        setAccent(velocity >= Tr808Device.accentVelocity ? 1 : 0)
        triggerAs(i, select)
    }

    /// The sounding mask and the AC flags of `Sounding`. (`sounding`)
    public var sounding: Sounding {
        var s = Sounding()
        s.mask = soundingMask
        s.ac = acBits
        s.hits = hits
        return s
    }

    /// `sounding`'s mask, made without an array (the snapshot reads it in the audio callback):
    /// the shared voices in order, each with its first sound or, after an alternate trigger,
    /// its second (LT/LC, MT/MC, HT/HC, RS/CL, CP/MA).
    public var soundingMask: UInt32 {
        var mask: UInt32 = 0
        func on(_ bit: UInt32, _ audible: Bool) {
            if audible {
                mask |= 1 << bit
            }
        }
        func shared(_ k: Int, _ first: UInt32, _ second: UInt32, _ audible: Bool) {
            on(alt[k] ? second : first, audible)
        }
        on(Sound.bd, filter[Tr808Device.filterBdA].isAudible() || filter[Tr808Device.filterBdB].isAudible())
        on(Sound.cy, filter[Tr808Device.filterCY].isAudible())
        on(Sound.sd, dual.isAudible())
        shared(0, Sound.lt, Sound.lc, pitched[0].isAudible())
        shared(1, Sound.mt, Sound.mc, pitched[1].isAudible())
        shared(2, Sound.ht, Sound.hc, pitched[2].isAudible())
        shared(3, Sound.rs, Sound.cl, simple[Tr808Device.simpleRS].isAudible())
        shared(4, Sound.cp, Sound.ma, simple[Tr808Device.simpleCP].isAudible())
        on(Sound.cb, simple[Tr808Device.simpleCB].isAudible())
        on(Sound.oh, simple[Tr808Device.simpleOH].isAudible())
        on(Sound.ch, simple[Tr808Device.simpleCH].isAudible())
        return mask
    }

    public var soundingAccent: UInt32 { acBits }
    public var soundingHits: [UInt32] { hits }

    /// Records the hit of `bit` for `sounding`. (`hit`)
    func hit(_ bit: UInt32) {
        hits[Int(bit)] = hits[Int(bit)] &+ 1
        if hitAc {
            acBits |= 1 << bit
        } else {
            acBits &= ~(1 << bit)
        }
    }

    /// Pattern `p`'s 194 bytes (test only in the Rust code).
    func pattern(_ p: UInt8) -> ArraySlice<UInt8> {
        let at = Int(p) * Tr808Device.patternLen
        return patterns[at..<(at + Tr808Device.patternLen)]
    }

    /// The header (shuffle flag, length) of pattern `p`, 0..255, read as the step function reads
    /// it (`objectByte`): a pattern number above 31 reads past the 32 patterns (OB-29).
    func header(_ p: UInt8) -> [UInt8] {
        let at = Int(p) * Tr808Device.patternLen
        return [objectByte(at), objectByte(at + 1)]
    }

    /// The byte at `off` from the patterns' start (`+0x50`) as the step function reads it, with no
    /// bound (OB-27, task-337): the 32 patterns, then the live block (`+0x1890`, laid out as
    /// `live`), then 0. Past the live block the original reads the panel's changed flags
    /// (`+0x18B0`) and the object's run-time state, which orb does not hold (task-339, option A:
    /// a deviation [G]). (`object_byte`)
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
        samples.get(999 + UInt16(n))
    }

    static func barOf(_ now: Int32) -> Int32 {
        768 * (now / 768)
    }

    /// `((L*k)*L)*scale*accent` as the SIMPLE instruments, BD and CY compute it (f64, unrounded).
    /// (`level`)
    func level(_ l: UInt8, _ scale: Float) -> Double {
        let l = Double(l)
        return (((Double(K808.k) * l) * l) * Double(scale)) * Double(accent)
    }

    /// Instrument `i` (`sub_10027894`, cases 1..11). (`trigger`)
    func trigger(_ i: Int) {
        triggerAs(i, nil)
    }

    /// Instrument `i`; a shared slot plays its first sound (tom, rim shot, clap) when `select` is
    /// true, its second when false, and what its switch says when nil (the step function's case).
    /// (`trigger_as`)
    func triggerAs(_ i: Int, _ select: Bool?) {
        typealias D = Tr808Device
        let lv = live
        switch i {
        case D.bd:
            bassOrCymbal(true)
        case D.cy:
            bassOrCymbal(false)
        case D.sd:
            snare()
        case D.lt, D.mt, D.ht:
            tom(i, select)
        case D.rs, D.cp, D.cb:
            let voice: Int
            let level: UInt8
            let sample: Int
            switch i {
            case D.rs:
                (voice, level) = (D.simpleRS, lv[D.rsLevel])
                sample = (select ?? (lv[D.rsSelect] != 0)) ? Slot.rs : Slot.cl
            case D.cp:
                (voice, level) = (D.simpleCP, lv[D.cpLevel])
                sample = (select ?? (lv[D.cpSelect] != 0)) ? Slot.cp : Slot.ma
            default:
                (voice, level, sample) = (D.simpleCB, lv[D.cbLevel], Slot.cb)
            }
            let g = st(self.level(level, K808.levelScale))
            let s = self.sample(sample)
            simple[voice].trigger(s, g, K808.noDecay, 0)
            let bit: UInt32 =
                switch sample {
                case Slot.rs: Sound.rs
                case Slot.cl: Sound.cl
                case Slot.cp: Sound.cp
                case Slot.ma: Sound.ma
                default: Sound.cb
                }
            switch i {
            case D.rs: alt[3] = sample == Slot.cl
            case D.cp: alt[4] = sample == Slot.ma
            default: break
            }
            hit(bit)
        case D.oh:
            // 0x10027DDB: level >> 1, hold 4*decay, m 0.998
            let g = st(self.level(lv[D.ohLevel] >> 1, K808.levelScale))
            let s = self.sample(Slot.oh)
            simple[D.simpleOH].trigger(s, g, K808.ohDecayM, 4 * UInt32(lv[D.ohDecay]))
            hit(Sound.oh)
        case D.ch:
            // 0x10027E90: (2*level)/3, then every SIMPLE voice's hold is cleared (the choke)
            let g = st(self.level(UInt8(truncatingIfNeeded: (2 * Int32(lv[D.chLevel])) / 3), K808.levelScale))
            let s = self.sample(Slot.ch)
            simple[D.simpleCH].trigger(s, g, K808.noDecay, 0)
            for k in simple.indices {
                simple[k].setHold(0)
            }
            hit(Sound.ch)
        default:
            break
        }
    }

    /// `sub_1002A0B4`: the bass drum (`bd`) or the cymbal on a FILTER voice. (`bass_or_cymbal`)
    func bassOrCymbal(_ bd: Bool) {
        typealias D = Tr808Device
        let lv = live
        let (level, decay, tone, sample) =
            bd
            ? (lv[D.bdLevel], lv[D.bdDecay], lv[D.bdTone], Slot.bd)
            : (lv[D.cyLevel], lv[D.cyDecay], lv[D.cyTone], Slot.cy)
        let voice: Int
        if bd {
            // 0x1002A0DA: the global toggle picks the voice and fades the other one
            if process.bd808 != 0 {
                filter[D.filterBdA].setM(K808.bdFade)
                process.bd808 = 0
                voice = D.filterBdB
            } else {
                filter[D.filterBdB].setM(K808.bdFade)
                process.bd808 = 1
                voice = D.filterBdA
            }
        } else {
            voice = D.filterCY
        }
        // 0x1002A171 `TONE8[tone >> 4]`, 0x1002A18A `DEC16[decay >> 3]`, no bound: a byte above
        // 127 is clamped to 127 (OB-29, task-340 A)
        let c = tr808Tone[Int(min(tone, 127) >> 4)]
        let m = tr808Decay[Int(min(decay, 127) >> 3)]
        let x = self.level(level, K808.levelScale)
        let g = bd ? st((K808.one - Double(c)) * x) : st(x)
        let s = self.sample(sample)
        filter[voice].trigger(s, g, m, 0, c)
        hit(bd ? Sound.bd : Sound.cy)
    }

    /// `sub_1002A1E4`: the snare on the DUAL voice; the noise sample follows SEQ808 at the global
    /// counter. (`snare`)
    func snare() {
        typealias D = Tr808Device
        let lv = live
        let sk = Double(lv[D.sdSnappy]) * Double(K808.k)
        let l = Double(lv[D.sdLevel])
        let g1 = st((((l * Double(K808.k)) * l) * Double(K808.sdScale)) * Double(accent))
        let g2 = st(sk * sk)
        // 0x1002A268 `SD[(tone*5) >> 7]`, no bound: clamped to 127 (OB-29)
        let a = Int(tr808SdSample[(Int(min(lv[D.sdTone], 127)) * 5) >> 7]) + 1
        let c = process.nextSnare808()
        let b = Int(tr808SdNoiseSample[Int(tr808SdNoiseSeq[Int(c)])]) + 1
        let (sa, sb) = (self.sample(a), self.sample(b))
        dual.trigger(sa, g1, K808.noDecay, 0, sb, g2)
        hit(Sound.sd)
    }

    /// `sub_1002A004`: a tom (selector set, or `select` true) or conga on its PITCHED voice.
    /// (`tom`)
    func tom(_ i: Int, _ select: Bool?) {
        typealias D = Tr808Device
        let base = D.ltLevel + 3 * (i - D.lt)
        let (level, tune) = (live[base], live[base + 1])
        let tom = select ?? (live[base + 2] != 0)
        let sample: Int =
            switch (i, tom) {
            case (D.lt, true): Slot.lt
            case (D.lt, false): Slot.lc
            case (D.mt, true): Slot.mt
            case (D.mt, false): Slot.mc
            case (_, true): Slot.ht
            case (_, false): Slot.hc
            }
        let l = Double(level)
        let g = st((((l * Double(K808.k)) * l) * Double(K808.k)) * Double(accent))
        // 0x1002A070 `mov dl, byte ptr word_1014CBD8[eax*2]; mov dh, ...+1`: the u16 entry, the
        // byte unmasked; above 127 it is clamped to 127 (OB-29, task-340 A)
        let step = UInt32(tomStep[Int(min(tune, 127))])
        let s = self.sample(sample)
        pitched[i - D.lt].trigger(s, g, K808.noDecay, 0, step)
        alt[i - D.lt] = !tom
        let k = UInt32(i - D.lt)
        hit(tom ? Sound.lt + k : Sound.lc + k)
    }

    /// The live parameters from the pattern-mode copy. (`params_live`)
    func paramsLive() {
        copyInto(&live, params)
    }

    // SongDevice

    public var patternParams: [UInt8] { params }

    /// Slot 1, 0x10027690.
    public func step(_ tick: Int32, _ shuffled: Int32, _ tempo: Int32) throws(ZeroLength) {
        if patternGate.closed {
            // not in the original (task-218): a closed gate does not step
            return
        }
        var pat = curPattern
        // the header of a pattern 0..255 (the byte at `curPattern`, unbounded)
        let head = Int(pat) * Tr808Device.patternLen
        let (shuffle, len) = (objectByte(head), objectByte(head + 1))
        let t = shuffle != 0 ? shuffled : tick
        let base = songMode ? patStart : 0
        let period = 48 * UInt32(len)
        if period == 0 {
            // 0x10027713: `div` by zero, a divide error before anything is stored (OB-27)
            throw ZeroLength(pattern: pat)
        }
        // 0x10027713: unsigned (t - base) % (48*len); the step is the signed quotient by 48
        let v = Int32(bitPattern: UInt32(bitPattern: t &- base) % period)
        let step = (v / 48) & 0xFF
        if lastPos &- v > 24 {
            wrapped = true
        }
        lastPos = v
        if step == Int32(live[Tr808Device.lastStep]) && !wrapped {
            return
        }
        // 0x10027772
        live[Tr808Device.lastStep] = UInt8(truncatingIfNeeded: step)
        wrapped = false
        let q = tick / 48
        let s16 = q < 0 ? 0 &- ((0 &- q) & 15) : q & 15
        if s16 == 0 {
            // the bar line: the pending pattern (an open gate's, task-218) and the enable flag
            let p = patternGate.latch(live[Tr808Device.ctrlPattern])
            if p != curPattern {
                curPattern = p
                patStart = 768 * (tick / 768)
                pat = p
            }
            enabled = live[Tr808Device.ctrlEnabled]
        }
        if enabled == 0 {
            return
        }
        // 0x1002780F: pattern + 2 + 12*step, unbounded: a step past the 16th (a length of
        // 17..255) reads the bytes after the pattern (OB-27)
        let at = Int(pat) * Tr808Device.patternLen + 2 + 12 * Int(step)
        for k in 0..<12 {
            row[k] = objectByte(at + k)
        }
        // 0x10027821: f32(AC * accent level * 0.03125f + 1.0)
        setAccent(row[Tr808Device.ac])
        for i in 1..<12 where row[i] != 0 {
            trigger(i)
        }
    }

    /// Slot 2, 0x10028030: the argument is not read; the bar of the song's position, the pending
    /// pattern and the enable flag.
    public func relocate(_ tick: Int32, _ now: Int32) {
        patStart = Tr808Device.barOf(now)
        // an open gate's pattern instead of the controller's (task-218)
        let p = patternGate.latch(live[Tr808Device.ctrlPattern])
        if p != curPattern {
            curPattern = p
        }
        enabled = live[Tr808Device.ctrlEnabled]
    }

    /// Slot 3, 0x10028080.
    public func start(_ now: Int32) {
        wrapped = true
        patStart = Tr808Device.barOf(now)
    }

    /// Slot 4, 0x100106C0: slot 6.
    public func stop() {
        silence()
    }

    /// Slot 5, 0x1000F4F0: slot 6.
    public func reset() {
        silence()
    }

    /// Slot 6, 0x1002A2D0: slot 1 (0x1001EB30) on every voice.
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
    }

    /// Slot 9, 0x10029E30: entering song mode saves the live block into the pattern-mode copy,
    /// leaving it restores it (all 32 bytes).
    public func setSongMode(_ on: Bool) {
        if on {
            copyInto(&params, live)
        } else {
            paramsLive()
        }
        songMode = on
    }

    /// Msg 56 (0x1002884C → `sub_10019490`): the parameter block into the pattern-mode copy and
    /// the patterns; in pattern mode the block also goes live (bytes 29..31 included).
    public func data(_ payload: [UInt8], _ songMode: Bool) {
        // (into the arrays' own storage: the audio callback runs it)
        copyInto(&params, payload[0..<32])
        let n = Tr808Device.patternCount * Tr808Device.patternLen
        copyInto(&patterns, payload[32..<(32 + n)])
        if !songMode {
            paramsLive()
        }
    }

    /// Slot 11, 0x10029050: controllers 0..28 set the live byte (and a "changed" flag at
    /// `+0x18B0 + ctrl`, read only by the panel update 0x100291A0, not modelled).
    public func setParam(_ ctrl: UInt8, _ value: UInt8) {
        if Int(ctrl) <= Tr808Device.lastCtrl {
            live[Int(ctrl)] = value
        }
    }

    /// Msg 57 `{ctrl, v}` (0x100288C5, sender `sub_441C82`): controllers 0..28 as slot 11, 29
    /// nothing (0x10028ED4: the last-step byte stays), 30 the unused live byte 30 (`+0x18AE`,
    /// 0x10028ED6); then the changed flag `+0x18B0 + ctrl` is cleared (not modelled).
    /// The pattern array, for the panel's pattern messages. (`patterns_mut`)
    public func patternsMut(_ body: (inout [UInt8]) -> Void) -> Bool {
        body(&patterns)
        return true
    }

    public func paramMessage(_ ctrl: UInt8, _ value: UInt8) {
        if ctrl == 30 {
            live[30] = value
        } else {
            setParam(ctrl, value)
        }
    }

    /// Slot 7 (0x10026C40, the 303's): controllers 0 and 1 of the track are quantised to a bar.
    public func quantise(_ track: inout TrackMut) {
        track.setQuant(UInt8(Tr808Device.ctrlEnabled), 32)
        track.setQuant(UInt8(Tr808Device.ctrlPattern), 32)
    }

    /// Slot 8 (0x10029DA0): an event at `tick` of every controller 0..28 with the pattern-mode
    /// copy's value is inserted (`sub_1001F900`).
    public func insertPattern(_ track: inout TrackMut, _ tick: Int32) {
        for c in 0...Tr808Device.lastCtrl {
            track.insert(tick, UInt8(c), params[c])
        }
    }

    // ChannelDevice

    public var playingPattern: UInt8? { curPattern }

    /// `sub_10028290`: slot 6 (`[eax+18h]`), then the table `+0x18D8`. The old table and the samples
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
            // the next step triggers, on time
            live[Tr808Device.lastStep] = UInt8((v / 48) & 0xFF)
            lastPos = v
            wrapped = false
        } else {
            wrapped = true
            if c.playing {
                // a length of 0 changes nothing (the original's step faults before any store; the
                // gate is not in the original)
                try? step(c.now, c.shuffled, c.tempo)
            }
        }
    }

    /// Slot 14 ends with an unconditional `call sub_1001E4D0` at 0x10028273 from `esp0 - 0x18`
    /// (four register pushes, `push esi` 0x100280B8, `push edi` 0x10028265), whose return address
    /// 0x10028278 stays at `esp0 - 0x1C` (the write was observed, task-069). The value holds at
    /// the DLL's preferred base 0x10000000 (it moves with the load address), which the corpus and
    /// rbhost assume.
    public var stackWord: Int32? { 0x1002_8278 }

    /// Slot 14, 0x100280B0: the bus is zeroed, then the voices add in this order: BD A, BD B, SD,
    /// LT, MT, HT, RS/CL, CP/MA, CB, OH, CH, CY (every per-instrument output is null in the
    /// export, so all go to bus 0). (`process`, with `voices`)
    public func process(_ bus: inout Block, _ ctx: BlockContext) {
        typealias D = Tr808Device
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
            simple[D.simpleCB].process(out)
            simple[D.simpleOH].process(out)
            simple[D.simpleCH].process(out)
            filter[D.filterCY].process(out)
        }
    }
}
