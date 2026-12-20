// The TB-303 (`CTB303Device`, vtable 0x10033FD4, 0xD04 bytes, ctor `sub_10023920`;
// Docs/initial_investigation.md section 6). Follows crates/orb-engine/src/tb303.rs.
//
// The device keeps the DLL's fields; each field's doc names its offset. The step function
// (slot 1, 0x100253A0) plays the current pattern on the sequencer's ticks: note-on 0x10023CD4,
// note-off 0x10023C74. The audio (slot 14, 0x10023F10) runs one of two sound engines, chosen by
// the song's sound-model byte (`song+0x16D`, tested at 0x10023F2D):
// - zero, "ReBirth 2.0 sound": `sub_100248C4`, control values once per 64-sample block, the filter
//   coefficients interpolated between two resonance rows (`sub_10023800`) and ramped every 2
//   samples;
// - non-zero, "Vintage": the code inline in 0x10023F10, control values every 4 samples from one
//   resonance row.
//
// Both feed the same per-sample voice: the oscillator, a one-pole pre-filter, the 2-pole
// resonant low-pass and a DC blocker. The sample loops keep every state in x87 registers or
// qword locals and store an f32 only at the block end; the output samples and the accent
// envelope (`+0xCBC`) are the only f32 stores inside the loops.
//
// Swift: the device is `Tb303Device` (the song model already has `Tb303`); the constants are in
// the namespace `K`, so that they do not meet the frame's of the same name.

/// The parameter block (`+0x30` pattern-mode copy, `+0xC7C` live): controllers 0..8, then the
/// step function's last step at byte 9 and two unused bytes. 12 bytes. (`Params`)
public typealias Tb303Params = [UInt8]

fileprivate enum K {
    // Note mode (not in the original; task-200, Docs/midi.md section 5.3).
    /// The range of `tuneTab + semitones` whose pitch-table index (`64*x + 3072`, 0..6080) is in
    /// the 6144-entry table: the original checks no bound, so a note outside it is not played.
    static let semisMin: Int32 = -48
    static let semisMax: Int32 = 47
    /// The held notes kept; a note beyond them forgets the oldest. (`HELD`)
    static let held = 16

    // Note-on (0x10023CD4).
    /// `dbl_10153B28`: 1/12700.
    static let accResoScale = Double(bitPattern: 0x3F14_A429_9AE3_DC33)
    /// `dbl_10153B30`.
    static let accResoBase = Double(bitPattern: 0x3FEF_AE14_7AE1_47AE)  // 0.99
    /// `dbl_10153B38`.
    static let accResoMul = Double(bitPattern: 0x3FEF_F7CE_D916_872B)  // 0.999
    /// `dbl_10153B40`: 3/127.
    static let accAmountScale = Double(bitPattern: 0x3F98_3060_C183_060C)
    /// `dbl_10153B48`.
    static let decayOne: Double = 1.0
    /// `dbl_10153B50`.
    static let decaySpan = Double(bitPattern: 0x3F33_A92A_3055_3261)  // 0.0003
    /// `dbl_10153B58`.
    static let decayBase = Double(bitPattern: 0x3FEF_FFEB_074A_771D)  // 0.99999
    /// `flt_10153B74`: f32 1/127.
    static let decayScale = Float(bitPattern: 0x3C01_0204)
    /// The accented envelope decay (`mov eax, 3F7FEBAFh` at 0x10023DB0).
    static let accDecay = Float(bitPattern: 0x3F7F_EBAF)  // 0.99969

    // The amp's input and feedback constants (immediates).
    /// Note-on, 2.0 sound (0x10023E3D: `esi` = 1.0, `edi` = 0).
    static let ampOn20: (Float, Float) = (1.0, 0.0)
    /// Note-on and note-off, Vintage (0x10023E25, 0x10023C9B): 0.1 and 0.9.
    static let ampVintage: (Float, Float) = (Float(bitPattern: 0x3DCC_CCCD), Float(bitPattern: 0x3F66_6666))
    /// Note-off, 2.0 sound (0x10023CB3): 0.063 and 0.937.
    static let ampOff20: (Float, Float) = (Float(bitPattern: 0x3D81_0625), Float(bitPattern: 0x3F6F_DF3B))

    // The audio. The Vintage engine's constants are at 0x10153B78..0x10153BDC, the 2.0 engine's
    // at 0x10153BE0..0x10153C50; the values are the same except the resonance scale.
    /// `dbl_10153B78` / `dbl_10153BE0`.
    static let one: Double = 1.0
    /// `dbl_10153B80` / `dbl_10153BE8`.
    static let cutScale = Double(bitPattern: 0x3F62_B4C5_B45E_7F8E)  // 0.0022834645669291337
    /// `dbl_10153B88` / `dbl_10153BF0`.
    static let cutBase = Double(bitPattern: 0x3FDD_70A3_D70A_3D71)  // 0.46
    /// `dbl_10153B90` / `dbl_10153BF8`.
    static let emScale = Double(bitPattern: 0x3F68_82F1_67EE_957D)  // 0.0029921259842519685
    /// `dbl_10153B98` / `dbl_10153C00`.
    static let emBase = Double(bitPattern: 0x3FB4_7AE1_47AE_147B)  // 0.08
    /// `dbl_10153BA0` / `dbl_10153C10`.
    static let kaSlope = Double(bitPattern: 0x3FB1_1111_1111_1111)  // 1/15
    /// `dbl_10153BA8` / `dbl_10153C18`.
    static let kaBase = Double(bitPattern: 0x3FBA_06D3_A06D_3A07)  // 0.10166666666666667
    /// `dbl_10153BB0` / `dbl_10153C20`.
    static let envBias = Double(bitPattern: 0x3FD9_9999_9999_999A)  // 0.4
    /// `flt_10153BB8` / `flt_10153C30`: the denormal offset added to the envelope and the amp.
    static let offset = Float(bitPattern: 0x3586_37BD)
    /// `flt_10153BBC`: the Vintage resonance scale, f32 1/127.
    static let resoVintage = Float(bitPattern: 0x3C01_0204)
    /// `dbl_10153C08`: the 2.0 resonance scale, f64 1/127.
    static let reso20 = Double(bitPattern: 0x3F80_2040_8102_0408)
    /// `flt_10153C3C`: the 2.0 resonance row position scale (`7 * x * 127 < 7`).
    static let resoRow = Float(bitPattern: 0x3C00_FEB7)  // 0.0078732288
    /// `flt_10153A70`: rows per unit in `sub_10023800`.
    static let rows: Float = 7.0
    /// `flt_10153BC0`, `flt_10153BC4` (and `flt_10153C34`, `flt_10153C38`): the cutoff clamp.
    static let cMax: Float = 1.0
    static let cMin: Float = 0.0
    /// `flt_10153BC8`, `flt_10153A6C`: the cutoff index scale.
    static let cScale: Float = 1023.0
    /// `dbl_10153C28`: the 2.0 ramp step, 1/32.
    static let ramp = Double(bitPattern: 0x3FA0_0000_0000_0000)
    /// `flt_10153BC0`: the phase wraps above 1 ...
    static let phaseMax: Float = 1.0
    /// ... by `flt_10153BCC`.
    static let phaseWrap: Float = 2.0
    /// `flt_10153BD0`: the DC blocker's feedback.
    static let dc = Float(bitPattern: 0x3F7C_60E3)  // 0.985853374
    /// `flt_10153BD4`: the square wave's threshold, `flt_10153BD8`/`flt_10153BDC` its levels.
    static let sqThresh = Float(bitPattern: 0x3D3B_8000)  // 0.0457763671875
    static let sqHi = Float(bitPattern: 0x3F0C_A000)  // 0.54931640625
    static let sqLo = Float(bitPattern: 0xBF0C_A000)
}

