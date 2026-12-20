// The drum voices shared by the TR-808 and the TR-909 (Docs/initial_investigation.md section
// 7.1): the classes `SIMPLE_VOICE` (vtable 0x10033D54), `FILTER_VOICE` (0x10033D64), `DUAL_VOICE`
// (0x10033D74) and `PITCHED_VOICE` (0x10033D84). Follows crates/orb-engine/src/drums.rs.
//
// A voice plays one sample (two for `DualVoice`) of raw Int16 values. The 1/32768 factor is
// folded into the gain at the trigger (`g = f32(gain * 2^-15)`, 0x1001E2CD). Each block runs 32
// pairs of samples: the gain is constant within a pair and is multiplied by `m` after it (by 1.0
// instead while `hold` blocks remain). The loops keep the gain and the filter state in x87
// registers and store them as f32 only at the block end; every output sample is an f32 store of
// `out + voice` (the device's bus accumulates the voices in a fixed order).
//
// Field offsets are the DLL's, common to all classes: `+4` the sample object, `+8` active, `+0xC`
// the sample pointer, `+0x10` the frames left, `+0x14` hold, `+0x18` the gain, `+0x1C` the
// multiplier.
//
// Swift: the voices are structs, stored in the device's arrays and rendered in place.
// The Rust `Voice`, `Simple`, `Filter`, `Dual` and `Pitched` are `DrumVoice`, `SimpleVoice`,
// `FilterVoice`, `DualVoice` and `PitchedVoice` (the TB-303 already has a `Voice`, and the names
// are the DLL's classes). `VoiceMut` is a protocol over the four. A voice renders into an
// `UnsafeMutableBufferPointer` of the bus (the Rust `Out` on a `Block`), so that the device takes
// the bus's storage once per block; `process(_: inout Block)` is the same for one voice.
//
// Not ported (out of this port's scope): `DrumOutput`, `render_split` and the `Out`/`Sink` split path
// (the per-instrument outputs), and `Voice::retire` with the player's `Retired`.

/// `dbl_10153640`: 2^-15, the int16 scale folded into the gain (0x1001E2CD). (`SCALE`; the frame
/// has a `scale` of its own)
fileprivate let int16Scale = Double(bitPattern: 0x3F00_0000_0000_0000)
/// `flt_1015364C` (and the immediate `0x3300D959` at 0x1001E7E2): a gain below it ends a SIMPLE,
/// FILTER or DUAL voice. (`SILENT`)
public let drumSilent = Float(bitPattern: 0x3300_D959)  // 3e-8
/// `flt_10153648`, `flt_101536A8`, `flt_10153710`, `flt_10153768`: the multiplier while held.
/// (`HELD`)
fileprivate let held: Float = 1.0

/// An `fstp dword`: the Double value rounded to Float. (drums.rs `st`)
@inline(__always)
fileprivate func st(_ x: Double) -> Float {
    Float(x)
}

/// `out[i] = f32(out[i] + x)`: the voice's term `x` in f64 added to the stored f32 (the x87 `fadd`
/// then `fstp dword`). An IEEE sum does not depend on the operand order. (`Out::add` on a
/// `Block`)
@inline(__always)
fileprivate func add(_ out: UnsafeMutableBufferPointer<Float>, _ i: Int, _ x: Double) {
    out[i] = st(Double(out[i]) + x)
}

/// Sample `i` of `d`, or 0 past the end (the original reads on into its padding and beyond;
/// with the built-in samples and the shipped tables every read stays inside the padding). (`at`)
@inline(__always)
fileprivate func at(_ d: UnsafeBufferPointer<Int16>, _ i: Int) -> Double {
    i < d.count ? Double(d[i]) : 0
}

/// A mod change (`setSamples`): the voice's sample goes into `r`, so the voice keeps nothing,
/// which changes no output: an inactive voice reads no sample, and every trigger of the 808 and
/// the 909 passes one. (`Voice::retire`)
@inline(__always)
func retire(_ sample: inout Sample?, _ r: inout Retired) {
    if let s = sample.take(), let back = r.keepSample(s) {
        // no room: keep it (it is freed when the voice is next triggered)
        sample = back
    }
}

