// The PCF, an insert effect (`CPCFInsert`, vtable 0x10033AD4, ctor 0x10016490;
// Docs/initial_investigation.md section 8.2). Follows crates/orb-engine/src/pcf.rs.
//
// A filter whose cutoff follows an envelope triggered by one of 55 static step patterns. Every
// block (0x100166D0) the pattern step is computed from the song's tick, a new step with a non-zero
// velocity triggers the envelope, a 2-pole smoother moves the cutoff base towards
// `4 * frequency`, and 16 groups of 4 samples run the envelope and a low-pass or band-pass 2-pole
// filter whose coefficients come from the tables at 0x1010C270 (LP) and 0x10100270 (BP). The
// filter state, the envelope and the trigger level stay in x87 registers for the whole block;
// they are stored as f32 at the block end.
//
// The wave byte indexes the pattern data unchecked: a wave above 54 reads the bytes after the 55
// patterns (`pcfData`). For 73 of the waves 55..127 the resolution is not 8, 16 or 32, which
// leaves the step quotient at a stale stack slot (`PcfDevice.quotient`). For 17 of them (55, 111
// and 113..127) the pattern length is 0 and the step divides by zero. That exception aborts the
// whole render call (`InsertEffect.faulted`, `Fault`); it is why the PCF with wave 127 silences
// the song (task-039).
//
// The slots: 4 (stop, 0x100106C0) and 5 (reset, 0x1000F4F0) call slot 6, a no-op (0x10012C00); 7
// is a no-op (0x1000F4E0); 8 (0x10017200) inserts the pattern copy's controllers 0..6; 9
// (0x10017290) the song-mode switch; 10 (0x10016C50) the messages; 11 (0x10016EF0) set-param; 15
// (0x100166D0) the block; 16 (0x10016C30) the mixer update's meter check.
//
// Swift: the device is `PcfDevice` (the song model already has `Pcf`); the module's free
// functions and its types `Envelope` and `Filter` are its static and nested members, `pattern`
// as `wavePattern` (the device's pattern copy is `pattern`); its `step` field is `curStep`
// (`SongDevice.step` is the step slot); the constants are in the namespace `KPcf`.

/// The constants of the block and the update, decoded from their bytes.
enum KPcf {
    /// The offsets in `pcfData` (at 0x10033310) of the lengths, the resolutions and the steps.
    /// (`LENGTHS`, `RESOLUTIONS`, `STEPS`)
    static let lengths = 0
    static let resolutions = 0x1003_3380 - 0x1003_3310
    static let steps = 0x1003_33F0 - 0x1003_3310
    /// `dbl_10152288`: 1.0, the attack's complement `1 - r`.
    static let one: Double = 1.0
    /// `flt_10152294`: 0.0, the envelope's lower clamp and the instant attack's keep factor.
    static let zero: Float = 0.0
    /// `flt_10152298`, `flt_1015229C`: the cutoff target `freq * 512 * (1/128)`.
    static let freqScale: Float = 512.0
    static let freqScale2 = Float(bitPattern: 0x3C00_0000)  // 1/128
    /// `flt_101522A0`: the envelope's upper bound, 511.
    static let top = Float(bitPattern: 0x43FF_8000)
    /// `flt_101522A4`, `flt_101522A8`: the slow attack's keep and take factors.
    static let slowKeep = Float(bitPattern: 0x3F7E_B852)  // 0.995
    static let slowTake = Float(bitPattern: 0x3BA3_D700)  // 0.0049999952
    /// `flt_101522AC`: the instant attack's take factor.
    static let instantTake: Float = 1.0
    /// `flt_1015227C`: the meter's decay per update.
    static let meterDecay = Float(bitPattern: 0x3F6B_851F)  // 0.92
    /// `flt_10152280`: the meter byte scale.
    static let meterScale: Float = 127.0
}

/// An `fstp dword`. (pcf.rs `st`)
@inline(__always)
fileprivate func st(_ x: Double) -> Float {
    Float(x)
}

/// `|x|` as 0x1001671D takes it: the sign flipped (`fchs`) when the bits are above 0x80000000
/// unsigned, so -0.0 stays -0.0. (`fabs`)
fileprivate func fabsBits(_ x: Float) -> Float {
    x.bitPattern > 0x8000_0000 ? -x : x
}

/// A u16 of `pcfData` at byte offset `o`. (`data_u16`)
fileprivate func dataU16(_ o: Int) -> UInt16 {
    UInt16(pcfData[o]) | UInt16(pcfData[o + 1]) << 8
}

