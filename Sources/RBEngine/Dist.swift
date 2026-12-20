// The distortion, an insert effect (`CDistInsert`, vtable 0x10033144, ctor 0x10010700;
// Docs/initial_investigation.md section 8.1). Follows crates/orb-engine/src/dist.rs.
//
// One object serves every channel whose distortion switch is on: the mixer block calls its slot
// 15 once per routed channel, so with two channels routed its counter and its gain smoothing
// advance twice per block. Every 16 calls the update 0x10010894 sets the gain targets from the
// amount and the shape (a bilinear interpolation in the 5x5 grid `flt_10151AB8`, `distGrid`) and
// picks the waveshaper row `W[shape >> 2]`; shape 0 selects a hard clip instead.
//
// The slots: 4 (stop, 0x100106C0) and 5 (reset, 0x1000F4F0) call slot 6, a no-op (0x10012C00);
// 7 is a no-op; 8 (0x10010FE0) inserts the pattern copy's controllers 0..2; 9 (0x100111F0) the
// song-mode switch; 10 (0x10010D60) the messages; 11 (0x10010FB0) set-param; 15 (0x10010A50)
// the block; 16 (0x10010D40) the mixer update's meter check.
//
// Swift: the device is `DistDevice` (the song model already has `Distortion`); the module's free
// functions (`grid`, `shape`, `clip`, `smooth`) are its static members; the constants are in the
// namespace `KDist`; the grid is `distGrid` (Tables/Data.swift).

/// The constants of the update and the block, decoded from their bytes.
fileprivate enum KDist {
    /// `dbl_10151B20`: the grid coordinate's scale.
    static let gridScale = Double(bitPattern: 0x400F_FDF3_B645_A1CB)  // 3.999
    /// `dbl_10151B28`, `dbl_10151B30`: the input gain `(T[amount] + 0.0625) * 2048`.
    static let inOffset: Double = 0.0625
    static let inScale: Double = 2048.0
    /// `dbl_10151B38`, `dbl_10151B40`: the output gain `r * 5 * (1/256)`.
    static let outScale: Double = 5.0
    static let outScale2: Double = 0.00390625
    /// `flt_10151B4C`: the meter's decay per update.
    static let meterDecay = Float(bitPattern: 0x3F6B_851F)  // 0.92
    /// `flt_10151B50`: f32 1/127.
    static let c127 = Float(bitPattern: 0x3C01_0204)
    /// `flt_10151B54`: the meter byte scale.
    static let meterScale: Float = 127.0
    /// `dbl_10151B58`: the clip threshold's numerator.
    static let one: Double = 1.0
    /// `dbl_10151B60`, `dbl_10151B68`: the gain smoothing's keep and take factors.
    static let keep = Double(bitPattern: 0x3FEC_CCCC_CCCC_CCCD)  // 0.9
    static let take = Double(bitPattern: 0x3FB9_9999_9999_999A)  // 0.1
    /// `dbl_10151B70`, `dbl_10151B78`: the clip gain `16 * T[amount] + 1`.
    static let clipScale: Double = 16.0
    static let clipOffset: Double = 1.0
    /// `dbl_10151B80`: the lower threshold's sign.
    static let neg: Double = -1.0
    /// The amount from which the clip threshold stops falling (`cmp eax, 5Ah` at 0x10010B0F).
    static let clipKnee: UInt8 = 90
    /// `flt_10151B8C`, `flt_10151B90`, `flt_10151B94`: the shaper's lower bound, its input offset
    /// and its upper bound. Above 254 the output is `W[254]` (`fld [ebp+3F8h]`), not `W[255]`.
    static let shaperLo: Float = 0.0
    static let shaperMid: Float = 128.0
    static let shaperHi: Float = 254.0
}

/// An `fstp dword`. (dist.rs `st`)
@inline(__always)
fileprivate func st(_ x: Double) -> Float {
    Float(x)
}

/// `|x|` as 0x10010AA0 takes it (the sign flipped when the bits are above 0x80000000).
/// (dist.rs `fabs`)
fileprivate func fabsBits(_ x: Float) -> Float {
    x.bitPattern > 0x8000_0000 ? -x : x
}

/// An amount or shape byte clamped to 127. The exe's track load accepts only 0..127 for them
/// (Docs/song_load.md section 5), and the DLL does not check: a larger byte would read past the
/// grid (`flt_10151AB8`), the level curve (`flt_10054550`) and the shaper (`flt_100D47A4`) into
/// adjacent memory, which the engine cannot reproduce, so it clamps instead. (`clamp_param`)
fileprivate func clampParam(_ x: UInt8) -> UInt8 {
    min(x, 127)
}

/// The grid coordinate of a parameter byte (0x10010909..0x10010920 for the shape,
/// 0x10010926..0x1001097D for the amount): `(x * f32(1/127)) * 3.999`. (`coord`)
fileprivate func coord(_ x: UInt8) -> Double {
    (Double(x) * Double(KDist.c127)) * KDist.gridScale
}

