// The delay, the song's send effect (`CDelayEffect`, vtable 0x10032CB4, ctor 0x1000F5A0;
// Docs/initial_investigation.md section 8.4). Follows crates/orb-engine/src/delay.rs.
//
// Every block the mixer hands it the send bus (`song+0x160C`, the channels' `bus * sendGain` on
// top of the 1e-6 guard); the delay adds the line's output into the master and writes
// `fb * out + send` back into the line, then refills the send bus with the guard. The line is
// the process-global `flt_10054794` (`ProcessState`'s delay line), shared by every delay of the
// process; the write position, the length and the gains are the object's own.
//
// The slots: 5 (reset, 0x1000F4F0) calls slot 6 (0x100100E0, the line refilled); 7 is a no-op
// (0x1000F4E0); 8 (0x10010020) inserts the pattern copy's controllers 0..4 at the given tick;
// 9 (0x100100B0) the song-mode switch; 10 (0x1000FB40) the messages; 11 (0x1000FDC0) set-param;
// 14 (0x1000F940) the block.
//
// Swift: the device is `DelayDevice` (the song model already has `Delay`); the constants are in
// the namespace `DK`. The echo lines (`SendEffect::echoes`, task-364) are left out of this
// port, and with them the `echo` field.

fileprivate enum DK {
    /// `flt_101517C0`: the 1e-6 added to the pan targets.
    static let offset: Float = guardValue
    /// `dbl_101517B8`: 1/127, the feedback scale.
    static let fbScale = Double(bitPattern: 0x3F80_2040_8102_0408)
    /// `flt_101517C8`: the meter's decay per update.
    static let meterDecay = Float(bitPattern: 0x3F6B_851F)  // 0.92
    /// `flt_101517CC`: the meter byte scale.
    static let meterScale: Float = 127.0
    /// `dbl_101517D0`, `dbl_101517D8`: the gain smoothing's keep and take factors.
    static let keep = Double(bitPattern: 0x3FEC_CCCC_CCCC_CCCD)  // 0.9
    static let take = Double(bitPattern: 0x3FB9_9999_9999_999A)  // 0.1
    /// The samples per step at 1 BPM*1000 per beat fraction: 60 s * 44100 * 1000 / 100
    /// (`26460000 * steps`, built by shifts and adds at 0x1000F804..0x1000F834).
    static let stepSamples: UInt32 = 26_460_000
    /// The longest delay (`cmp eax, 1FFFFh` at 0x1000F890).
    static let maxLength: UInt32 = 0x1FFFF
}

/// An `fstp dword`. (delay.rs `st`)
@inline(__always)
fileprivate func st(_ x: Double) -> Float {
    Float(x)
}

/// The delay length in samples, the update's 0x1000F7E5..0x1000F89E: `q = 3*T/100` for mode 0
/// (triplets), `4*T/100` otherwise (32-bit `lea`/`shl`, signed `idiv`), then
/// `min((26460000*steps mod 2^32) / q, 0x1FFFF)` (unsigned `div`). A q of 0 (a tempo below
/// 34 milli-BPM, which no song has) would fault in the original; here it gives the maximum.
/// (delay.rs `length`)
public func delayLength(_ tempo: UInt32, _ steps: UInt8, _ mode: UInt8) -> UInt32 {
    let t = Int32(bitPattern: tempo)
    let q = mode == 0 ? (t &* 3) / 100 : (t &* 4) / 100
    let n = DK.stepSamples &* UInt32(steps)
    let d = UInt32(bitPattern: q)
    let len = d == 0 ? DK.maxLength : n / d
    return min(len, DK.maxLength)
}

/// One step of the per-block gain smoothing (0x1000F9BB..0x1000FA02): `g*0.9 + t*0.1`, kept
/// unrounded for the block's loop; the f32 rounding is what is stored. (delay.rs `smooth`)
public func delaySmooth(_ gain: Float, _ target: Float) -> Double {
    Double(gain) * DK.keep + Double(target) * DK.take
}

/// A pan byte clamped to 127. The exe's track load accepts only 0..127 (Docs/song_load.md
/// section 5), and the DLL does not check: a larger byte would read past the `PAN[127]` row
/// (`flt_10054150`) into adjacent memory, which the engine cannot reproduce, so it clamps.
/// (`clamp_pan`)
fileprivate func clampPan(_ x: UInt8) -> UInt8 {
    min(x, 127)
}

