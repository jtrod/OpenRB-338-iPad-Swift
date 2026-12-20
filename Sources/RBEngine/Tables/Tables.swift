// The engine's lookup tables (Docs/initial_investigation.md sections 4, 6, 7, 8 and 10 item 4).
// Follows crates/orb-engine/src/tables/mod.rs.
//
// The original builds these at run time, in constructors and static initializers of
// ReBirth.dll; every function here follows its builder instruction by instruction: the same
// operand order, Double arithmetic (the x87 runs at 53-bit precision), a Float rounding exactly
// where the builder stores a float, and truncation where it converts to an integer. The
// transcendentals (x87 `fcos`, `fsin`, `f2xm1`/`fscale` for `exp`, and the CRT `pow` at
// 0x1002DDF0) are the system's `cos`, `sin`, `exp` and `pow` (the Rust code uses the `libm`
// crate;). Every generated table is bit-identical to the original's
// (Float bits), checked against dumps of the running DLL by the tests, and every Float store
// lies far from a rounding midpoint (the test `storeMargins`), so the tables do not hinge on the
// last ulp of the math library.
//
// The static tables, which the original keeps as initialized data, are in Data.swift.
//
// The Double and Float constants below are the builders' operands. A `c_xxxxxxxx` constant is
// data at that address; the others are immediates of `mov` instructions, with their addresses in
// their docs.
//
// Swift: a table of entries of several floats is an array of SIMD vectors (`pan[a][b]` is
// `SIMD2(L, R)`, a filter entry `SIMD4(c0, c1, c2, c3)` or `SIMD3(c0, c1, c2)`), where Rust has
// nested fixed-size arrays.

import Foundation

/// Where a test records the Float stores of the builders (Rust: `#[cfg(test)]` in `st`).
enum TableStores {
    @TaskLocal static var record: (@Sendable (Double) -> Void)?
}

/// An `fstp dword`: the Double value rounded to Float. Tests record how close it came to a Float
/// rounding midpoint. (mod.rs `st`)
@inline(__always)
fileprivate func st(_ x: Double) -> Float {
    if let r = TableStores.record {
        r(x)
    }
    return Float(x)
}

/// A level, send or amount knob value 0..127 mapped to a gain. (`LevelCurve`, 128 entries)
public typealias LevelCurve = [Float]
/// `pan[a][b] = (L, R)` for level `a` and pan `b`. (`PanTable`, 128 x 128)
public typealias PanTable = [[SIMD2<Float>]]
/// The TB-303 phase increment per sample, indexed by `pitch >> 4`. (`PitchTable`, 6144)
public typealias PitchTable = [Float]
/// The TB-303 filter `filt[reso >> 4][cutoff] = (c0, c1, c2, c3)`. (`Tb303Filter`, 8 x 1024)
public typealias Tb303Filter = [[SIMD4<Float>]]
/// A PCF filter `[res >> 4][env] = (c0, c1, c2)`. (`PcfFilter`, 8 x 512)
public typealias PcfFilter = [[SIMD3<Float>]]
/// The distortion waveshaper `w[shape >> 2][x]`. (`DistShaper`, 32 x 256)
public typealias DistShaper = [[Float]]

/// A 2-pole cutoff smoother `y = (a*y1 + x*g) - b2*y2`, built by a static initializer.
public struct Smoother: Equatable, Sendable {
    public var b2: Float
    public var a: Float
    public var g: Float
}

/// Every computed table, built once. Shared by reference, as Rust shares an `Arc<Tables>`.
public final class Tables: Sendable {
    public let level: LevelCurve
    public let pan: PanTable
    public let tb303Pitch: PitchTable
    public let tb303Filter: Tb303Filter
    public let pcfLowpass: PcfFilter
    public let pcfBandpass: PcfFilter
    public let distShaper: DistShaper
    public let tr808TomStep: [UInt16]
    public let tr909TomStep: [UInt16]
    public let tr909Decay: [Float]
    public let tb303Smoother: Smoother
    public let pcfSmoother: Smoother