/// An `fstp dword`: the Double value rounded to Float. (tb303.rs `st`)
@inline(__always)
fileprivate func st(_ x: Double) -> Float {
    Float(x)
}

/// `x^(2^n)` by repeated `fmul st, st`, from the stored f32 and stored back as f32.
/// (`square_n`)
func squareN(_ x: Float, _ n: Int) -> Float {
    var v = Double(x)
    for _ in 0..<n {
        v = v * v
    }
    return st(v)
}

/// The cutoff clamp of both engines: `> 1` gives 1 (0x10024152), then `< 0` gives 0
/// (0x10024173). (`clamp_c`)
@inline(__always)
fileprivate func clampC(_ c: Double) -> Double {
    let c = c > Double(K.cMax) ? Double(K.cMax) : c
    return c < Double(K.cMin) ? Double(K.cMin) : c
}

/// The filter coefficients of one sample pair: `c0`, `c1` the 2-pole feedback, `g` the input gain
/// (`c2` times the accent and amp gain), `c3` the pre-filter's feedback. (`Coefs`)
struct Coefs: Equatable {
    var c0: Double
    var c1: Double
    var g: Double
    var c3: Double
}

/// The per-sample state the loops keep in registers. (`Voice`)
struct Voice: Equatable {
    var ph: Double
    var s: Double
    var y1: Double
    var y2: Double
    var o: Double

    /// One sample (0x100241A5..0x1002429A for the Vintage saw; the same expression in every
    /// loop): the phase step and wrap, the oscillator, `s = c3*s + x`,
    /// `y = (s*g + y1*c0) - y2*c1`, `o = (y - y1) + o*DC`; the output is `f32(o)`.
    @inline(__always)
    mutating func sample(_ inc: Double, _ square: Bool, _ k: Coefs) -> Float {
        var ph = self.ph + inc
        if ph > Double(K.phaseMax) {
            ph -= Double(K.phaseWrap)
        }
        self.ph = ph
        let x: Double
        if !square {
            x = ph
        } else if ph <= Double(K.sqThresh) {
            x = Double(K.sqLo)
        } else {
            x = Double(K.sqHi)
        }
        s = s * k.c3 + x
        let y = (s * k.g + y1 * k.c0) - y2 * k.c1
        o = (y - y1) + o * Double(K.dc)
        y2 = y1
        y1 = y
        return st(o)
    }
}

/// A TB-303. (tb303.rs `Tb303`)
public final class Tb303Device: ChannelDevice {
    /// Live/param byte indices. (`ENABLED` .. `WAVEFORM`)
    public static let ctrlEnabled = 0
    public static let ctrlPattern = 1
    public static let ctrlTune = 2
    public static let ctrlCutoff = 3
    public static let ctrlResonance = 4
    public static let ctrlEnvmod = 5
    public static let ctrlDecay = 6
    public static let ctrlAccent = 7
    public static let ctrlWaveform = 8
    /// Byte 9 of the live block (`+0xC85`): the last step the step function played.
    /// (`LAST_STEP`)
    static let lastStep = 9
    /// One pattern: shuffle flag, length, 16 steps of `{note, slide, accent, up, down, rest}`.
    /// (`PATTERN_LEN`)
    public static let patternLen = 98
    /// (`PATTERNS`)
    public static let patternCount = 32