/// `|x|` as 0x1000F998 takes it: the sign flipped (`fchs`) when the bits are above 0x80000000
/// unsigned, so -0.0 stays -0.0. (`fabs`)
fileprivate func fabsBits(_ x: Float) -> Float {
    x.bitPattern > 0x8000_0000 ? -x : x
}

/// The delay object. The fields at `+0x48`, `+0x4C` and `+0x50` (a tempo average over 25
/// updates, 0x1000F75B..0x1000F7BA) are not modelled: the update overwrites `+0x4C` with the
/// current tempo (0x1000F7E2) before it reads it, so the average reaches nothing.
/// (delay.rs `Delay`)
public final class DelayDevice: SendEffect {
    /// The controllers: enabled, steps (1..32), mode (0 triplets, else sixteenths), feedback,
    /// pan. (`ENABLED` .. `PAN`)
    public static let ctrlEnabled = 0
    public static let ctrlSteps = 1
    public static let ctrlMode = 2
    public static let ctrlFeedback = 3
    public static let ctrlPan = 4
    /// Byte 5 of the parameter block is the meter byte the update writes (0x1000F8F4,
    /// 0x1000F938). (`METER`)
    public static let ctrlMeter = 5
    /// `sub_10019AB0`: the parameter block's ctor values, for the live and the pattern copy.
    /// (`DEFAULTS`)
    public static let defaults: [UInt8] = [1, 3, 1, 80, 64, 0]

    let processState: ProcessState
    /// `+0x34`: the live parameters, which the audio reads.
    public var live: [UInt8] = fresh(DelayDevice.defaults)
    /// `+0x3A`: the pattern-mode copy.
    public var pattern: [UInt8] = fresh(DelayDevice.defaults)
    /// `+0x30`: the block counter (word); the update runs when `counter & 15 == 0`.
    public var counter: UInt16 = 0
    /// `+0x54`, `+0x58`: the pan gains' targets.
    public var target = [Float](repeating: 0, count: 2)
    /// `+0x5C`, `+0x60`: the smoothed pan gains.
    public var gain = [Float](repeating: 0, count: 2)
    /// `+0x64`: the feedback.
    public var feedback: Float = 0
    /// `+0x68`: the delay in samples.
    public var length: UInt32 = 0
    /// `+0x6C`: the write position, 0 at the ctor and never reset.
    public var write: UInt32 = 0
    /// `+0x70`: the peak meter of the send bus (display only).
    public var peak: Float = 0

    /// The ctor's state (0x1000F5A0: the parameter blocks at their defaults, every gain, the
    /// length, the write position and the meter 0). (`Delay::new`)
    public init(_ process: ProcessState) {
        processState = process
    }

    /// The update 0x1000F754, every 16 enabled blocks: the length, the pan targets
    /// `f32(1e-6 + PAN[127][pan])`, the feedback `f32(fb * (1/127))`, and the meter byte.
    /// (`param_update`)
    func paramUpdate(_ ctx: BlockContext) {
        let p = live
        length = delayLength(ctx.tempo, p[DelayDevice.ctrlSteps], p[DelayDevice.ctrlMode])
        // 0x1000F8AB: fld 1e-6; fadd PAN[127][pan][k] (`flt_10054150`, the level-127 row)
        let pg = ctx.tables.pan[127][Int(p[DelayDevice.ctrlPan])]
        // (element by element: a new array would allocate in the audio callback)
        target[0] = st(Double(DK.offset) + Double(pg[0]))
        target[1] = st(Double(DK.offset) + Double(pg[1]))
        // 0x1000F8D7: fild (qword) fb; fmul 1/127
        feedback = st(Double(p[DelayDevice.ctrlFeedback]) * DK.fbScale)
        // 0x1000F8EC: the meter byte (an integer compare of the float bits), then the decay
        if Int32(bitPattern: peak.bitPattern) > Int32(bitPattern: Float(1.0).bitPattern) {
            live[DelayDevice.ctrlMeter] = 0x7F
        } else {
            live[DelayDevice.ctrlMeter] = UInt8(truncatingIfNeeded: asI64(Double(peak) * Double(DK.meterScale)))
        }
        peak = st(Double(peak) * Double(DK.meterDecay))
    }

    // SongDevice

    public var patternParams: [UInt8] { pattern }