    public init() {
        let level = levelCurve()
        pan = panTable(level)
        self.level = level
        tb303Pitch = RBEngine.tb303Pitch()
        tb303Filter = RBEngine.tb303Filter()
        pcfLowpass = RBEngine.pcfLowpass()
        pcfBandpass = RBEngine.pcfBandpass()
        distShaper = RBEngine.distShaper()
        tr808TomStep = RBEngine.tr808TomStep()
        tr909TomStep = RBEngine.tr909TomStep()
        tr909Decay = RBEngine.tr909Decay()
        tb303Smoother = RBEngine.tb303Smoother()
        pcfSmoother = RBEngine.pcfSmoother()
    }

    /// The TB-303 phase increment at pitch index `i` (`pitch >> 4`), as both glides load it
    /// (`mov eax, flt_10125364[eax*4]` at 0x10024037 and 0x1002499E, no bound; task-335,
    /// `docs/original_bugs.md` OB-28). Past the pitch table's 6144 entries the load reads FILT,
    /// which the DLL keeps right after it (0x1012B364 = 0x10125364 + 4*6144) and builds in every
    /// 303 ctor, so it holds before any note; it is read flat, as the memory lies. Past FILT
    /// (index 38912 and up) and for a wrapped index, memory the port does not know or a fault:
    /// 0.0, a deviation [G], as the Rust code has it. (mod.rs `Tables::tb303_inc`)
    public func tb303Inc(_ i: UInt32) -> Float {
        let i = Int(i)
        if i < tb303Pitch.count {
            return tb303Pitch[i]
        }
        // FILT flattened: [8][1024][4]
        let j = i - tb303Pitch.count
        if j >= 8 * 1024 * 4 {
            return 0.0
        }
        return tb303Filter[j / 4096][(j / 4) % 1024][j % 4]
    }
}

// ------------------------------------------------------------------ level curve and pan

/// `T[127] = 1` (0x100046B4).
let tTop: Float = 1.0

/// The level curve `T`, `sub_100046B0` (song ctor, guard `byte_100E0128`; at 0x10054550):
/// `T[i] = f32(T[i+1] - step*T[i+1])` for i = 126 down to 1, `T[0] = 0`. (mod.rs `level_curve`)
public func levelCurve() -> LevelCurve {
    var t = [Float](repeating: 0.0, count: 128)
    t[127] = tTop
    let step = Double(levelStep)
    for i in stride(from: 126, through: 1, by: -1) {
        let next = Double(t[i + 1])
        t[i] = st(next - step * next)
    }
    t[0] = 0.0
    return t
}

/// `PAN[a][b]`, `sub_100046B0` (at 0x10034550): with `d = b - 64` and `q = d*d >> 5`,
/// `L = T[d > 0 ? clamp(a - q, 0, 127) : a]` and `R = T[d < 0 ? clamp(a - q, 0, 127) : a]`
/// (`sub_10004660` is the clamp). (mod.rs `pan_table`)
public func panTable(_ t: LevelCurve) -> PanTable {
    var pan = PanTable(repeating: [SIMD2<Float>](repeating: .zero, count: 128), count: 128)
    for a in Int32(0)..<128 {
        for b in Int32(0)..<128 {
            let d = b - 64
            let q = (d * d) >> 5
            let cut = Int(min(max(a - q, 0), 127))
            let l = d > 0 ? cut : Int(a)
            let r = d < 0 ? cut : Int(a)
            pan[Int(a)][Int(b)] = SIMD2(t[l], t[r])
        }
    }
    return pan
}

// ------------------------------------------------------------------ TB-303