    /// The parameter block of `sub_10018C20` (ctor, both copies): enabled, pattern 0, tune 64,
    /// cutoff 20, resonance 90, envmod 20, decay 100, accent 64, saw. (`DEFAULT_PARAMS`)
    public static let defaultParams: Tb303Params = [1, 0, 0x40, 0x14, 0x5A, 0x14, 0x64, 0x40, 0, 0, 0, 0]

    /// The tune table `word_10033F90` (i16[32]), indexed by `tune >> 2`, in semitones, followed by
    /// the 32 i16 the note-on reads for a Tune byte of 128..255 (`sar edx, 2` at 0x10023E90, then
    /// `movsx edx, word_10033F90[edx*2]` at 0x10023EA1, no bound; task-335,
    /// Docs/original_bugs.md OB-28): the file's bytes at 0x10033FD0..0x10034010, sixteen addresses
    /// (the 303's vtable [G]), low half first, at the DLL's preferred base 0x10000000 [G: not
    /// rebased]. (`TUNE_TABLE`)
    static let tuneTable: [Int16] = [
        -12, -12, -11, -10, -9, -8, -7, -6, -5, -4, -3, -2, -1, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 6,
        7, 8, 9, 10, 11, 12, 12,
        0x4070, 0x1003, 0x3470, 0x1002, 0x53A0, 0x1002, 0x55E0, 0x1002, 0x55B0, 0x1002, 0x06C0,
        0x1001, 0x6CC0, 0x1002, 0x5630, 0x1002, 0x6C40, 0x1002, 0x5650, 0x1002, 0x6B60, 0x1002,
        0x56E0, 0x1002, 0x6180, 0x1002, 0x61F0, 0x1002, 0x6700, 0x1002, 0x3F10, 0x1002,
    ]

    // Note mode (not in the original; task-200, Docs/midi.md section 5.3).
    /// The MIDI note of ReBirth's C (pattern note 0) at the Tune knob's center. (`MIDI_C`)
    public static let midiC: Int32 = 36
    /// The velocity from which a note is accented. (`ACCENT_VELOCITY`)
    public static let accentVelocity: UInt8 = 100

    /// `+4` (CDevice): the tick of the bar the pattern started at (song mode).
    public var patStart: Int32 = 0
    /// `+0x30`: the pattern-mode parameter copy.
    public var params: Tb303Params = Tb303Device.defaultParams
    /// `+0x3C`: the 32 patterns, 98 bytes each, as msg 39 sends them.
    public var patterns: [UInt8]
    /// `+0xC7C`: the live parameters.
    public var live: Tb303Params = Tb303Device.defaultParams
    /// `+0xC94`: the playing pattern.
    public var curPattern: UInt8 = 0
    /// `+0xC95`: the enable flag latched at the bar line.
    public var enabled: UInt8 = 1
    /// `+0xC96`: set by a pattern wrap and by play; forces the next step to trigger.
    public var wrapped = false
    /// `+0xC98`: the tick position (in the pattern) of the pending gate-off, -1 for none.
    public var gateOff: Int32 = -1
    /// `+0xC9C`: the pattern position of the last step call.
    public var lastPos: Int32 = 0
    /// `+0xCA0`: note-on without slide sets it; the 2.0 engine then starts the block's
    /// coefficients without a ramp and with `g = 0`.
    public var retrig = false
    /// `+0xCA1`: the slide flag of the last step; a sliding step skips the note-off.
    public var slide = false
    /// `+0xCA4`: the oscillator phase, -1..1.
    public var phase: Float = 0
    /// `+0xCA8`: the envelope (1 at note-on, decays by `envDecay`).
    public var env: Float = 0
    /// `+0xCAC`: the envelope decay per control step.
    public var envDecay: Float = 0
    /// `+0xCB0`: the target pitch, `+0xCB4` the gliding pitch (both 16 * table index).
    public var pitchTarget: UInt32 = 0
    public var pitch: UInt32 = 0
    /// `+0xCB8`: the accent amount, `+0xCBC` the accent envelope.
    public var accAmount: Float = 0
    public var accEnv: Float = 0
    /// `+0xCC0`, `+0xCC4`: the cutoff smoother's last two outputs.
    public var cs1: Float = 0.5
    public var cs2: Float = 0.5
    /// `+0xCC8`, `+0xCCC`: the amp's input and feedback; `+0xCD0` the gate (0 or 1);
    /// `+0xCD4` the amp.
    public var ampIn: Float = 0
    public var ampFb: Float = 0
    public var gateLevel: Float = 0
    public var amp: Float = 0
    /// `+0xCDC`, `+0xCE0`: the 2-pole's last two outputs; `+0xCE4` the pre-filter;
    /// `+0xCE8` the DC blocker.
    public var y1: Float = 0
    public var y2: Float = 0
    public var s: Float = 0
    public var o: Float = 0
    /// `+0xCEC`: the accent envelope's feedback.
    public var accCoef: Float = 0
    /// `+0xCF4`, `+0xCF8`, `+0xCFC`, `+0xD00`: the 2.0 engine's coefficients at the block end
    /// (`c0`, `c1`, `c2*G`, `c3`).
    public var coefs = SIMD4<Float>(0, 0, 0, 0)
    /// The song's global byte 0 (`sub_1001FCB0`), followed through slot 9.
    public var songMode = false
    /// The song's byte `+0x16D` (`sub_10013DA0()+0x15`), followed through msg 36.
    public var vintage = false
    /// Not in the original (task-200): note mode's held keys, oldest first, as (MIDI note,
    /// accent), one entry a key (task-258); the first `heldLen` are valid. Cleared by slots 3
    /// and 6 and `keyAllOff`.
    public var held = [(UInt8, Bool)](repeating: (0, false), count: K.held)
    public var heldLen: UInt8 = 0
    /// Not in the original (task-218): the plugin's pattern gate (`ChannelDevice.setGate`).
    public var patternGate = Gate()