/// The part every class shares (the `SIMPLE_VOICE` fields). (drums.rs `Voice`)
public struct DrumVoice: Equatable, Sendable {
    /// `+4`: the sample; a trigger without one keeps the last.
    public var sample: Sample? = nil
    /// `+8`: an inactive voice adds nothing.
    public var active = false
    /// `+0xC`: the read position (in samples) of the next block.
    public var pos = 0
    /// `+0x10`: the frames left; the voice ends when it reaches 0 or less.
    public var left: Int32 = 0
    /// `+0x14`: the blocks the gain is held (multiplier 1.0).
    public var hold: UInt32 = 0
    /// `+0x18`: the gain (the DUAL voice's `g1`).
    public var g: Float = 0
    /// `+0x1C`: the gain multiplier per pair (the DUAL voice's applies to `g2`).
    public var m: Float = 0

    public init() {}

    /// `sub_1001E2B4(sample, gain, m, hold)`: a non-null sample replaces the voice's; with a
    /// sample the voice restarts at its first frame with `g = f32(gain * 2^-15)`. (`trigger`)
    public mutating func trigger(_ sample: Sample?, _ gain: Float, _ m: Float, _ hold: UInt32) {
        if let sample {
            self.sample = sample
        }
        guard let s = self.sample else { return }
        self.hold = hold
        self.m = m
        g = st(Double(gain) * int16Scale)
        pos = 0
        // `sub_1000AA80`: the frame count, `CWaveSample+0x4C`
        left = Int32(truncatingIfNeeded: s.frames)
        active = true
    }

    /// Slot 1, 0x1001EB30 (every class): inactive, gain 0. (`silence`)
    public mutating func silence() {
        active = false
        g = 0.0
    }

    /// The block's multiplier: 1.0 while held (one hold block used), else `m`. (`mult`)
    @inline(__always)
    mutating func mult() -> Double {
        if hold != 0 {
            hold -= 1
            return Double(held)
        }
        return Double(m)
    }

    /// The block end shared by SIMPLE and FILTER: the gain test on the unrounded gain (`fcom` with
    /// the f32 3e-8), the f32 store, then the sample advances by 64 frames. (`end_block`)
    @inline(__always)
    mutating func endBlock(_ g: Double) {
        if g < Double(drumSilent) {
            active = false
        }
        self.g = st(g)
        advance()
    }

    /// Not in the original (task-200): the voice's output peak for a full-scale sample,
    /// `g * 2^15` (the gain with the int16 scale taken out again). (`peak`)
    public func peak() -> Double {
        Double(g) / int16Scale
    }

    /// (`advance`)
    @inline(__always)
    mutating func advance() {
        pos += 64
        left -= 64
        if left <= 0 {
            active = false
        }
    }
}

/// One drum voice of any class, as the machine's audio renders it. (drums.rs `VoiceMut`)
public protocol VoiceMut {
    /// The voice adds one block into `out` (64 samples).
    mutating func process(_ out: UnsafeMutableBufferPointer<Float>)
    /// Slot 1 on the voice.
    mutating func silence()
}

extension VoiceMut {
    /// `process` into a block.
    public mutating func process(_ out: inout Block) {
        out.withUnsafeMutableBufferPointer { process($0) }
    }
}

/// The padded audio of `s`, empty without a sample, to `body`. (`padded`)
@inline(__always)
fileprivate func withPadded<R>(_ s: Sample?, _ body: (UnsafeBufferPointer<Int16>) -> R) -> R {
    guard let s else { return body(UnsafeBufferPointer(start: nil, count: 0)) }
    return s.data.withUnsafeBufferPointer(body)
}

/// `SIMPLE_VOICE` (process 0x1001E300): `out += g*s`. (drums.rs `Simple`)
public struct SimpleVoice: VoiceMut, Equatable, Sendable {
    public var v = DrumVoice()

    /// `Voice::retire` on the voice's sample. (`retire`)
    public mutating func retire(_ r: inout Retired) {
        RBEngine.retire(&v.sample, &r)
    }

    public init() {}

    public mutating func trigger(_ sample: Sample?, _ gain: Float, _ m: Float, _ hold: UInt32) {
        v.trigger(sample, gain, m, hold)
    }

    /// `sub_1001E3C0`: sets the hold count (the 808's closed hi-hat clears it on all five SIMPLE
    /// voices). (`set_hold`)
    public mutating func setHold(_ hold: UInt32) {
        v.hold = hold
    }

    /// `sub_1001E3D0`: sets the multiplier (the 909's closed hi-hat chokes the open one with
    /// 0.996). (`set_m`)
    public mutating func setM(_ m: Float) {
        v.m = m
    }

    public mutating func silence() {
        v.silence()
    }

    /// Not in the original (task-200): active, with a peak at or above `audible`.
    public func isAudible() -> Bool {
        v.active && v.peak() >= audible
    }

