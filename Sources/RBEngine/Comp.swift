// The compressor, an insert effect (`CCompInsert`, vtable 0x10032B24, ctor 0x1000E990;
// Docs/initial_investigation.md section 8.3). Follows crates/orb-engine/src/comp.rs.
//
// It sits on one channel (mono, slot 15, 0x1000EC70) or on the master (stereo, slot 14,
// 0x1000EDE0, linked: one detector over both buses). Every 16 calls the update 0x1000EB44 sets
// the gain target's factors from the amount and the threshold. Per group of 4 samples the
// detector takes `|x1 + x3|`, the envelope attacks towards it or, after a hold of 300 groups,
// releases, never below the floor, and the gain ramps linearly in 4 steps towards `X/env + off`.
// The envelope and the gain stay in x87 registers for the whole block and are stored as f32 at
// its end.
//
// The slots: 4 (stop, 0x100106C0) and 5 (reset, 0x1000F4F0) call slot 6, a no-op (0x10012C00); 7
// is a no-op (0x1000F4E0); 8 (0x1000F420) inserts the pattern copy's controllers 0..2; 9
// (0x1000F4B0) the song-mode switch; 10 (0x1000EFD0) the messages; 11 (0x1000F220) set-param; 14
// the stereo block; 15 the mono block; 16 (0x1000EFB0) the mixer update's meter check.
//
// Swift: the device is `CompDevice` (the song model already has `Compressor`); the module's free
// functions are its static members; the constants are in the namespace `KComp`. Rust's `run` over
// a slice of buses is `run(_:_:)` with an optional right bus, the same arithmetic in the same
// order.

/// The ctor's values and the constants of the update and the blocks, decoded from their bytes.
enum KComp {
    /// `+0x54`: the attack factor (0x3C23D70A). (`ATTACK`)
    static let attack = Float(bitPattern: 0x3C23_D70A)  // 0.01
    /// `+0x58`: the release factor (0x3F7F9724). (`RELEASE`)
    static let release = Float(bitPattern: 0x3F7F_9724)  // 0.9984
    /// `+0x66`: the hold reload, in groups. (`HOLD`)
    static let hold: UInt16 = 300
    /// `+0x60`: the floor before the first update.
    static let floorInit: Float = 1000.0
    /// `dbl_10151628`: the gain meter's scale.
    static let gainMeterScale: Double = 18.0
    /// `flt_10151660`: the meter bytes' full scale.
    static let meterFull: Float = 127.0
    /// `flt_10151664`: f32 1/127.
    static let c127 = Float(bitPattern: 0x3C01_0204)
    /// `dbl_10151630`: the amount's share of the offset `1 - af*0.99`.
    static let offScale = Double(bitPattern: 0x3FEF_AE14_7AE1_47AE)  // 0.99
    /// `dbl_10151638`: 1.0.
    static let one: Double = 1.0
    /// `dbl_10151640`: the threshold's share of the gain factor, 1/32.
    static let thScale: Double = 0.03125
    /// `dbl_10151648`: the gain factor's scale.
    static let xScale: Double = 0.3662109375
    /// `flt_10151668`, `dbl_10151650`, `dbl_10151658`: the floor
    /// `th * f32(1/127) * 80000 / 32768 + 0.01220703125`.
    static let floorScale: Float = 80000.0
    static let floorScale2: Double = 1.0 / 32768.0
    static let floorOffset: Double = 0.01220703125
    /// `flt_10151670`: the peak's decay per update.
    static let meterDecay = Float(bitPattern: 0x3F6B_851F)  // 0.92
    /// `dbl_10151678` (mono) and `dbl_10151690` (stereo): the ramp's step factor, 1/4.
    static let ramp: Double = 0.25
    /// `flt_10151688` (`flt_101516A0`): the detector's sign test, 0.
    static let zero: Float = 0.0
    /// `flt_1015168C` (`flt_101516A4`): the release's denormal guard, 1e-6.
    static let guardValue = Float(bitPattern: 0x3586_37BD)
}

/// An `fstp dword`. (comp.rs `st`)
@inline(__always)
fileprivate func st(_ x: Double) -> Float {
    Float(x)
}

/// `|x|` as 0x1000ECBA takes it: the sign flipped (`fchs`) when the bits are above 0x80000000
/// unsigned. (`fabs`)
fileprivate func fabsBits(_ x: Float) -> Float {
    x.bitPattern > 0x8000_0000 ? -x : x
}

/// The compressor object. (comp.rs `Compressor`)
public final class CompDevice: InsertEffect {
    /// The controllers: enabled, amount, threshold. (`ENABLED`, `AMOUNT`, `THRESHOLD`)
    public static let ctrlEnabled = 0
    public static let ctrlAmount = 1
    public static let ctrlThreshold = 2
    /// Bytes 3 and 4 of the parameter block are the meter bytes the update writes: the gain
    /// (`min(G*18, 127)`, 0x1000EBA0) and the input peak (0x1000EC2C, 0x1000EC6B). The exe sends
    /// 127 and 0 there (Docs/song_load.md section 4.5), which the first update overwrites.
    /// (`GAIN_METER`, `PEAK_METER`)
    public static let ctrlGainMeter = 3
    public static let ctrlPeakMeter = 4
    /// `sub_10019B90`: the parameter block's ctor values, for the live and the pattern copy.
    /// (`DEFAULTS`)
    public static let defaults: [UInt8] = [1, 70, 64, 127, 0]