    /// The ctor `sub_10023920`: the parameter defaults in both copies, every pattern 16 steps of
    /// rests (`sub_10018D20`, `sub_10018D30`), the state zero except `cs1 = cs2 = 0.5`, the
    /// enable flag 1, no gate-off pending. (`Tb303::new`)
    public init() {
        var p = [UInt8](repeating: 0, count: Tb303Device.patternCount * Tb303Device.patternLen)
        for k in 0..<Tb303Device.patternCount {
            let b = k * Tb303Device.patternLen
            p[b + 1] = 16
            for s in 0..<16 {
                p[b + 2 + 6 * s + 5] = 1
            }
        }
        patterns = p
    }

    /// A copy of `d`'s whole state. (the Rust `Clone`)
    public func copy() -> Tb303Device {
        let d = Tb303Device()
        d.patStart = patStart
        d.params = params
        d.patterns = patterns
        d.live = live
        d.curPattern = curPattern
        d.enabled = enabled
        d.wrapped = wrapped
        d.gateOff = gateOff
        d.lastPos = lastPos
        d.retrig = retrig
        d.slide = slide
        d.phase = phase
        d.env = env
        d.envDecay = envDecay
        d.pitchTarget = pitchTarget
        d.pitch = pitch
        d.accAmount = accAmount
        d.accEnv = accEnv
        d.cs1 = cs1
        d.cs2 = cs2
        d.ampIn = ampIn
        d.ampFb = ampFb
        d.gateLevel = gateLevel
        d.amp = amp
        d.y1 = y1
        d.y2 = y2
        d.s = s
        d.o = o
        d.accCoef = accCoef
        d.coefs = coefs
        d.songMode = songMode
        d.vintage = vintage
        d.held = held
        d.heldLen = heldLen
        d.patternGate = patternGate
        return d
    }

    /// The semitones of MIDI note `note` and whether the pitch-table index it gives at the
    /// current Tune is in the table. (`key_semis`)
    func keySemis(_ note: UInt8) -> Int32? {
        let semis = Int32(note) - Tb303Device.midiC
        let tune = Int32(Tb303Device.tuneTable[Int(live[Tb303Device.ctrlTune] >> 2)])
        return (K.semisMin...K.semisMax).contains(tune + semis) ? semis : nil
    }

    /// Note mode's note-on (task-200, Docs/midi.md section 5.3): the step note-on with the note's
    /// semitones, accent at velocity `accentVelocity` and up, no rest. With another note held,
    /// the slide flag is set first, as a sliding step before it would have it: no new attack, the
    /// pitch glides (a tie for the same pitch). A note outside the pitch table is ignored. A key
    /// is held once (task-258): a note-on of a key already held presses it again (its old entry
    /// goes, the new one is the newest), so one note-off releases it, and a key whose note-off
    /// was lost is let go at its next note-off. (`key_on`)
    public func keyOn(_ note: UInt8, _ velocity: UInt8) {
        guard let semis = keySemis(note) else { return }
        let accent = velocity >= Tb303Device.accentVelocity
        let legato = heldLen > 0
        let n = Int(heldLen)
        if let i = held[0..<n].firstIndex(where: { $0.0 == note }) {
            held.replaceSubrange(i..<(n - 1), with: held[(i + 1)..<n])
            heldLen -= 1
        }
        if Int(heldLen) == K.held {
            held.replaceSubrange(0..<(K.held - 1), with: held[1..<K.held])
            heldLen -= 1
        }
        held[Int(heldLen)] = (note, accent)
        heldLen += 1
        keyPlay(semis, accent, legato)
    }

    func keyPlay(_ semis: Int32, _ accent: Bool, _ legato: Bool) {
        slide = legato
        noteOnSemis(semis, 0, accent ? 1 : 0, 0)
    }

    /// Note mode's note-off: the held key `note` is let go (a key not held: nothing). The last
    /// key's release is the note-off (the gate lasts as long as the notes); the release of the
    /// sounding (newest) note slides back to the newest one still held (last-note priority),
    /// skipping one the Tune has since put outside the table. (`key_off`)
    public func keyOff(_ note: UInt8) {
        let n = Int(heldLen)
        guard let i = held[0..<n].firstIndex(where: { $0.0 == note }) else { return }
        held.replaceSubrange(i..<(n - 1), with: held[(i + 1)..<n])
        heldLen -= 1
        if i + 1 < n {
            return
        }
        while heldLen > 0 {
            let (m, accent) = held[Int(heldLen) - 1]
            if let semis = keySemis(m) {
                keyPlay(semis, accent, true)
                return
            }
            heldLen -= 1
        }
        // the slide flag is clear: every note-on here is a step without slide
        noteOff()
    }