/// A wave byte clamped to 127. The exe's track load accepts only 0..127 for it
/// (Docs/song_load.md section 5) and the DLL does not check it: a wave of 128 or more would read
/// the pattern data from BSS (above 0x10034400, run-time tables), which the engine cannot
/// reproduce, so it clamps instead. Waves 55..127 read past the 55 patterns into the bytes that
/// follow them, which `pcfData` holds. (`clamp_wave`)
fileprivate func clampWave(_ x: UInt8) -> Int {
    Int(min(x, 127))
}

/// The PCF object. (pcf.rs `Pcf`)
public final class PcfDevice: InsertEffect {
    /// The controllers: enabled, frequency, resonance, amount, wave (the pattern), decay, mode
    /// (1 low-pass, anything else band-pass, `cmp dl, 1` at 0x10016921).
    /// (`ENABLED` .. `MODE`)
    public static let ctrlEnabled = 0
    public static let ctrlFrequency = 1
    public static let ctrlResonance = 2
    public static let ctrlAmount = 3
    public static let ctrlWave = 4
    public static let ctrlDecay = 5
    public static let ctrlMode = 6
    /// Byte 7 of the parameter block is the meter byte the update writes (0x1001667A,
    /// 0x100166BF). (`METER`)
    public static let ctrlMeter = 7
    /// `sub_10019C10`: the parameter block's ctor values, for the live and the pattern copy.
    /// (`DEFAULTS`)
    public static let defaults: [UInt8] = [1, 70, 64, 40, 24, 90, 1, 0]

    /// `+0x38`: the live parameters, which the audio reads.
    public var live: [UInt8] = fresh(PcfDevice.defaults)
    /// `+0x40`: the pattern-mode copy.
    public var pattern: [UInt8] = fresh(PcfDevice.defaults)
    /// `+0x30`: the call counter (word); the meter update runs when `counter & 15 == 0`.
    public var counter: UInt16 = 0
    /// `+0x34`: the counter at the last mixer update (slot 16).
    public var lastCounter: UInt16 = 0
    /// `+0x50`, `+0x54`: the low-pass state (`y1`, `y2`); zeroed by every band-pass block.
    public var lp = [Float](repeating: 0, count: 2)
    /// `+0x58`, `+0x5C`: the band-pass state; zeroed by every low-pass block.
    public var bp = [Float](repeating: 0, count: 2)
    /// `+0x68`: the trigger level E.
    public var trigger: Float = 0
    /// `+0x6C`: the cutoff base, the smoother's output.
    public var base: Float = 0
    /// `+0x70`: the envelope.
    public var env: Float = 0
    /// `+0x74`: the last step, -1 at the ctor (`sub_100178D0`). (`step`)
    public var curStep: Int32 = -1
    /// `+0x78`: the attack's keep factor `r` (0 instant, 0.995 slow).
    public var attack: Float = 0
    /// `+0x7C`: the decay per group, `pcfDecay[decay >> 3]`, set at every new step.
    public var decay: Float = 0
    /// `+0x80`, `+0x84`: the cutoff smoother's last two outputs.
    public var smooth = [Float](repeating: 0, count: 2)
    /// `+0x88`: the peak meter of the input (display only).
    public var peak: Float = 0
    /// The block's stack slot `var_1C` (`esp+0x48`, entry `esp - 0x1C`), which holds the step
    /// quotient when the resolution is 8, 16 or 32 and is left as it was otherwise. The 73 waves
    /// of 55..127 whose resolution is not 8, 16 or 32 reach it; 17 of them fault before they use
    /// it. What the original finds there is what the code before the PCF left at that stack
    /// address (`BlockContext.stackWord`, `Frame.stackWord`; the PCF's own quotient does not
    /// survive to the next block). On the 808 and 909 channels it is the return address of the
    /// audio slot's last call ([C] task-069: 0x1002B8B4 on the 909 in every block). The 303
    /// audio does not write there, so on the 303 channels it is the last of ([C] task-072, every
    /// PCF block of six rbhost sessions): the render call's lock (0), the mixer update's
    /// compressor id, the clock's tempo, an enabled compressor on channel 0 (its release factor
    /// 0x3F7F9724), or from the block before the 909's return address, a compressor on channel 3
    /// or the enabled delay's last output pointer. The addresses are the values at the
    /// preferred base 0x10000000, which the corpus and rbhost assume, as for `pcfData`. Where
    /// the original leaves a heap address (the delay after a partial block) the stack word is
    /// nil and the engine keeps the last quotient this PCF computed there (0 before the first),
    /// a stand-in.
    public var quotient: Int32 = 0
    /// Set by a block that divided by zero, read and cleared by `faulted`.
    var fault: Fault?