/// `pow(2.0, 1/12)`: 2.0 high dword at 0x10023A8E, 1/12 at 0x10023A93 (low) / 0x10023A9B (high).
let pitchSemiExp = Double(bitPattern: 0x3FB5_5555_5555_5555)
let c_10153A90: Double = 1.0
let c_10153A98: Double = 55.0
let c_10153A80: Double = 2.0
/// 1/44100.
let c_10153AB0 = Double(bitPattern: 0x3EF7_C6F8_C751_F177)
/// `pow(2.0, 1/768)`: 1/768 at 0x10023AF0 (low) / 0x10023B02 (high).
let pitchStepExp = Double(bitPattern: 0x3F55_5555_5555_5555)
/// 3072.0, high dword at 0x10023B0E.
let pitchOrigin: Double = 3072.0

/// The TB-303 pitch table, 303 ctor `sub_10023920` (guard `byte_10124704`; at 0x10125364):
/// `k = (((1*s)*(s*s))*55*2 * (1/44100)) / pow(p, 3072)` with `s = pow(2, 1/12)` (the cube by
/// the compiler's squaring loop) and `p = pow(2, 1/768)`, then `tab[i] = f32(pow(p, i) * k)`.
/// (mod.rs `tb303_pitch`)
public func tb303Pitch() -> PitchTable {
    let s = pow(2.0, pitchSemiExp)
    // exponent 3 by squaring (0x10023AC3..0x10023AE3): acc = 1*s, then acc *= s*s
    let cube = (c_10153A90 * s) * (s * s)
    let v18 = (cube * c_10153A98) * c_10153A80
    let p = pow(2.0, pitchStepExp)
    let k = (v18 * c_10153AB0) / pow(p, pitchOrigin)
    var tab = [Float](repeating: 0.0, count: 6144)
    for i in 0..<tab.count {
        tab[i] = st(pow(p, Double(i)) * k)
    }
    return tab
}

/// `pow(1602.0, 1/1023)`: 1602.0 at 0x100234BC (high) / 0x100234B7 (low), 1/1023 at
/// 0x100234C1 (low) / 0x100234C9 (high).
let filtSpan: Double = 1602.0
let filtSpanExp = Double(bitPattern: 0x3F50_0401_0040_1004)
/// 1023.0, high dword at 0x100234DA.
let filtTop: Double = 1023.0
/// f32 1.78 widened: 0x10023507 (low) / 0x10023513 (high); the same at 0x100172FB / 0x10017307
/// (PCF LP) and 0x100175AB / 0x100175B7 (PCF BP).
let qBase = Double(bitPattern: 0x3FFC_7AE1_4000_0000)
let c_101539C8: Double = 0.4
let c_101539D8: Double = 0.52
/// f32 1/7.
let c_10153A58 = Float(bitPattern: 0x3E12_4925)
let c_101539E0 = Double(bitPattern: 0x3FC5_5555_5555_5555)
let c_101539E8: Double = 0.5
let c_101539F0: Double = 0.6
let c_101539F8: Double = 128.0
let c_10153A00: Double = 1.0 / 1024.0
let c_10153A08: Double = 0.000125
let c_10153A10: Double = 0.3
let c_10153A5C: Float = 1.0
let c_10153A60: Float = 0.0
let c_10153A18: Double = 1.0
/// The decimal literal 6.283185308.
let c_10153A20 = Double(bitPattern: 0x4019_21FB_5452_4550)
let c_101539A8: Double = 1.0
/// -3.141592654.
let c_10153A28 = Double(bitPattern: 0xC009_21FB_5452_4550)
let c_10153A30: Double = 2.0
/// -6.283185308.
let c_10153A38 = Double(bitPattern: 0xC019_21FB_5452_4550)
let c_10153A40: Double = 0.85
let c_10153A48: Double = 0.15
let c_10153A64: Float = 4.0
let c_10153A68: Float = 3.0
let c_10153A50: Double = 0.8