    /// Not in the original (task-258): every held key is let go at once, the gate closing as at
    /// the last key's note-off (the plugin's all-notes-off and all-sound-off, the host's stop).
    /// Nothing when no key is held. (`key_all_off`)
    public func keyAllOff() {
        if heldLen == 0 {
            return
        }
        heldLen = 0
        slide = false
        noteOff()
    }

    /// Pattern `p`'s 98 bytes (test only in the Rust code).
    func pattern(_ p: UInt8) -> ArraySlice<UInt8> {
        let at = Int(p) * Tb303Device.patternLen
        return patterns[at..<(at + Tb303Device.patternLen)]
    }

    /// The header (shuffle flag, length) of pattern `p`, 0..255, read as the step function reads
    /// it (`objectByte`): a pattern number above 31 reads past the 32 patterns (OB-29).
    func header(_ p: UInt8) -> [UInt8] {
        let at = Int(p) * Tb303Device.patternLen
        return [objectByte(at), objectByte(at + 1)]
    }

    /// The byte at `off` from the patterns' start (`+0x3C`) as the step function reads it, with
    /// no bound (OB-27, task-337): the 32 patterns, then the live block (`+0xC7C`, laid out as
    /// `live`), then 0. Past the live block the original reads the panel's changed flags
    /// (`+0xC88`) and the object's run-time state, which orb does not hold (task-339, option A:
    /// a deviation [G]). (`object_byte`)
    /// Not in the original: the step's 6 bytes as `step` reads them, kept here so that the step
    /// allocates nothing in the audio callback.
    var stepRow = [UInt8](repeating: 0, count: 6)

    func objectByte(_ off: Int) -> UInt8 {
        if off < patterns.count {
            return patterns[off]
        }
        let i = off - patterns.count
        return i < live.count ? live[i] : 0
    }

    /// Note-off `sub_10023C74`: skipped while the last step slides; else the gate closes and the
    /// amp gets its release constants. (`note_off`)
    public func noteOff() {
        if slide {
            return
        }
        gateLevel = 0.0
        (ampIn, ampFb) = vintage ? K.ampVintage : K.ampOff20
    }

    /// Note-on 0x10023CD4 with the step's six bytes. A rest step still sets the coefficients, the
    /// pitch and the slide flag; only a played step opens the gate. (`note_on`)
    public func noteOn(_ step: [UInt8]) {
        let (note, slide, accent, up, down, rest) = (step[0], step[1], step[2], step[3], step[4], step[5])
        // 0x10023E61: (int16)(note + 12*up - 12*down)
        let semis = Int32(Int16(truncatingIfNeeded: Int32(note) + 12 * Int32(up) - 12 * Int32(down)))
        noteOnSemis(semis, slide, accent, rest)
    }

    /// The body of `noteOn` with the step's semitones (`note + 12*up - 12*down`, already cut to
    /// i16) in place of its note bytes. (`note_on_semis`)
    func noteOnSemis(_ semis: Int32, _ slide: UInt8, _ accent: UInt8, _ rest: UInt8) {
        let n = vintage ? 2 : 6
        // 0x10023CF2: fild reso; fmul 1/12700; fadd 0.99; fmul 0.999; fstp
        let c = st((Double(live[Tb303Device.ctrlResonance]) * K.accResoScale + K.accResoBase) * K.accResoMul)
        accCoef = squareN(c, n)
        if accent == 0 {
            accAmount = 0.0
            // 0x10023D72: 0.99999 - (1 - decay*f32(1/127))^2 * 0.0003
            let d = K.decayOne - Double(live[Tb303Device.ctrlDecay]) * Double(K.decayScale)
            envDecay = st(K.decayBase - d * d * K.decaySpan)
        } else {
            envDecay = K.accDecay
            accAmount = st(Double(live[Tb303Device.ctrlAccent]) * K.accAmountScale)
        }
        envDecay = squareN(envDecay, n)
        if rest == 0 {
            gateLevel = 1.0
            (ampIn, ampFb) = vintage ? K.ampVintage : K.ampOn20
            if !self.slide {
                env = 1.0
                retrig = true
            }
        }
        // 0x10023E61: ((tune + (int16)(note + 12*up - 12*down)) * 64 + 3072) * 16
        let tune = Int32(Tb303Device.tuneTable[Int(live[Tb303Device.ctrlTune] >> 2)])
        pitchTarget = UInt32(bitPattern: ((tune &<< 6) &+ (semis &<< 6) &+ 0xC00) &<< 4)
        if !self.slide {
            pitch = pitchTarget
        }
        // 0x10023ED5: dword_10124708 counts note-ons; nothing reads it
        self.slide = slide != 0
    }

    /// The live block from the pattern-mode copy (0x10025CD4, 0x10026B86). (`params_live`)
    func paramsLive() {
        copyInto(&live, params)
    }

    /// `patStart = 768 * (now / 768)` (0x100255EE, 0x100255BE). (`bar_of`)
    static func barOf(_ now: Int32) -> Int32 {
        768 * (now / 768)
    }

    /// The glide `(11*pitch + target) / 12` in u32 (0x10023F9F, 0x100248EB) and the phase
    /// increment `PITCH[pitch >> 4]` (`shr eax, 4` at 0x10024014 and 0x10024983), read past the
    /// table as the original reads it (`Tables.tb303Inc`). (`glide`)
    func glide(_ t: Tables) -> Double {
        pitch = (pitch &* 11 &+ pitchTarget) / 12
        return Double(t.tb303Inc(pitch >> 4))
    }