    /// The ctor's state (0x10016490: the parameter blocks at their defaults, `+0x50..+0x88` 0,
    /// then the last step -1 and the change flags `+0x48..+0x4F` 0). (`Pcf::new`)
    public init() {}

    /// The pattern length and resolution of `wave` (0x1001675F..0x10016774: u16 reads of
    /// `word_10033310[wave]` and `word_10033380[wave]`). (`pattern`)
    public static func wavePattern(_ wave: UInt8) -> (len: UInt16, res: UInt16) {
        let w = clampWave(wave)
        return (dataU16(KPcf.lengths + 2 * w), dataU16(KPcf.resolutions + 2 * w))
    }

    /// The step velocity of `wave` at `step` (`byte_100333F0[wave*32 + step]`, 0x10016854). The
    /// step is `q % len`, so non-negative for a non-negative tick; an index outside `pcfData` (a
    /// negative tick, which no song position gives) reads 0, no trigger. (`velocity`)
    public static func velocity(_ wave: UInt8, _ step: Int32) -> UInt8 {
        let i = Int64(KPcf.steps) + Int64(clampWave(wave)) * 32 + Int64(step)
        guard i >= 0 && i < Int64(pcfData.count) else {
            return 0
        }
        return pcfData[Int(i)]
    }

    /// The step quotient of 0x1001677B..0x100167AE: the tick divided (signed `idiv`) by the ticks
    /// per step of the resolution (24 for 32, 48 for 16, 96 for 8 steps per bar), nil for any
    /// other resolution, where the original leaves the stack slot (`var_1C`) as it was.
    /// (`quotient`)
    public static func quotient(_ tick: Int32, _ res: UInt16) -> Int32? {
        switch res {
        case 32: tick / 24
        case 16: tick / 48
        case 8: tick / 96
        default: nil
        }
    }

    /// One step of the cutoff smoother (0x100167B2..0x10016825): with
    /// `f = ((freq*512)*(1/128))*g`, `s = (A*y1 + f) - b2*y2`. (`smooth_cutoff`)
    public static func smoothCutoff(
        _ k: Smoother, _ freq: UInt8, _ y1: Float, _ y2: Float
    ) -> Double {
        let f = (Double(freq) * Double(KPcf.freqScale)) * Double(KPcf.freqScale2) * Double(k.g)
        return (Double(k.a) * Double(y1) + f) - Double(k.b2) * Double(y2)
    }

    /// The trigger level of a step with velocity `v` (0x10016887..0x100168CC):
    /// `(v*amount) >> 5`, limited so that it plus the cutoff base stays at most 511
    /// (`511 - base` when the sum is above it). (`trigger_level`)
    public static func triggerLevel(_ v: UInt8, _ amount: UInt8, _ base: Float) -> Double {
        let raw = Double((Int32(v) * Int32(amount)) >> 5)
        if raw + Double(base) > Double(KPcf.top) {
            return Double(KPcf.top) - Double(base)
        }
        return raw
    }

    /// The filter table index of an envelope value (0x10016968..0x100169C4): 0 below 0 (or a
    /// NaN), 511 above 511, else truncated. (`env_index`)
    public static func envIndex(_ env: Double) -> Int {
        let v: Double
        if env < Double(KPcf.zero) || env.isNaN {
            v = Double(KPcf.zero)
        } else if env > Double(KPcf.top) {
            v = Double(KPcf.top)
        } else {
            v = env
        }
        return Int(asI64(v))
    }

    /// The envelope's per-group state and factors in the block's registers. (`Envelope`)
    public struct Envelope: Equatable {
        /// The trigger level E, multiplied by the decay every group.
        public var e: Double
        /// The envelope.
        public var env: Double
        /// The keep and take factors of `env = env*keep + (E + base)*take`.
        public var keep: Double
        public var take: Double

        /// One group (0x1001694D..0x10016962): `E *= dec`, then
        /// `env = env*keep + (E + base)*take`; returns the new envelope. (`Envelope::step`)
        public mutating func step(_ dec: Float, _ base: Float) -> Double {
            e *= Double(dec)
            env = env * keep + (e + Double(base)) * take
            return env
        }
    }