    /// Slot 5, 0x1000F4F0: slot 6.
    public func reset() {
        silence()
    }

    /// Slot 6, 0x100100E0: the global line refilled with 1e-6, the gate set.
    public func silence() {
        processState.refillDelayLine()
    }

    /// Slot 9, 0x100100B0: entering song mode saves the live block into the pattern copy, leaving
    /// it restores the live block from the copy (all six bytes).
    public func setSongMode(_ on: Bool) {
        if on {
            copyInto(&pattern, live)
        } else {
            copyInto(&live, pattern)
        }
    }

    /// Msg 86 (0x1000FD7D): the block goes into the pattern copy (`sub_10019B00`, six bytes),
    /// and into the live block only in pattern mode (`sub_1001FCB0` zero).
    public func data(_ payload: [UInt8], _ songMode: Bool) {
        // (into the array's own storage: the audio callback runs it)
        copyInto(&pattern, payload[0..<6])
        pattern[DelayDevice.ctrlPan] = clampPan(pattern[DelayDevice.ctrlPan])
        if !songMode {
            copyInto(&live, pattern)
        }
    }

    /// Slot 11, 0x1000FDC0: controllers 0..4 set the live block (any controller also sets a UI
    /// change flag at `+0x40 + ctrl`, not modelled; the load accepts only 0..4 on track 5).
    public func setParam(_ ctrl: UInt8, _ value: UInt8) {
        let c = Int(ctrl)
        if c == DelayDevice.ctrlPan {
            live[c] = clampPan(value)
        } else if c <= DelayDevice.ctrlFeedback {
            live[c] = value
        }
    }

    /// Slot 8, 0x10010020, at `tick`: controllers 0..4 of the pattern copy inserted into the
    /// delay's track (`sub_1001F900`; controller 5 is skipped).
    public func insertPattern(_ track: inout TrackMut, _ tick: Int32) {
        for c in 0...DelayDevice.ctrlPan {
            track.insert(tick, UInt8(c), pattern[c])
        }
    }

    // SendEffect

    /// Enabled, the sample loop keeps its right-output pointer in a local at the channel slots'
    /// `esp - 0x1C` (0x1000FA9A, `esp+0x10`; the delay is called from `esp0 - 0xC` of the mixer
    /// block, 0x10013865), last the block's last right sample, `outEnd`; disabled (0x1000FAD1) it
    /// leaves `prev`.
    public func stackWord(_ outEnd: Int32?, _ prev: Int32?) -> Int32? {
        live[DelayDevice.ctrlEnabled] != 0 ? outEnd : prev
    }

    /// Slot 14, 0x1000F940.
    public func process(_ send: inout Block, _ l: inout Block, _ r: inout Block, _ ctx: BlockContext) {
        let line = processState
        if live[DelayDevice.ctrlEnabled] == 0 {
            // 0x1000FAD1: the line refilled once (while the gate is clear), the send bus
            // refilled, the meter byte and the peak reset; nothing reaches the master
            if !line.delayGate {
                line.delayRefill()
            }
            for i in 0..<blockLen {
                send[i] = guardValue
            }
            live[DelayDevice.ctrlMeter] = 0
            peak = guardValue
            return
        }
        // 0x1000F95F (the update below touches no cell of the line)
        line.delayGate = false
        if counter & 15 == 0 {
            paramUpdate(ctx)
        }
        counter = counter &+ 1
        // 0x1000F98B: the send bus's peak at the meter index
        let v = fabsBits(send[ctx.meterIndex])
        if v > peak {
            peak = v
        }
        // 0x1000F9BB: the smoothed gains, stored rounded, used unrounded
        let gl = delaySmooth(gain[0], target[0])
        let gr = delaySmooth(gain[1], target[1])
        gain[0] = st(gl)
        gain[1] = st(gr)
        let fb = Double(feedback)
        var rd = (write &- length) & delayMask
        var w = write
        // 0x1000FA34: per sample, the read before the write (they meet when the length is 0)
        for i in 0..<blockLen {
            let x = Double(line.delayGet(rd))
            l[i] = st(x * gl + Double(l[i]))
            r[i] = st(Double(r[i]) + x * gr)
            let s = Double(send[i])
            send[i] = guardValue
            line.delaySet(w, st(x * fb + s))
            rd = (rd &+ 1) & delayMask
            w = (w &+ 1) & delayMask
        }
        write = w
    }
}