    /// The cutoff smoother (0x10023F73..0x10023FEC; 0x100248E7..0x1002495F):
    /// `cs = (A*cs1 + cut*g) - b2*cs2`, `cs1` stored as f32 and the old `cs1` moved to `cs2`.
    /// (`smooth_cutoff`)
    func smoothCutoff(_ t: Tables) -> Double {
        let k = t.tb303Smoother
        let cut = Double(live[Tb303Device.ctrlCutoff]) * K.cutScale + K.cutBase
        let cs = (Double(k.a) * Double(cs1) + cut * Double(k.g)) - Double(k.b2) * Double(cs2)
        cs2 = cs1
        cs1 = st(cs)
        return cs
    }

    func voice() -> Voice {
        Voice(ph: Double(phase), s: Double(s), y1: Double(y1), y2: Double(y2), o: Double(o))
    }

    func storeVoice(_ v: Voice) {
        phase = st(v.ph)
        s = st(v.s)
        y1 = st(v.y1)
        y2 = st(v.y2)
        o = st(v.o)
    }

    /// `sub_10023800`: the coefficients at cutoff `c` (an f32), between the resonance rows
    /// `l = trunc(rf*7)` and `l + 1`, each `f32(lo + (hi - lo)*frac)`. (`interpolate`)
    static func interpolate(_ t: Tables, _ c: Float, _ rf: Double) -> SIMD4<Float> {
        let idx = Int(Int32(truncatingIfNeeded: asI64(Double(c) * Double(K.cScale))))
        let r7 = rf * Double(K.rows)
        let l = Int(UInt16(truncatingIfNeeded: asI64(r7)))
        let frac = r7 - Double(l)
        let lo = t.tb303Filter[l][idx]
        let hi = t.tb303Filter[l + 1][idx]
        var out = SIMD4<Float>(0, 0, 0, 0)
        for k in 0..<4 {
            let d = Double(hi[k]) - Double(lo[k])
            out[k] = st(Double(lo[k]) + d * frac)
        }
        return out
    }

    /// The 2.0 sound, `sub_100248C4`. (`process_20`)
    func process20(_ bus: inout Block, _ t: Tables) {
        let cs = smoothCutoff(t)
        let inc = glide(t)
        // 0x1002494C: amp = (amp + 1e-6)*fb + gate*in, once per block
        let amp0 = Double(amp) + Double(K.offset)
        amp = st(amp0)
        let ampV = amp0 * Double(ampFb) + Double(gateLevel) * Double(ampIn)
        let e0 = Double(K.offset) + Double(env)
        env = st(e0)
        // 0x100249BB: acc = coef*acc + E*((1 - coef)*amount)
        let accCoefD = Double(accCoef)
        let acc = accCoefD * Double(accEnv) + e0 * ((K.one - accCoefD) * Double(accAmount))
        accEnv = st(acc)
        let g = ampV * (acc + K.one)
        let em = Double(live[Tb303Device.ctrlEnvmod]) * K.emScale + K.emBase
        let r = Double(live[Tb303Device.ctrlResonance]) * K.reso20
        let ka = K.kaBase - r * K.kaSlope
        let acc32 = Double(accEnv)
        // the rows `trunc(rf*7)` and the next of `sub_10023800` (0x10023892..0x100238A0, no
        // bound): a resonance byte above 127 is clamped to 127 (OB-29, task-340 A)
        let rf = Double(min(live[Tb303Device.ctrlResonance], 127)) * Double(K.resoRow)
        if retrig {
            // 0x10024ABC: the coefficients at the unchanged envelope, c2*G starting at 0
            let c = clampC(ka * acc32 + ((e0 - K.envBias) * em + cs))
            let k = Tb303Device.interpolate(t, st(c), rf)
            coefs = SIMD4<Float>(k[0], k[1], 0.0, k[3])
            retrig = false
        }
        // 0x10024B65: the targets at the decayed envelope
        let e1 = e0 * Double(envDecay)
        let c = clampC(ka * acc32 + ((e1 - K.envBias) * em + cs))
        let n = Tb303Device.interpolate(t, st(c), rf)
        let (k0, k1, k2, k3) = (Double(coefs[0]), Double(coefs[1]), Double(coefs[2]), Double(coefs[3]))
        // 0x10024BE8: the ramp steps, (target - start) * 1/32
        let d2 = (Double(n[2]) * g - k2) * K.ramp
        let d0 = (Double(n[0]) - k0) * K.ramp
        let d1 = (Double(n[1]) - k1) * K.ramp
        let d3 = (Double(n[3]) - k3) * K.ramp
        var k = Coefs(c0: k0, c1: k1, g: k2, c3: k3)
        let square = live[Tb303Device.ctrlWaveform] != 0
        var v = voice()
        var i = 0
        while i < blockLen {
            bus[i] = v.sample(inc, square, k)
            bus[i + 1] = v.sample(inc, square, k)
            k.c0 += d0
            k.c1 += d1
            k.g += d2
            k.c3 += d3
            i += 2
        }
        coefs = SIMD4<Float>(st(k.c0), st(k.c1), st(k.g), st(k.c3))
        storeVoice(v)
        env = st(e1)
        amp = st(ampV)
    }