    /// `+0x38`: the live parameters, which the audio reads.
    public var live: [UInt8] = fresh(CompDevice.defaults)
    /// `+0x3D`: the pattern-mode copy.
    public var pattern: [UInt8] = fresh(CompDevice.defaults)
    /// `+0x30`: the call counter (word); the update runs when `counter & 15 == 0`.
    public var counter: UInt16 = 0
    /// `+0x34`: the counter at the last mixer update (slot 16).
    public var lastCounter: UInt16 = 0
    /// `+0x48`: the gain factor X.
    public var x: Float = 1.0
    /// `+0x4C`: the gain offset.
    public var off: Float = 1.0
    /// `+0x50`: the envelope.
    public var env: Float = 1.0
    /// `+0x5C`: the gain G; 0 at the ctor, so the compressor fades in.
    public var gain: Float = 0
    /// `+0x60`: the envelope's floor.
    public var floor: Float = KComp.floorInit
    /// `+0x64`: the hold counter (word), reloaded with `+0x66` (`KComp.hold`).
    public var hold: UInt16 = 0
    /// `+0x68`: the peak meter of the (left) input (display only).
    public var peak: Float = 0

    /// The ctor's state (0x1000E990): the parameter blocks at their defaults, counter, hold, peak
    /// and gain 0, X, offset and envelope 1.0, floor 1000, attack 0.01, release 0.9984, hold
    /// reload 300, change flags `+0x42..+0x46` 0. (`Compressor::new`)
    public init() {}

    /// The parameters the update 0x1000EB44 derives from the amount and the threshold:
    /// `af = amount * f32(1/127)`, `off = 1 - af*0.99`, `X = (af * (th/32 + 1)) * 0.3662109375`,
    /// `floor = ((th * f32(1/127)) * 80000) * (1/32768) + 0.01220703125`, each stored as f32.
    /// (`params`, which returns `(X, off, floor)`)
    public static func params(
        _ amount: UInt8, _ threshold: UInt8
    ) -> (x: Float, off: Float, floor: Float) {
        let af = Double(amount) * Double(KComp.c127)
        let th = Double(threshold)
        let off = KComp.one - af * KComp.offScale
        let x = (af * (th * KComp.thScale + KComp.one)) * KComp.xScale
        let floor = ((th * Double(KComp.c127)) * Double(KComp.floorScale)) * KComp.floorScale2
            + KComp.floorOffset
        return (st(x), st(off), st(floor))
    }

    /// The detector and envelope of one group: `env` attacks (`env + (s - env)*atk`, the hold
    /// reloaded) when `s > env`, else it holds while the hold counter runs down and then releases
    /// (`env*rel + 1e-6`); it never goes below the floor (0x1000ED14..0x1000ED60). (`envelope`)
    public static func envelope(
        _ env: Double, _ s: Double, _ hold: inout UInt16, _ floor: Float
    ) -> Double {
        let e: Double
        if s > env {
            hold = KComp.hold
            e = env + (s - env) * Double(KComp.attack)
        } else if hold == 0 {
            e = env * Double(KComp.release) + Double(KComp.guardValue)
        } else {
            hold -= 1
            e = env
        }
        if e < Double(floor) || e.isNaN {
            return Double(floor)
        }
        return e
    }

    /// `|s|` as the detector takes it: negated when below 0 (`fcom 0.0`, C0; a NaN too).
    /// (`detect`)
    static func detect(_ s: Double) -> Double {
        s < Double(KComp.zero) || s.isNaN ? -s : s
    }

    /// The update 0x1000EB44: the gain meter, the parameters, then the peak meter.
    /// (`param_update`)
    func paramUpdate() {
        // 0x1000EB48: trunc(min(G*18, 127)) into byte 3
        var g = Double(gain) * KComp.gainMeterScale
        if g > Double(KComp.meterFull) {
            g = Double(KComp.meterFull)
        }
        live[CompDevice.ctrlGainMeter] = UInt8(truncatingIfNeeded: asI64(g))
        (x, off, floor) = CompDevice.params(
            live[CompDevice.ctrlAmount], live[CompDevice.ctrlThreshold])
        // 0x1000EC23: the peak meter (an integer compare of the float bits), then the decay
        if Int32(bitPattern: peak.bitPattern) > Int32(bitPattern: Float(1.0).bitPattern) {
            live[CompDevice.ctrlPeakMeter] = 0x7F
        } else {
            live[CompDevice.ctrlPeakMeter] =
                UInt8(truncatingIfNeeded: asI64(Double(KComp.meterFull) * Double(peak)))
        }
        peak = st(Double(peak) * Double(KComp.meterDecay))
    }