    /// The filter's two last outputs (`y1` the latest). (`Filter`)
    public struct Filter: Equatable {
        public var y1: Double
        public var y2: Double

        /// One sample: `y = (x*c2 + c0*y1) - c1*y2` (0x100169E3..0x10016A10). (`Filter::step`)
        public mutating func step(_ x: Float, _ c: SIMD3<Float>) -> Double {
            let c0 = Double(c[0])
            let c1 = Double(c[1])
            let c2 = Double(c[2])
            let y = (Double(x) * c2 + c0 * y1) - c1 * y2
            y2 = y1
            y1 = y
            return y
        }
    }

    /// Runs the 16 groups of a block over `bus` with the table row `tab`: per group the envelope
    /// step, the index from it, then four filter steps. The low-pass outputs `y`, the band-pass
    /// `y - y_prev` (0x10016BA4, `fsubr`). (`run`)
    public static func run(
        _ bus: inout Block, _ tab: [SIMD3<Float>], _ bandpass: Bool, _ env: inout Envelope,
        _ f: inout Filter, _ dec: Float, _ base: Float
    ) {
        for g in 0..<(blockLen / 4) {
            let c = tab[envIndex(env.step(dec, base))]
            for i in (4 * g)..<(4 * g + 4) {
                let prev = f.y1
                let y = f.step(bus[i], c)
                bus[i] = st(bandpass ? y - prev : y)
            }
        }
    }

    /// The meter update 0x10016664: the peak as an integer above 0x3F800000 gives byte 0x7F, else
    /// `trunc(peak*127)`; then `peak = f32(peak*0.92)` (the peak is not clamped).
    /// (`meter_update`)
    func meterUpdate() {
        if Int32(bitPattern: peak.bitPattern) > Int32(bitPattern: Float(1.0).bitPattern) {
            live[PcfDevice.ctrlMeter] = 0x7F
        } else {
            live[PcfDevice.ctrlMeter] =
                UInt8(truncatingIfNeeded: asI64(Double(peak) * Double(KPcf.meterScale)))
        }
        peak = st(Double(peak) * Double(KPcf.meterDecay))
    }

    /// The block 0x100166D0 up to the filter: the step, the smoother, the trigger. Returns the
    /// envelope's starting state, or nil when the length is 0 (the `idiv` at 0x10016811 faults;
    /// what was stored before it, the counter, the peak and `+0x84`, stands). (`control`)
    func control(_ ctx: BlockContext) -> Envelope? {
        let p = live
        let (len, res) = PcfDevice.wavePattern(p[PcfDevice.ctrlWave])
        if let q = PcfDevice.quotient(ctx.tick, res) {
            quotient = q
        } else if let w = ctx.stackWord {
            // the slot as the channel's audio slot left it
            quotient = w
        }
        // 0x100167B2..0x10016825: the smoother; `+0x84` takes the old `+0x80` before the
        // division, `+0x80` and the base the new value after it
        let s = PcfDevice.smoothCutoff(
            ctx.tables.pcfSmoother, p[PcfDevice.ctrlFrequency], smooth[0], smooth[1])
        smooth[1] = smooth[0]
        if len == 0 {
            return nil
        }
        let step = quotient % Int32(len)
        smooth[0] = st(s)
        base = st(s)
        var e = Double(trigger)
        var keep = Double(attack)
        var take = KPcf.one - Double(attack)
        if step != curStep {
            // 0x10016845: a new step sets the decay, and a non-zero velocity triggers
            curStep = step
            // `decay >> 3` indexes 16 entries; the load accepts only 0..127 for the byte and a
            // larger one would read past `dword_100332D0`, so it is clamped
            decay = pcfDecay[Int(min(p[PcfDevice.ctrlDecay] >> 3, 15))]
            let v = PcfDevice.velocity(p[PcfDevice.ctrlWave], step)
            if v != 0 {
                e = PcfDevice.triggerLevel(v, p[PcfDevice.ctrlAmount], base)
                if v & 1 != 0 {
                    attack = KPcf.slowKeep
                    keep = Double(KPcf.slowKeep)
                    take = Double(KPcf.slowTake)
                } else {
                    attack = 0
                    keep = Double(KPcf.zero)
                    take = Double(KPcf.instantTake)
                }
            }
        }
        return Envelope(e: e, env: Double(env), keep: keep, take: take)
    }

    // SongDevice