    /// The Vintage sound, inline in 0x10023F10 (0x10023F38..0x10024897). (`process_vintage`)
    func processVintage(_ bus: inout Block, _ t: Tables) {
        let r = Double(live[Tb303Device.ctrlResonance]) * Double(K.resoVintage)
        let cs = smoothCutoff(t)
        let inc = glide(t)
        // 0x10023FDA, 0x10024002: the amp and the envelope get the offset, are stored, and the
        // loop runs on the unrounded sums
        var ampV = Double(amp) + Double(K.offset)
        amp = st(ampV)
        var e = Double(K.offset) + Double(env)
        env = st(e)
        let ka = K.kaBase - r * K.kaSlope
        let em = Double(live[Tb303Device.ctrlEnvmod]) * K.emScale + K.emBase
        let accIn = (K.one - Double(accCoef)) * Double(accAmount)
        let accCoefD = Double(accCoef)
        let decay = Double(envDecay)
        // 0x1002401B `shr esi, 4`, no bound: a byte above 127 is clamped to 127 (OB-29)
        let row = t.tb303Filter[Int(min(live[Tb303Device.ctrlResonance], 127) >> 4)]
        let square = live[Tb303Device.ctrlWaveform] != 0
        var v = voice()
        var i = 0
        while i < blockLen {
            // 0x100240DD
            let e1 = e * decay
            let acc = accCoefD * Double(accEnv) + e * accIn
            accEnv = st(acc)
            ampV = ampV * Double(ampFb) + Double(gateLevel) * Double(ampIn)
            let c = clampC(((e1 - K.envBias) * em + cs) + acc * ka)
            let g = (acc + K.one) * ampV
            e = e1
            let f = row[Int(Int32(truncatingIfNeeded: asI64(c * Double(K.cScale))))]
            let k = Coefs(c0: Double(f[0]), c1: Double(f[1]), g: g * Double(f[2]), c3: Double(f[3]))
            for j in i..<(i + 4) {
                bus[j] = v.sample(inc, square, k)
            }
            i += 4
        }
        // 0x10024841
        storeVoice(v)
        env = st(e)
        amp = st(ampV)
    }

    // SongDevice

    public var patternParams: [UInt8] { params }

    /// Slot 1, 0x100253A0.
    public func step(_ tick: Int32, _ shuffled: Int32, _ tempo: Int32) throws(ZeroLength) {
        if patternGate.closed {
            // not in the original (task-218): a closed gate does not step
            return
        }
        var pat = curPattern
        // the header of a pattern 0..255 (the byte at `curPattern`, unbounded)
        let head = Int(pat) * Tb303Device.patternLen
        let (shuffle, len) = (objectByte(head), objectByte(head + 1))
        let t = shuffle != 0 ? shuffled : tick
        let base = songMode ? patStart : 0
        let period = 48 * UInt32(len)
        if period == 0 {
            // 0x10025423: `div` by zero, a divide error before anything is stored (OB-27)
            throw ZeroLength(pattern: pat)
        }
        // 0x10025423: unsigned (t - base) % (48*len)
        let v = Int32(bitPattern: UInt32(bitPattern: t &- base) % period)
        if lastPos &- v > 24 {
            if gateOff >= 0 {
                noteOff()
                gateOff = -1
            }
            wrapped = true
        }
        lastPos = v
        let step = (v / 48) & 0xFFFF
        if gateOff >= 0 {
            // 0x1002547E
            if enabled == 0 {
                slide = false
            }
            if v >= gateOff {
                noteOff()
                gateOff = -1
            }
            return
        }
        if step == Int32(live[Tb303Device.lastStep]) && !wrapped {
            return
        }
        // 0x100254D3
        gateOff = v + 24
        wrapped = false
        let q = tick / 48
        let s16 = q < 0 ? 0 &- ((0 &- q) & 15) : q & 15
        if s16 == 0 {
            // the bar line: the pending pattern (an open gate's, task-218) and the enable flag
            let p = patternGate.latch(live[Tb303Device.ctrlPattern])
            if p != curPattern {
                patStart = 768 * (tick / 768)
                curPattern = p
                pat = p
            }
            enabled = live[Tb303Device.ctrlEnabled]
        }
        if enabled != 0 {
            // 0x1002557D: pattern + 2 + 6*step, unbounded: a step past the 16th (a length of
            // 17..255) reads the bytes after the pattern (OB-27)
            let at = Int(pat) * Tb303Device.patternLen + 2 + 6 * Int(step)
            for k in 0..<6 {
                stepRow[k] = objectByte(at + k)
            }
            noteOn(stepRow)
        } else {
            noteOff()
        }
        live[Tb303Device.lastStep] = UInt8(truncatingIfNeeded: step)
    }

    /// Slot 2, 0x100255E0: the argument is not read; the bar of the song's position, the pending
    /// pattern and the enable flag.
    public func relocate(_ tick: Int32, _ now: Int32) {
        patStart = Tb303Device.barOf(now)
        // an open gate's pattern instead of the controller's (task-218)
        let p = patternGate.latch(live[Tb303Device.ctrlPattern])
        if p != curPattern {
            curPattern = p
        }
        enabled = live[Tb303Device.ctrlEnabled]
    }

    /// Slot 3, 0x100255B0. (Note mode's held notes are forgotten: the pattern plays.)
    public func start(_ now: Int32) {
        wrapped = true
        patStart = Tb303Device.barOf(now)
        heldLen = 0
    }

    /// Slot 4, 0x100106C0: slot 6.
    public func stop() {
        silence()
    }