/// The TB-303 filter table FILT, `sub_100234A0` (every 303 ctor, guard `byte_10124700`; at
/// 0x1012B364). See Docs/initial_investigation.md section 6.2 for the formula.
/// (mod.rs `tb303_filter`)
public func tb303Filter() -> Tb303Filter {
    let k = pow(filtSpan, filtSpanExp)
    let base = c_101539C8 / pow(k, filtTop)
    var tab = Tb303Filter(repeating: [SIMD4<Float>](repeating: .zero, count: 1024), count: 8)
    for r in 0..<8 {
        let rf = Double(r)
        let pm = pow(qBase, rf) * c_101539D8
        let t = rf * Double(c_10153A58)
        let m94 = rf * c_101539E0 + c_101539E8
        let aw = t * c_101539C8 + c_101539F0
        for i in 0..<1024 {
            let fi = Double(i)
            let w = (pow(k, fi) * base) * aw
            let u = (fi * c_101539F8) * c_10153A00
            var q = ((((u * fi) * c_101539F8) * c_10153A00) * c_10153A08) - c_10153A10
            if q > Double(c_10153A5C) {
                q = Double(c_10153A5C)
            }
            if q < Double(c_10153A60) {
                q = Double(c_10153A60)
            }
            let d = q * pm + (c_10153A18 - q) * m94
            let invD = c_101539A8 / d
            let cs = cos(w * c_10153A20)
            let e1 = exp((w * c_10153A28) * invD)
            let c0 = e1 * (cs * c_10153A30)
            let w2 = w * c_10153A38
            let c1 = exp(w2 * invD)
            let oneC0 = c_10153A18 - c0
            let c3 = exp((t * c_10153A40 + c_10153A48) * w2)
            let num = (c_10153A18 - c3) * (c1 + oneC0)
            let dq = d > Double(c_10153A64) ? Double(c_10153A68) : d
            let c2 = num / ((dq + Double(c_10153A5C)) * c_10153A50)
            tab[r][i] = SIMD4(st(c0), st(c1), st(c2), st(c3))
        }
    }
    return tab
}

/// The smoothers' angle w = f32 0.0628 widened (0x10153DE0, 0x10152490).
let smoothW = Double(bitPattern: 0x3FB0_15BF_8C18_0485)
/// -w/2 (0x10153DE8, 0x10152498).
let smoothHalfNegW = Double(bitPattern: 0xBFA0_15BF_8C18_0485)
/// 2.0 (0x10153DF0, 0x101524A0).
let smoothTwo: Double = 2.0
/// -w (0x10153DF8, 0x101524A8).
let smoothNegW = Double(bitPattern: 0xBFB0_15BF_8C18_0485)
/// 1.0 (0x10153E00, 0x101524B0).
let smoothOne: Double = 1.0

/// The static initializers `sub_10026BB0` (303, at 0x1012470C) and `sub_10017840` (PCF, at
/// 0x10100260) compute the same constants: `A = exp(-w/2) * (cos(w)*2)`, `b2 = exp(-w)`,
/// `g = (1 - A) + b2`, stored as f32 in the order b2, A, g. (mod.rs `smoother`)
func smoother() -> Smoother {
    let cs = cos(smoothW)
    let e1 = exp(smoothHalfNegW)
    let a = e1 * (cs * smoothTwo)
    let b2 = exp(smoothNegW)
    let g = (smoothOne - a) + b2
    // the stores in Rust's order: b2, a, g
    let sb2 = st(b2)
    let sa = st(a)
    let sg = st(g)
    return Smoother(b2: sb2, a: sa, g: sg)
}

/// The TB-303 cutoff smoother (`sub_10026BB0`, at 0x1012470C). (mod.rs `tb303_smoother`)
public func tb303Smoother() -> Smoother {
    smoother()
}

/// The PCF cutoff smoother (`sub_10017840`, at 0x10100260). (mod.rs `pcf_smoother`)
public func pcfSmoother() -> Smoother {
    smoother()
}

// ------------------------------------------------------------------ PCF