    public var patternParams: [UInt8] { pattern }

    /// Slot 9, 0x10017290: entering song mode saves the live block into the pattern copy,
    /// leaving it restores the live block from the copy (all eight bytes).
    public func setSongMode(_ on: Bool) {
        if on {
            copyInto(&pattern, live)
        } else {
            copyInto(&live, pattern)
        }
    }

    /// Msg 116 (0x10016EA5): the block goes into the pattern copy (`sub_10019C80`, eight bytes),
    /// and into the live block only in pattern mode (`sub_1001FCB0` zero).
    public func data(_ payload: [UInt8], _ songMode: Bool) {
        // (into the array's own storage: the audio callback runs it)
        copyInto(&pattern, payload[0..<8])
        if !songMode {
            copyInto(&live, pattern)
        }
    }

    /// Slot 11, 0x10016EF0: controllers 0..6 set the live block (any controller also sets a UI
    /// change flag at `+0x48 + ctrl`, not modelled; the load accepts only 0..6 on track 7).
    public func setParam(_ ctrl: UInt8, _ value: UInt8) {
        if Int(ctrl) <= PcfDevice.ctrlMode {
            live[Int(ctrl)] = value
        }
    }

    /// Slot 8, 0x10017200, at `tick`: controllers 0..6 of the pattern copy inserted into the
    /// PCF's track (`sub_1001F900`; controller 7 is skipped).
    public func insertPattern(_ track: inout TrackMut, _ tick: Int32) {
        for c in 0...PcfDevice.ctrlMode {
            track.insert(tick, UInt8(c), pattern[c])
        }
    }

    // InsertEffect

    /// The quotient when the block stored one (enabled, resolution 8, 16 or 32: 0x10016792,
    /// 0x100167A0, 0x100167AE, `var_1C` at the entry `esp - 0x1C`), else `prev`.
    public func stackWord(_ prev: Int32?) -> Int32? {
        let res = PcfDevice.wavePattern(live[PcfDevice.ctrlWave]).res
        if live[PcfDevice.ctrlEnabled] != 0 && PcfDevice.quotient(0, res) != nil {
            return quotient
        }
        return prev
    }

    /// Slot 15, 0x100166D0: nothing when disabled (the bus passes unchanged and the counter
    /// stands).
    public func process(_ bus: inout Block, _ ctx: BlockContext) {
        if live[PcfDevice.ctrlEnabled] == 0 {
            return
        }
        if counter & 15 == 0 {
            meterUpdate()
        }
        counter = counter &+ 1
        // 0x10016711: the input's peak at the meter index
        let v = fabsBits(bus[ctx.meterIndex])
        if v > peak {
            peak = v
        }
        guard var env = control(ctx) else {
            fault = .pcfZeroLength(wave: live[PcfDevice.ctrlWave])
            return
        }
        // `(res*8) >> 7` picks one of 8 rows; the load accepts only 0..127 for the byte and a
        // larger one would read past the table, so it is clamped
        let row = min((Int(live[PcfDevice.ctrlResonance]) * 8) >> 7, 7)
        let lowpass = live[PcfDevice.ctrlMode] == 1
        let tab = lowpass ? ctx.tables.pcfLowpass : ctx.tables.pcfBandpass
        var f =
            lowpass
            ? Filter(y1: Double(lp[0]), y2: Double(lp[1])) : Filter(y1: Double(bp[0]), y2: Double(bp[1]))
        PcfDevice.run(&bus, tab[row], !lowpass, &env, &f, decay, base)
        // 0x10016A80 / 0x10016C0B: the state, E and the envelope stored; the other filter's
        // state zeroed
        // (element by element: a new array would allocate in the audio callback)
        let (s0, s1) = (st(f.y1), st(f.y2))
        if lowpass {
            lp[0] = s0
            lp[1] = s1
            bp[0] = 0
            bp[1] = 0
        } else {
            bp[0] = s0
            bp[1] = s1
            lp[0] = 0
            lp[1] = 0
        }
        trigger = st(env.e)
        self.env = st(env.env)
    }

    /// Slot 16, 0x10016C30, run by every mixer update: the meter byte is cleared when no call
    /// came since the last update.
    public func update(_ ctx: BlockContext) {
        if counter == lastCounter {
            live[PcfDevice.ctrlMeter] = 0
        }
        lastCounter = counter
    }

    public func faulted() -> Fault? {
        defer { fault = nil }
        return fault
    }
}