/// The distortion object. (dist.rs `Distortion`)
public final class DistDevice: InsertEffect {
    /// The controllers: enabled, amount, shape. (`ENABLED`, `AMOUNT`, `SHAPE`)
    public static let ctrlEnabled = 0
    public static let ctrlAmount = 1
    public static let ctrlShape = 2
    /// Byte 3 of the parameter block is the meter byte (0x100108D9, 0x100108DE, 0x10010D4C).
    /// (`METER`)
    public static let ctrlMeter = 3
    /// `sub_10019B30`: the parameter block's ctor values, for the live and the pattern copy.
    /// (`DEFAULTS`)
    public static let defaults: [UInt8] = [1, 70, 0, 0]

    /// `+0x39`: the live parameters, which the audio reads.
    public var live: [UInt8] = fresh(DistDevice.defaults)
    /// `+0x3D`: the pattern-mode copy.
    public var pattern: [UInt8] = fresh(DistDevice.defaults)
    /// `+0x30`: the call counter (word); the update runs when `counter & 15 == 0`.
    public var counter: UInt16 = 0
    /// `+0x34`: the counter at the last mixer update (slot 16).
    public var lastCounter: UInt16 = 0
    /// `+0x38`: shape 0, the hard clip.
    public var clip = false
    /// `+0x44`, `+0x48`: the smoothed input and output gains.
    public var gainIn: Float = 0
    public var gainOut: Float = 0
    /// `+0x54`, `+0x58`: their targets.
    public var targetIn: Float = 0
    public var targetOut: Float = 0
    /// `+0x50`: the peak meter of the input (display only).
    public var peak: Float = 0
    /// `+0x5C`: the waveshaper row, `shape >> 2`.
    public var row: UInt16 = 0

    /// The ctor's state (0x10010700: the parameter blocks at their defaults, the clip flag, the
    /// row, the gains, the targets and the meter 0). (`Distortion::new`)
    public init() {}

    /// The output gain's grid value at `(shape, amount)`, 0x10010966..0x10010A34: with
    /// `s = coord(shape)`, `a = coord(amount)`, their truncations `i`, `j` and fractions `fs`,
    /// `fa`:
    /// ```text
    /// top = (G[i+1][j+1] - G[i+1][j]) * fa + G[i+1][j]
    /// bot = (G[i][j+1] - G[i][j]) * fa + G[i][j]
    /// r = fs * (top - bot) + bot
    /// ```
    /// (`grid`)
    public static func grid(_ shape: UInt8, _ amount: UInt8) -> Double {
        let s = coord(shape)
        let a = coord(amount)
        // `fistp` truncating; the low 16 bits are kept (`mov bp, word`, `mov bl/bh`)
        let i = Int(UInt16(truncatingIfNeeded: asI64(s)))
        let j = Int(UInt16(truncatingIfNeeded: asI64(a)))
        let fs = s - Double(i)
        let fa = a - Double(j)
        func g(_ r: Int, _ c: Int) -> Double { Double(distGrid[r][c]) }
        let top = (g(i + 1, j + 1) - g(i + 1, j)) * fa + g(i + 1, j)
        let bot = (g(i, j + 1) - g(i, j)) * fa + g(i, j)
        return fs * (top - bot) + bot
    }

    /// The waveshaper lookup of 0x10010BF9..0x10010C85 on `v = gIn*x + 128`: `W[0]` below 0,
    /// `W[254]` above 254, else the linear interpolation `(v - i) * (W[i+1] - W[i]) + W[i]` with
    /// `i = trunc(v)`. (`shape`)
    public static func shape(_ w: [Float], _ v: Double) -> Double {
        if v < Double(KDist.shaperLo) {
            return Double(w[0])
        } else if v > Double(KDist.shaperHi) {
            return Double(w[254])
        } else {
            let i = Int(asI64(v))
            return (v - Double(i)) * (Double(w[i + 1]) - Double(w[i])) + Double(w[i])
        }
    }

    /// The clip of shape 0 (0x10010B4E..0x10010BA8): `th` if `y > th`, else `-th` if `y < -th`,
    /// else `y`. (`clip`)
    static func clip(_ y: Double, _ th: Double, _ nth: Double) -> Double {
        if y > th {
            th
        } else if y < nth {
            nth
        } else {
            y
        }
    }

    /// One step of the per-call gain smoothing (0x10010AC2..0x10010AF6): `f32(g*0.9 + t*0.1)`;
    /// the block reads the stored f32. (`smooth`)
    public static func smooth(_ gain: Float, _ target: Float) -> Float {
        st(Double(gain) * KDist.keep + Double(target) * KDist.take)
    }