/// The PCF base `K` = 1.0145453214645386: 0x100172CE (low) / 0x100172D3 (high), and in the loop
/// 0x100173A1 / 0x100173AA; BP 0x1001757E / 0x10017583 and 0x10017651 / 0x1001765A.
let pcfK = Double(bitPattern: 0x3FF0_3B93_E000_0000)
/// 511.0, high dword at 0x100172DD (BP 0x1001758D).
let pcfTop: Double = 511.0

/// The constants of one PCF builder, in the order the builder reads them. (mod.rs `PcfConsts`)
struct PcfConsts {
    var c04: Double
    var c052: Double
    var c17: Float
    var c16: Double
    var c05: Double
    var c06: Double
    var c128: Double
    var c512: Double
    var cq: Double
    var c03: Double
    var oneF: Float
    var zeroF: Float
    var one: Double
    var twoPi: Double
    var oneD: Double
    var negPi: Double
    var two: Double
    var negTwoPi: Double
    var fourF: Float
    var threeF: Float
    var c08: Double
}

/// `sub_100172C4` (LP) data: 0x10152340, 0x10152350, 0x101523C0, 0x10152358, 0x10152360,
/// 0x10152368, 0x10152370, 0x10152378, 0x10152380, 0x10152388, 0x101523C4, 0x101523C8,
/// 0x10152390, 0x10152398, 0x10152328, 0x101523A0, 0x101523A8, 0x101523B0, 0x101523D0,
/// 0x101523D4, 0x101523B8. (mod.rs `PCF_LP`)
let pcfLP = PcfConsts(
    c04: 0.4, c052: 0.52, c17: Float(bitPattern: 0x3E12_4925),
    c16: Double(bitPattern: 0x3FC5_5555_5555_5555), c05: 0.5, c06: 0.6, c128: 128.0,
    c512: 1.0 / 512.0, cq: 0.000125, c03: 0.3, oneF: 1.0, zeroF: 0.0, one: 1.0,
    twoPi: Double(bitPattern: 0x4019_21FB_5452_4550), oneD: 1.0,
    negPi: Double(bitPattern: 0xC009_21FB_5452_4550), two: 2.0,
    negTwoPi: Double(bitPattern: 0xC019_21FB_5452_4550), fourF: 4.0, threeF: 3.0, c08: 0.8)
/// LP: `(c1 + (1 - c0)) * 2f` (0x101523CC).
let c_101523CC: Float = 2.0

/// `sub_10017574` (BP) data: 0x101523F0, 0x10152400, 0x10152478, 0x10152408, 0x10152410,
/// 0x10152418, 0x10152420, 0x10152428, 0x10152430, 0x10152438, 0x1015247C, 0x10152480,
/// 0x10152440, 0x10152448, 0x101523D8, 0x10152450, 0x10152458, 0x10152460, 0x10152488,
/// 0x10152484, 0x10152470. (mod.rs `PCF_BP`)
let pcfBP = PcfConsts(
    c04: 0.4, c052: 0.52, c17: Float(bitPattern: 0x3E12_4925),
    c16: Double(bitPattern: 0x3FC5_5555_5555_5555), c05: 0.5, c06: 0.6, c128: 128.0,
    c512: 1.0 / 512.0, cq: 0.000125, c03: 0.3, oneF: 1.0, zeroF: 0.0, one: 1.0,
    twoPi: Double(bitPattern: 0x4019_21FB_5452_4550), oneD: 1.0,
    negPi: Double(bitPattern: 0xC009_21FB_5452_4550), two: 2.0,
    negTwoPi: Double(bitPattern: 0xC019_21FB_5452_4550), fourF: 4.0, threeF: 3.0, c08: 0.8)
/// BP: `cos(W*pi)`, pi = 3.141592654 (0x10152468).
let c_10152468 = Double(bitPattern: 0x4009_21FB_5452_4550)