    /// The head of both blocks: the update every 16 calls, the counter, the peak of `bus` at the
    /// meter index. Returns false when the compressor is disabled. (`begin`)
    func begin(_ bus: Block, _ ctx: BlockContext) -> Bool {
        if live[CompDevice.ctrlEnabled] == 0 {
            return false
        }
        if counter & 15 == 0 {
            paramUpdate()
        }
        counter = counter &+ 1
        let v = fabsBits(bus[ctx.meterIndex])
        if v > peak {
            peak = v
        }
        return true
    }

    /// The 16 groups of a block over `l` (and `r` when linked): the detector sums samples 1 and 3
    /// of each bus in order (`((L1 + L3) + R1) + R3`), then each sample k of the group is
    /// multiplied by the gain after k+1 ramp steps. (`run`)
    func run(_ l: inout Block, _ r: UnsafeMutablePointer<Block>?) {
        let x = Double(self.x)
        let off = Double(self.off)
        var env = Double(self.env)
        var g = Double(gain)
        for i in stride(from: 0, to: blockLen, by: 4) {
            var s = Double(l[i + 1]) + Double(l[i + 3])
            if let r {
                s = s + Double(r.pointee[i + 1]) + Double(r.pointee[i + 3])
            }
            env = CompDevice.envelope(env, CompDevice.detect(s), &hold, floor)
            let d = ((x / env + off) - g) * KComp.ramp
            for k in 0..<4 {
                g += d
                l[i + k] = st(Double(l[i + k]) * g)
                if let r {
                    r.pointee[i + k] = st(Double(r.pointee[i + k]) * g)
                }
            }
        }
        self.env = st(env)
        gain = st(g)
    }

    // SongDevice

    public var patternParams: [UInt8] { pattern }

    /// Slot 9, 0x1000F4B0: entering song mode saves the live block into the pattern copy,
    /// leaving it restores the live block from the copy (all five bytes).
    public func setSongMode(_ on: Bool) {
        if on {
            copyInto(&pattern, live)
        } else {
            copyInto(&live, pattern)
        }
    }

    /// Msg 104 (0x1000F1DF): the block goes into the pattern copy (`sub_10019BE0`, five bytes),
    /// and into the live block only in pattern mode (`sub_1001FCB0` zero).
    public func data(_ payload: [UInt8], _ songMode: Bool) {
        // (into the array's own storage: the audio callback runs it)
        copyInto(&pattern, payload[0..<5])
        if !songMode {
            copyInto(&live, pattern)
        }
    }

    /// Slot 11, 0x1000F220: controllers 0..2 set the live block (any controller also sets a UI
    /// change flag at `+0x42 + ctrl`, not modelled; the load accepts only 0..2 on track 8).
    public func setParam(_ ctrl: UInt8, _ value: UInt8) {
        if Int(ctrl) <= CompDevice.ctrlThreshold {
            live[Int(ctrl)] = value
        }
    }

    /// Slot 8, 0x1000F420, at `tick`: controllers 0..2 of the pattern copy inserted into the
    /// compressor's track (`sub_1001F900`; controllers 3 and 4 are skipped).
    public func insertPattern(_ track: inout TrackMut, _ tick: Int32) {
        for c in 0...CompDevice.ctrlThreshold {
            track.insert(tick, UInt8(c), pattern[c])
        }
    }

    // InsertEffect

    /// Slot 15 copies the release factor `+0x58` (only the ctor writes it, so always
    /// `KComp.release`) to its local at the entry `esp - 0x1C` when enabled (0x1000ECE9,
    /// `esp+0x8` after the 0x24-byte prologue), else leaves `prev`.
    public func stackWord(_ prev: Int32?) -> Int32? {
        live[CompDevice.ctrlEnabled] != 0 ? Int32(bitPattern: KComp.release.bitPattern) : prev
    }

    /// Slot 15, 0x1000EC70: the mono compressor on a channel bus.
    public func process(_ bus: inout Block, _ ctx: BlockContext) {
        if begin(bus, ctx) {
            run(&bus, nil)
        }
    }

    /// Slot 14, 0x1000EDE0: the linked stereo compressor on the master (`l` is the first
    /// argument, whose sample the peak meter reads).
    public func processStereo(_ l: inout Block, _ r: inout Block, _ ctx: BlockContext) {
        if begin(l, ctx) {
            withUnsafeMutablePointer(to: &r) { run(&l, $0) }
        }
    }

    /// Slot 16, 0x1000EFB0, run by every mixer update: both meter bytes are cleared when no call
    /// came since the last update.
    public func update(_ ctx: BlockContext) {
        if counter == lastCounter {
            live[CompDevice.ctrlGainMeter] = 0
            live[CompDevice.ctrlPeakMeter] = 0
        }
        lastCounter = counter
    }
}