    /// The update 0x10010894. (`param_update`)
    func paramUpdate(_ t: Tables) {
        // 0x1001089B: the meter byte (an integer compare of the float bits), then the decay
        if Int32(bitPattern: peak.bitPattern) > Int32(bitPattern: Float(1.0).bitPattern) {
            live[DistDevice.ctrlMeter] = 0x7F
        } else {
            live[DistDevice.ctrlMeter] =
                UInt8(truncatingIfNeeded: asI64(Double(peak) * Double(KDist.meterScale)))
        }
        peak = st(Double(peak) * Double(KDist.meterDecay))
        let shape = live[DistDevice.ctrlShape]
        let amount = live[DistDevice.ctrlAmount]
        clip = shape == 0
        // 0x10010932: (T[amount] + 0.0625) * 2048
        targetIn = st((Double(t.level[Int(amount)]) + KDist.inOffset) * KDist.inScale)
        // 0x10010A0E..0x10010A27: (shape * 32) / 128, a signed division by shifts
        row = UInt16(shape) >> 2
        // 0x10010A36: r * 5 * (1/256)
        targetOut = st(DistDevice.grid(shape, amount) * KDist.outScale * KDist.outScale2)
    }

    // SongDevice

    public var patternParams: [UInt8] { pattern }

    /// Slot 9, 0x100111F0: entering song mode saves the live block into the pattern copy,
    /// leaving it restores the live block from the copy (all four bytes).
    public func setSongMode(_ on: Bool) {
        if on {
            copyInto(&pattern, live)
        } else {
            copyInto(&live, pattern)
        }
    }

    /// Msg 94 (0x10010F77): the block goes into the pattern copy (`sub_10019B70`, four bytes),
    /// and into the live block only in pattern mode (`sub_1001FCB0` zero).
    public func data(_ payload: [UInt8], _ songMode: Bool) {
        // (into the array's own storage: the audio callback runs it)
        copyInto(&pattern, payload[0..<4])
        for c in [DistDevice.ctrlAmount, DistDevice.ctrlShape] {
            pattern[c] = clampParam(pattern[c])
        }
        if !songMode {
            copyInto(&live, pattern)
        }
    }

    /// Slot 11, 0x10010FB0: controllers 0..2 set the live block (any controller also sets a UI
    /// change flag at `+0x4C + ctrl`, not modelled; the load accepts only 0..2 on track 6).
    public func setParam(_ ctrl: UInt8, _ value: UInt8) {
        switch Int(ctrl) {
        case DistDevice.ctrlEnabled:
            live[DistDevice.ctrlEnabled] = value
        case DistDevice.ctrlAmount, DistDevice.ctrlShape:
            live[Int(ctrl)] = clampParam(value)
        default:
            break
        }
    }

    /// Slot 8, 0x10010FE0, at `tick`: controllers 0..2 of the pattern copy inserted into the
    /// distortion's track (`sub_1001F900`; controller 3 is skipped).
    public func insertPattern(_ track: inout TrackMut, _ tick: Int32) {
        for c in 0...DistDevice.ctrlShape {
            track.insert(tick, UInt8(c), pattern[c])
        }
    }

    // InsertEffect

    /// Slot 15, 0x10010A50: nothing when disabled (the bus passes unchanged and the counter
    /// stands).
    public func process(_ bus: inout Block, _ ctx: BlockContext) {
        if live[DistDevice.ctrlEnabled] == 0 {
            return
        }
        if counter & 15 == 0 {
            paramUpdate(ctx.tables)
        }
        counter = counter &+ 1
        // 0x10010A94: the input's peak at the meter index
        let v = fabsBits(bus[ctx.meterIndex])
        if v > peak {
            peak = v
        }
        gainIn = DistDevice.smooth(gainIn, targetIn)
        gainOut = DistDevice.smooth(gainOut, targetOut)
        if clip {
            // 0x10010B01: g = 16*T[a] + 1, th = 1/(16*T[min(a, 90)] + 1); the gains are unused
            let t = ctx.tables.level
            let a = live[DistDevice.ctrlAmount]
            let g = KDist.clipScale * Double(t[Int(a)]) + KDist.clipOffset
            let h = a < KDist.clipKnee
                ? g : KDist.clipScale * Double(t[Int(KDist.clipKnee)]) + KDist.clipOffset
            let th = KDist.one / h
            let nth = th * KDist.neg
            for i in 0..<blockLen {
                bus[i] = st(DistDevice.clip(g * Double(bus[i]), th, nth))
            }
        } else {
            // 0x10010BD3: the row's lookup, out = f32(y * gOut)
            let w = ctx.tables.distShaper[Int(row)]
            let gi = Double(gainIn)
            let go = Double(gainOut)
            for i in 0..<blockLen {
                let v = gi * Double(bus[i]) + Double(KDist.shaperMid)
                bus[i] = st(DistDevice.shape(w, v) * go)
            }
        }
    }

    /// Slot 16, 0x10010D40, run by every mixer update: the meter byte is cleared when no call
    /// came since the last update.
    public func update(_ ctx: BlockContext) {
        if counter == lastCounter {
            live[DistDevice.ctrlMeter] = 0
        }
        lastCounter = counter
    }
}