/// One PCF table; `c2` is the only difference between LP and BP. (mod.rs `pcf_filter`)
func pcfFilter(_ c: PcfConsts, bandpass: Bool) -> PcfFilter {
    let base = c.c04 / pow(pcfK, pcfTop)
    var tab = PcfFilter(repeating: [SIMD3<Float>](repeating: .zero, count: 512), count: 8)
    for r in 0..<8 {
        let rf = Double(r)
        let pm = pow(qBase, rf) * c.c052
        let t = rf * Double(c.c17)
        let m94 = rf * c.c16 + c.c05
        let aw = t * c.c04 + c.c06
        for i in 0..<512 {
            let fi = Double(i)
            let w = (pow(pcfK, fi) * base) * aw
            let u = (fi * c.c128) * c.c512
            var q = ((((u * fi) * c.c128) * c.c512) * c.cq) - c.c03
            if q > Double(c.oneF) {
                q = Double(c.oneF)
            }
            if q < Double(c.zeroF) {
                q = Double(c.zeroF)
            }
            let d = q * pm + (c.one - q) * m94
            let invD = c.oneD / d
            let cs = cos(w * c.twoPi)
            let e1 = exp((w * c.negPi) * invD)
            let c0 = e1 * (cs * c.two)
            let c1 = exp((w * c.negTwoPi) * invD)
            let num: Double
            if bandpass {
                // 0x10017789..0x100177A9: cos(W*pi) * sqrt((1f - c0) + c1) * 3f
                let cosPi = cos(w * c_10152468)
                num = (cosPi * ((Double(c.oneF) - c0) + c1).squareRoot()) * Double(c.threeF)
            } else {
                num = (c1 + (c.one - c0)) * Double(c_101523CC)
            }
            let dq = d > Double(c.fourF) ? Double(c.threeF) : d
            let c2 = num / ((dq + Double(c.oneF)) * c.c08)
            tab[r][i] = SIMD3(st(c0), st(c1), st(c2))
        }
    }
    return tab
}

/// The PCF low-pass table, `sub_100172C4` (PCF ctor `sub_10016490`, guard `byte_1010026C`; at
/// 0x1010C270). (mod.rs `pcf_lowpass`)
public func pcfLowpass() -> PcfFilter {
    pcfFilter(pcfLP, bandpass: false)
}

/// The PCF band-pass table, `sub_10017574` (same guard; at 0x10100270). (mod.rs `pcf_bandpass`)
public func pcfBandpass() -> PcfFilter {
    pcfFilter(pcfBP, bandpass: true)
}

// ------------------------------------------------------------------ distortion

let c_10151BFC: Float = 0.0
/// f32 1/961.
let c_10151C00 = Float(bitPattern: 0x3A88_642A)
/// f32 0.3926987648, pi/8 with pi cut short: not f32(pi/8) = 0x3EC90FDB.
let c_10151C04 = Float(bitPattern: 0x3EC9_0FD0)
/// f32 0.0030679591, pi/1024 cut the same way: not f32(pi/1024) = 0x3B490FDB.
let c_10151C08 = Float(bitPattern: 0x3B49_0FD0)
let c_10151C0C: Float = 256.0
let c_10151BE0: Double = 1.0
let c_10151BF0: Double = 1.0 / 128.0
let c_10151BE8: Double = 0.7

/// The distortion waveshaper W, `sub_10011210` (dist ctor, guard `byte_100D47A0`; at
/// 0x100D47A4). Per row t, with `inc = (t*t * (1/961)f) * (pi/8)f + (pi/1024)f` and `ph`, `y`
/// and `z` starting at 0 and advancing by `inc`, 1/128 and 1/128 (all f64) for e = 128..255:
/// `v = ((sin(ph)*256f)*(1 - y) + (y*z)*256f) * 0.7`, `W[t][e] = f32(v)`, then
/// `W[t][256 - e] = f32(-v)` (so `W[t][128]` is -0.0), and finally `W[t][0] = -W[t][255]`.
/// (mod.rs `dist_shaper`)
public func distShaper() -> DistShaper {
    var tab = DistShaper(repeating: [Float](repeating: 0.0, count: 256), count: 32)
    for t in 0..<32 {
        let tt = Double(t * t)
        let inc = (tt * Double(c_10151C00)) * Double(c_10151C04) + Double(c_10151C08)
        var ph = Double(c_10151BFC)
        var y = Double(c_10151BFC)
        var z = Double(c_10151BFC)
        for e in 128..<256 {
            let s = sin(ph) * Double(c_10151C0C)
            let v = ((s * (c_10151BE0 - y)) + ((y * z) * Double(c_10151C0C))) * c_10151BE8
            tab[t][e] = st(v)
            tab[t][256 - e] = st(-v)
            y += c_10151BF0
            z += c_10151BF0
            ph += inc
        }
        tab[t][0] = -tab[t][255]
    }
    return tab
}