    /// Slot 5, 0x10026CC0, then slot 6. The cutoff smoother restarts at 0.5; the 2.0
    /// coefficients, the retrigger flag, the patterns and the pattern position are kept.
    public func reset() {
        wrapped = false
        slide = false
        pitchTarget = 0
        pitch = 0
        lastPos = 0
        accCoef = 0.0
        o = 0.0
        s = 0.0
        y2 = 0.0
        y1 = 0.0
        amp = 0.0
        gateLevel = 0.0
        ampFb = 0.0
        ampIn = 0.0
        accEnv = 0.0
        accAmount = 0.0
        envDecay = 0.0
        env = 0.0
        phase = 0.0
        cs2 = 0.5
        cs1 = 0.5
        gateOff = -1
        silence()
    }

    /// Slot 6, 0x10025630: the slide flag cleared, then note-off. (Note mode's held notes are
    /// forgotten.)
    public func silence() {
        slide = false
        noteOff()
        heldLen = 0
    }

    /// Slot 9, 0x10026B60: entering song mode saves the live block into the pattern-mode copy,
    /// leaving it restores it.
    public func setSongMode(_ on: Bool) {
        if on {
            copyInto(&params, live)
        } else {
            paramsLive()
        }
        songMode = on
    }

    /// Msg 39 (0x10025CB0 → `sub_10018EF0`): the parameter block into the pattern-mode copy and
    /// the patterns; in pattern mode the block also goes live (bytes 9..11 included).
    public func data(_ payload: [UInt8], _ songMode: Bool) {
        // (into the arrays' own storage: the audio callback runs it)
        copyInto(&params, payload[0..<12])
        let n = Tb303Device.patternCount * Tb303Device.patternLen
        copyInto(&patterns, payload[12..<(12 + n)])
        if !songMode {
            paramsLive()
        }
    }

    /// Slot 11, 0x10026180: controllers 0..8 set the live byte. (The "changed" flags at
    /// `+0xC88 + ctrl`, read only by the panel update 0x10026700, are not modelled; the load
    /// accepts no other controller on a 303 track.)
    public func setParam(_ ctrl: UInt8, _ value: UInt8) {
        if Int(ctrl) <= Tb303Device.ctrlWaveform {
            live[Int(ctrl)] = value
        }
    }

    /// Msg 40 `{ctrl, v}` (0x10025CFC, sender `sub_43EC83`): controllers 0..8 as slot 11
    /// (0x10025D33..0x10025ECD), 9 nothing (0x10025EFB: the last-step byte stays), 10 the unused
    /// live byte 10 (`+0xC86`, 0x10025EFD); then the changed flag `+0xC88 + ctrl` is cleared
    /// (not modelled).
    /// The pattern array, for the panel's pattern messages. (`patterns_mut`)
    public func patternsMut(_ body: (inout [UInt8]) -> Void) -> Bool {
        body(&patterns)
        return true
    }

    public func paramMessage(_ ctrl: UInt8, _ value: UInt8) {
        if ctrl == 10 {
            live[10] = value
        } else {
            setParam(ctrl, value)
        }
    }

    public func setSoundModel(_ vintage: Bool) {
        self.vintage = vintage
    }

    /// Slot 7 (0x10026C40): controllers 0 and 1 of the track are quantised to 32 * 24 ticks (a
    /// bar, `sub_10021560` → `sub_10014600`).
    public func quantise(_ track: inout TrackMut) {
        track.setQuant(UInt8(Tb303Device.ctrlEnabled), 32)
        track.setQuant(UInt8(Tb303Device.ctrlPattern), 32)
    }

    /// Slot 8 (0x10025650): an event at `tick` of every controller 0..8 with the pattern copy's
    /// value (`+0x30`, packed by `sub_10018C60` at 0x10025669) is inserted (`sub_1001F900` →
    /// `sub_10014750`).
    public func insertPattern(_ track: inout TrackMut, _ tick: Int32) {
        for c in 0...Tb303Device.ctrlWaveform {
            track.insert(tick, UInt8(c), params[c])
        }
    }

    // ChannelDevice

    public var playingPattern: UInt8? { curPattern }

    public func liveNoteOn(_ note: UInt8, _ velocity: UInt8) {
        keyOn(note, velocity)
    }

    public func liveNoteOff(_ note: UInt8) {
        keyOff(note)
    }

    public func liveNotesOff() {
        keyAllOff()
    }

    public var gate: Gate { patternGate }

    public func setGate(_ g: Gate, _ c: GateClock) {
        let old = patternGate
        patternGate = g
        if !g.starts(old) {
            // a close: the fade-out and slot 6 are `Frame.block`'s
            return
        }
        // slot 2 with the gate's pattern; the pending note-off first, as a pattern wrap in slot 1
        // does
        relocate(c.now, c.now)
        if gateOff >= 0 {
            noteOff()
            gateOff = -1
        }
        let base = songMode ? patStart : 0
        if let v = gateArm(header(curPattern)[...], base, c) {
            // the next step triggers, on time
            live[Tb303Device.lastStep] = UInt8((v / 48) & 0xFF)
            lastPos = v
            wrapped = false
        } else {
            wrapped = true
            if c.playing {
                // a length of 0 changes nothing (the original's step faults before any store; the
                // gate is not in the original)
                try? step(c.now, c.shuffled, c.tempo)
                // a step entered late: its note ends by the step's end at the latest, so the next
                // step triggers on time
                if gateOff >= 0 {
                    gateOff = min(gateOff, lastPos / 48 * 48 + 47)
                }
            }
        }
    }

    /// Slot 14, 0x10023F10.
    public func process(_ bus: inout Block, _ ctx: BlockContext) {
        if vintage {
            processVintage(&bus, ctx.tables)
        } else {
            process20(&bus, ctx.tables)
        }
    }
}