    public mutating func process(_ out: UnsafeMutableBufferPointer<Float>) {
        if !v.active {
            return
        }
        let mult = v.mult()
        var g = Double(v.g)
        let p = v.pos
        withPadded(v.sample) { d in
            for k in 0..<32 {
                let (i, j) = (2 * k, 2 * k + 1)
                let g2 = g * mult
                let s1 = at(d, p + j)
                let s0 = at(d, p + i)
                add(out, j, s1 * g)
                add(out, i, g * s0)
                g = g2
            }
        }
        v.endBlock(g)
    }
}

/// `FILTER_VOICE` (process 0x1001E4D0, ctor 0x1001E3E0): a one-pole low-pass, `y = y*c + g*s`,
/// `out += y`. `+0x20` is `c`, `+0x24` is `y`. (drums.rs `Filter`)
public struct FilterVoice: VoiceMut, Equatable, Sendable {
    public var v = DrumVoice()

    /// `Voice::retire` on the voice's sample. (`retire`)
    public mutating func retire(_ r: inout Retired) {
        RBEngine.retire(&v.sample, &r)
    }
    public var c: Float = 0
    public var y: Float = 0

    public init() {}

    /// `sub_1001E5C0(sample, gain, m, hold, c)`: the SIMPLE trigger, then `y = 0` and the
    /// coefficient.
    public mutating func trigger(
        _ sample: Sample?, _ gain: Float, _ m: Float, _ hold: UInt32, _ c: Float
    ) {
        v.trigger(sample, gain, m, hold)
        y = 0.0
        self.c = c
    }

    /// `sub_1001E3D0`: sets the multiplier (the 808 bass drum fades its other voice with it).
    /// (`set_m`)
    public mutating func setM(_ m: Float) {
        v.m = m
    }

    public mutating func silence() {
        v.silence()
    }

    /// Not in the original (task-200): active, with a peak at or above `audible`; the peak is the
    /// gain's over the one-pole's DC gain `1 / (1 - c)` (the gain itself when `c >= 1`).
    public func isAudible() -> Bool {
        let c = Double(self.c)
        let peak = c < 1.0 ? v.peak() / (1.0 - c) : v.peak()
        return v.active && peak >= audible
    }

    public mutating func process(_ out: UnsafeMutableBufferPointer<Float>) {
        if !v.active {
            return
        }
        let mult = v.mult()
        var g = Double(v.g)
        var y = Double(self.y)
        let c = Double(self.c)
        let p = v.pos
        withPadded(v.sample) { d in
            for k in 0..<32 {
                let (i, j) = (2 * k, 2 * k + 1)
                let yc = y * c
                let g2 = g * mult
                let s1g = at(d, p + j) * g
                let y0 = yc + g * at(d, p + i)
                let cy0 = c * y0
                add(out, i, y0)
                let y1 = cy0 + s1g
                add(out, j, y1)
                y = y1
                g = g2
            }
        }
        self.y = st(y)
        v.endBlock(g)
    }
}

/// `DUAL_VOICE` (process 0x1001E700, trigger 0x1001E820): two samples, `out += g1*(A + g2*B)`.
/// `g1` (`+0x18`) stays constant; the multiplier and the hold apply to `g2` (`+0x24`). `+0x20` is
/// B's read position, `+0x28` B's sample. It ends when the shorter sample does, or at once when
/// `g1` is below 3e-8. (drums.rs `Dual`)
public struct DualVoice: VoiceMut, Equatable, Sendable {
    public var v = DrumVoice()

    /// `Voice::retire` on both samples. (`retire`)
    public mutating func retire(_ r: inout Retired) {
        RBEngine.retire(&v.sample, &r)
        RBEngine.retire(&b, &r)
    }
    public var b: Sample? = nil
    public var bPos = 0
    public var g2: Float = 0

    public init() {}

    /// `sub_1001E820(a, gain, m, hold, b, g2)`: the SIMPLE trigger with A, then B (a non-null one
    /// replaces the voice's) restarts with `g2` as given, and the frames left become
    /// `min(len A, len B)`.
    public mutating func trigger(
        _ a: Sample?, _ gain: Float, _ m: Float, _ hold: UInt32, _ b: Sample?, _ g2: Float
    ) {
        v.trigger(a, gain, m, hold)
        if let b {
            self.b = b
        }
        guard let bs = self.b else { return }
        self.g2 = g2
        bPos = 0
        let la = v.sample.map { Int32(truncatingIfNeeded: $0.frames) } ?? 0
        let lb = Int32(truncatingIfNeeded: bs.frames)
        // 0x1001E883: `cmp lenA, lenB; jl` takes A's length, else B's
        v.left = la < lb ? la : lb
        v.active = true
    }