// ------------------------------------------------------------------ drums

/// The tom step table of an 808 or 909 ctor: `k = 256 / s^64` with `s = pow(2, e)` raised by
/// the compiler's squaring loop, then `tab[i] = trunc(pow(pow(2, e), i) * k)` (truncating
/// `fistp`, the low 16 bits stored). (mod.rs `tom_step`)
func tomStep(_ e2: Double, _ one: Double, _ top: Double) -> [UInt16] {
    let s = pow(2.0, e2)
    // exponent 64 by squaring: s^2, s^4, ..., s^64, then acc = 1 * s^64
    var sq = s
    for _ in 0..<6 {
        sq = sq * sq
    }
    let acc = one * sq
    let k = top / acc
    let p = pow(2.0, e2)
    var tab = [UInt16](repeating: 0, count: 128)
    for i in 0..<128 {
        tab[i] = UInt16(truncatingIfNeeded: asI64(pow(p, Double(i)) * k))  // `as i64 as u16`
    }
    return tab
}

/// 808: `pow(2.0, 1/192)`, 2.0 high dword at 0x10027066, 1/192 at 0x1002706B (low) /
/// 0x10027073 (high); squaring count 64 at 0x10027093.
let t808Exp = Double(bitPattern: 0x3F75_5555_5555_5555)
let c_10153EA0: Double = 1.0
let c_10153EA8: Double = 256.0
/// 909: `pow(2.0, 1/144)`, 2.0 high dword at 0x1002A476, 1/144 at 0x1002A47B (low) /
/// 0x1002A483 (high); squaring count 64 at 0x1002A4A3.
let t909Exp = Double(bitPattern: 0x3F7C_71C7_1C71_C71C)
let c_101542A0: Double = 1.0
let c_101542B0: Double = 256.0

/// T808, the 808 ctor `sub_10026F70`, first instance (guard `word_1014CCD8`; at 0x1014CBD8).
///
/// `T808[64]` is `trunc(pow(s, 64) * (256 / s^64))`: it is 256 only because `pow` gives the
/// squared value bit for bit (the product is exactly 256.0); one ulp less would truncate to 255.
/// (mod.rs `tr808_tom_step`)
public func tr808TomStep() -> [UInt16] {
    tomStep(t808Exp, c_10153EA0, c_10153EA8)
}

/// T909, the 909 ctor `sub_1002A380`, first instance (guard `word_1014E68C`; at 0x1014E54C).
/// (mod.rs `tr909_tom_step`)
public func tr909TomStep() -> [UInt16] {
    tomStep(t909Exp, c_101542A0, c_101542B0)
}

let c_1015431C: Float = 1.0
let c_101542A8: Double = 2.5e-5

/// DT, the 909 ctor, the same block (at 0x1014E64C): `x = 1f`, then for i = 15 down to 0
/// `DT[i] = f32(x); x = x - 2.5e-5` with x kept in f64. (mod.rs `tr909_decay`)
public func tr909Decay() -> [Float] {
    var tab = [Float](repeating: 0.0, count: 16)
    var x = Double(c_1015431C)
    for i in stride(from: 15, through: 0, by: -1) {
        tab[i] = st(x)
        x -= c_101542A8
    }
    return tab
}