    public mutating func silence() {
        v.silence()
    }

    /// Not in the original (task-200): active, with a peak `g1 * (1 + g2)` at or above `audible`.
    public func isAudible() -> Bool {
        v.active && v.peak() * (1.0 + Double(g2)) >= audible
    }

    public mutating func process(_ out: UnsafeMutableBufferPointer<Float>) {
        if !v.active {
            return
        }
        let mult = v.mult()
        let g1 = Double(v.g)
        var g2 = Double(self.g2)
        let (pa, pb) = (v.pos, bPos)
        withPadded(v.sample) { da in
            withPadded(b) { db in
                for k in 0..<32 {
                    let (i, j) = (2 * k, 2 * k + 1)
                    let g2n = g2 * mult
                    let x0 = (at(da, pa + i) + at(db, pb + i) * g2) * g1
                    add(out, i, x0)
                    let x1 = (g2 * at(db, pb + j) + at(da, pa + j)) * g1
                    add(out, j, x1)
                    g2 = g2n
                }
            }
        }
        self.g2 = st(g2)
        // 0x1001E7E2: the integer compare of g1's bits (stored back unchanged)
        if Int32(bitPattern: v.g.bitPattern) < Int32(bitPattern: drumSilent.bitPattern) {
            v.active = false
        }
        bPos += 64
        v.advance()
    }
}

/// `PITCHED_VOICE` (process 0x1001E9A0, trigger 0x1001EAD0): the sample resampled with a 24.8
/// fixed-point phase and integer linear interpolation, `s = i16(a + ((f*(b - a)) >> 8))`. `+0x24`
/// is the step, `+0x28` the phase, `+0x2C` the end (`frames << 8`). It ends when the phase passes
/// the end; the gain is not tested. (drums.rs `Pitched`)
public struct PitchedVoice: VoiceMut, Equatable, Sendable {
    public var v = DrumVoice()

    /// `Voice::retire` on the voice's sample. (`retire`)
    public mutating func retire(_ r: inout Retired) {
        RBEngine.retire(&v.sample, &r)
    }
    public var step: UInt32 = 0
    public var phase: UInt32 = 0
    public var end: UInt32 = 0

    public init() {}

    /// `sub_1001EAD0(sample, gain, m, hold, step)`.
    public mutating func trigger(
        _ sample: Sample?, _ gain: Float, _ m: Float, _ hold: UInt32, _ step: UInt32
    ) {
        v.trigger(sample, gain, m, hold)
        self.step = step
        phase = 0
        // the frame count of the sample argument (`mov ecx, ebp` at 0x1001EB17)
        let frames = sample.map { UInt32(truncatingIfNeeded: $0.frames) } ?? 0
        end = frames << 8
    }

    public mutating func silence() {
        v.silence()
    }

    /// Not in the original (task-200): active, with a peak at or above `audible`.
    public func isAudible() -> Bool {
        v.active && v.peak() >= audible
    }

    /// (`sample_at`)
    @inline(__always)
    static func sampleAt(_ d: UnsafeBufferPointer<Int16>, _ phase: UInt32) -> Double {
        let f = Int32(phase & 0xFF)
        let i = Int(phase >> 8)
        let a = i < d.count ? Int32(d[i]) : 0
        let b = i + 1 < d.count ? Int32(d[i + 1]) : 0
        return Double(Int16(truncatingIfNeeded: a &+ ((f &* (b &- a)) >> 8)))
    }

    public mutating func process(_ out: UnsafeMutableBufferPointer<Float>) {
        if !v.active {
            return
        }
        let mult = v.mult()
        var g = Double(v.g)
        var ph = phase
        let step = self.step
        withPadded(v.sample) { d in
            for k in 0..<32 {
                let (i, j) = (2 * k, 2 * k + 1)
                let s0 = PitchedVoice.sampleAt(d, ph)
                ph = ph &+ step
                add(out, i, s0 * g)
                let g2 = g * mult
                let s1 = PitchedVoice.sampleAt(d, ph)
                add(out, j, g * s1)
                ph = ph &+ step
                g = g2
            }
        }
        v.g = st(g)
        phase = ph
        if ph > end {
            v.active = false
        }
    }
}
