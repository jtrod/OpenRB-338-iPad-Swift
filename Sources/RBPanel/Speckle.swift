// the speckle of the plates and the wood, which Apple's
// SVG renderer leaves out (it ignores `feTurbulence`), drawn by the app over the part.
//
// `Turbulence` follows resvg 0.45.1's `filter/turbulence.rs` (the SVG 1.1 reference
// algorithm, the renderer the Rust app draws its art with), with its order of arithmetic, and
// `speckle_overlay` follows what resvg does with the parts' filter chain:
// `feTurbulence type="fractalNoise"` (then `multiply_alpha`), `feColorMatrix` on demultiplied
// pixels (`filter/mod.rs` `apply_color_matrix`, `filter/color_matrix.rs`), and
// `feComposite operator="in"` with the element's own opaque rectangle, drawn with the element's
// opacity inside its clip. The speckle elements and their filters are read once from the SVG
// fixtures into `speckle.tsv` (SpeckleTests checks the table against the fixtures).

import Foundation

// ---- resvg's turbulence ---------------------------------------------------------------------

private let RAND_M: Int32 = 2147483647  // 2**31 - 1
private let RAND_A: Int32 = 16807  // 7**5; primitive root of m
private let RAND_Q: Int32 = 127773  // m / a
private let RAND_R: Int32 = 2836  // m % a
private let B_SIZE = 0x100
private let B_SIZE_32: Int32 = 0x100
private let B_LEN = B_SIZE + B_SIZE + 2
private let BM: Int32 = 0xff
private let PERLIN_N: Int32 = 0x1000

struct StitchInfo {
    /// How much to subtract to wrap for stitching.
    var width: Int32
    var height: Int32
    /// Minimum value to wrap.
    var wrap_x: Int32
    var wrap_y: Int32
}

/// resvg's lattice selector and gradients, held in buffers for the inner loop.
final class NoiseTables: @unchecked Sendable {
    // Safe to share: written once in init, then only read.
    let lattice_selector: UnsafeMutableBufferPointer<Int>
    /// `gradient[k][i][j]` at `(k * B_LEN + i) * 2 + j`.
    let gradient: UnsafeMutableBufferPointer<Double>

    init(_ lattice_selector: [Int], _ gradient: [Double]) {
        self.lattice_selector = .allocate(capacity: lattice_selector.count)
        _ = self.lattice_selector.initialize(from: lattice_selector)
        self.gradient = .allocate(capacity: gradient.count)
        _ = self.gradient.initialize(from: gradient)
    }

    deinit {
        lattice_selector.deallocate()
        gradient.deallocate()
    }
}

/// The noise of one seed: resvg's lattice selector and gradients (`init`).
public struct Turbulence: Sendable {
    let tables: NoiseTables

    public init(seed: Int32) {
        var seed = seed
        var lattice_selector = [Int](repeating: 0, count: B_LEN)
        var gradient = [Double](repeating: 0, count: 4 * B_LEN * 2)
        func g(_ k: Int, _ i: Int, _ j: Int) -> Int { (k * B_LEN + i) * 2 + j }

        if seed <= 0 {
            seed = -seed % (RAND_M - 1) + 1
        }
        if seed > RAND_M - 1 {
            seed = RAND_M - 1
        }
        for k in 0..<4 {
            for i in 0..<B_SIZE {
                lattice_selector[i] = i
                for j in 0..<2 {
                    seed = random(seed)
                    gradient[g(k, i, j)] =
                        Double((seed % (B_SIZE_32 + B_SIZE_32)) - B_SIZE_32) / Double(B_SIZE_32)
                }
                let s = (gradient[g(k, i, 0)] * gradient[g(k, i, 0)]
                    + gradient[g(k, i, 1)] * gradient[g(k, i, 1)]).squareRoot()
                gradient[g(k, i, 0)] /= s
                gradient[g(k, i, 1)] /= s
            }
        }
        for i in stride(from: B_SIZE - 1, through: 1, by: -1) {
            let k = lattice_selector[i]
            seed = random(seed)
            let j = Int(seed % B_SIZE_32)
            lattice_selector[i] = lattice_selector[j]
            lattice_selector[j] = k
        }
        for i in 0..<B_SIZE + 2 {
            lattice_selector[B_SIZE + i] = lattice_selector[i]
            for k in 0..<4 {
                for j in 0..<2 {
                    gradient[g(k, B_SIZE + i, j)] = gradient[g(k, i, j)]
                }
            }
        }
        tables = NoiseTables(lattice_selector, gradient)
    }

    /// The tables as a plain value for the inner loop, valid while `self` lives.
    var noise: Noise {
        Noise(lattice_selector: UnsafeBufferPointer(tables.lattice_selector),
              gradient: UnsafeBufferPointer(tables.gradient))
    }
}

/// resvg's noise functions over a seed's tables, held as bare buffers so that the inner loop
/// touches no reference count (they are shared by every core).
struct Noise {
    let lattice_selector: UnsafeBufferPointer<Int>
    let gradient: UnsafeBufferPointer<Double>

    /// resvg's `turbulence`: the noise sum of `color_channel` at `(x, y)`; `tile_*` are the
    /// pixel and the region's size in pixels, as resvg passes them.
    func turbulence(
        _ color_channel: Int, _ x: Double, _ y: Double, _ tile_x: Double, _ tile_y: Double,
        _ tile_width: Double, _ tile_height: Double, _ base_freq_x: Double,
        _ base_freq_y: Double, _ num_octaves: Int, _ fractal_sum: Bool, _ do_stitching: Bool
    ) -> Double {
        var x = x
        var y = y
        var base_freq_x = base_freq_x
        var base_freq_y = base_freq_y
        // Adjust the base frequencies if necessary for stitching.
        var stitch: StitchInfo?
        if do_stitching {
            if base_freq_x != 0 {
                let lo_freq = (tile_width * base_freq_x).rounded(.down) / tile_width
                let hi_freq = (tile_width * base_freq_x).rounded(.up) / tile_width
                base_freq_x = base_freq_x / lo_freq < hi_freq / base_freq_x ? lo_freq : hi_freq
            }
            if base_freq_y != 0 {
                let lo_freq = (tile_height * base_freq_y).rounded(.down) / tile_height
                let hi_freq = (tile_height * base_freq_y).rounded(.up) / tile_height
                base_freq_y = base_freq_y / lo_freq < hi_freq / base_freq_y ? lo_freq : hi_freq
            }
            // Set up initial stitch values.
            let width = Int32(tile_width * base_freq_x + 0.5)
            let height = Int32(tile_height * base_freq_y + 0.5)
            let wrap_x = Int32(tile_x * base_freq_x + Double(PERLIN_N) + Double(width))
            let wrap_y = Int32(tile_y * base_freq_y + Double(PERLIN_N) + Double(height))
            stitch = StitchInfo(width: width, height: height, wrap_x: wrap_x, wrap_y: wrap_y)
        }
        var sum = 0.0
        x *= base_freq_x
        y *= base_freq_y
        var ratio = 1.0
        for _ in 0..<num_octaves {
            if fractal_sum {
                sum += noise2(color_channel, x, y, stitch) / ratio
            } else {
                sum += abs(noise2(color_channel, x, y, stitch)) / ratio
            }
            x *= 2.0
            y *= 2.0
            ratio *= 2.0
            if var s = stitch {
                // Update stitch values. Subtracting PerlinN before the multiplication and
                // adding it afterward simplifies to subtracting it once.
                s.width *= 2
                s.wrap_x = 2 * s.wrap_x - PERLIN_N
                s.height *= 2
                s.wrap_y = 2 * s.wrap_y - PERLIN_N
                stitch = s
            }
        }
        return sum
    }

    func noise2(_ color_channel: Int, _ x: Double, _ y: Double, _ stitch_info: StitchInfo?)
        -> Double
    {
        var t = x + Double(PERLIN_N)
        var bx0 = Int32(t)
        var bx1 = bx0 + 1
        let rx0 = t - Double(Int64(t))
        let rx1 = rx0 - 1.0
        t = y + Double(PERLIN_N)
        var by0 = Int32(t)
        var by1 = by0 + 1
        let ry0 = t - Double(Int64(t))
        let ry1 = ry0 - 1.0
        // If stitching, adjust lattice points accordingly.
        if let info = stitch_info {
            if bx0 >= info.wrap_x { bx0 -= info.width }
            if bx1 >= info.wrap_x { bx1 -= info.width }
            if by0 >= info.wrap_y { by0 -= info.height }
            if by1 >= info.wrap_y { by1 -= info.height }
        }
        bx0 &= BM
        bx1 &= BM
        by0 &= BM
        by1 &= BM
        let i = lattice_selector[Int(bx0)]
        let j = lattice_selector[Int(bx1)]
        let b00 = lattice_selector[i + Int(by0)]
        let b10 = lattice_selector[j + Int(by0)]
        let b01 = lattice_selector[i + Int(by1)]
        let b11 = lattice_selector[j + Int(by1)]
        let sx = s_curve(rx0)
        let sy = s_curve(ry0)
        let base = color_channel * B_LEN
        var q = (base + b00) * 2
        var u = rx0 * gradient[q] + ry0 * gradient[q + 1]
        q = (base + b10) * 2
        var v = rx1 * gradient[q] + ry0 * gradient[q + 1]
        let a = lerp(sx, u, v)
        q = (base + b01) * 2
        u = rx0 * gradient[q] + ry1 * gradient[q + 1]
        q = (base + b11) * 2
        v = rx1 * gradient[q] + ry1 * gradient[q + 1]
        let b = lerp(sx, u, v)
        return lerp(sy, a, b)
    }

    /// One channel of resvg's `apply` at pixel `(x, y)` of a `width` x `height` region, as the
    /// byte it stores: `offset_*` is the region's offset, `s*` the canvas scale.
    func channel_byte(
        _ channel: Int, _ x: Int, _ y: Int, _ width: Int, _ height: Int,
        _ offset_x: Double, _ offset_y: Double, _ sx: Double, _ sy: Double,
        _ f: NoiseParams
    ) -> UInt8 {
        let (tx, ty) = ((Double(x) + offset_x) / sx, (Double(y) + offset_y) / sy)
        var n = turbulence(
            channel, tx, ty, Double(x), Double(y), Double(width), Double(height), f.freq_x,
            f.freq_y, f.octaves, true, f.stitch)
        // fractal noise
        n = (n * 255.0 + 255.0) / 2.0
        return UInt8(f32_bound(0.0, Float(n), 255.0) + 0.5)
    }
}

/// A filter's turbulence parameters as resvg passes them: usvg keeps the base frequency as an
/// f32, which resvg widens (`fe.base_frequency_x().get() as f64`).
struct NoiseParams {
    var freq_x: Double
    var freq_y: Double
    var octaves: Int
    var stitch: Bool

    init(_ f: SpeckleFilter) {
        freq_x = Double(Float(f.freq_x))
        freq_y = Double(Float(f.freq_y))
        octaves = f.octaves
        stitch = f.stitch
    }
}

private func random(_ seed: Int32) -> Int32 {
    var result = RAND_A &* (seed % RAND_Q) &- RAND_R &* (seed / RAND_Q)
    if result <= 0 {
        result += RAND_M
    }
    return result
}

@inline(__always) private func s_curve(_ t: Double) -> Double { t * t * (3.0 - 2.0 * t) }

@inline(__always) private func lerp(_ t: Double, _ a: Double, _ b: Double) -> Double {
    a + t * (b - a)
}

private func f32_bound(_ lo: Float, _ v: Float, _ hi: Float) -> Float { max(lo, min(v, hi)) }

/// Rust's `f32 as u8`: truncation, saturating, NaN 0.
private func as_u8(_ v: Float) -> UInt8 {
    v.isNaN ? 0 : v <= 0 ? 0 : v >= 255 ? 255 : UInt8(v)
}

// ---- the parts' speckle ---------------------------------------------------------------------

/// A speckle filter: `feTurbulence type="fractalNoise"` and the `feColorMatrix` after it, of
/// which only the constant color and the alpha row matter (the parts' matrices).
public struct SpeckleFilter: Equatable, Sendable {
    public var freq_x: Double
    public var freq_y: Double
    public var octaves: Int
    public var seed: Int32
    public var stitch: Bool
    /// The matrix's color: the constant column of its first three rows (0 or 1).
    public var color: (Float, Float, Float)
    /// The matrix's alpha row: R, G, B, A and the constant.
    public var alpha: [Float]

    public static func == (a: SpeckleFilter, b: SpeckleFilter) -> Bool {
        a.freq_x == b.freq_x && a.freq_y == b.freq_y && a.octaves == b.octaves
            && a.seed == b.seed && a.stitch == b.stitch && a.color == b.color
            && a.alpha == b.alpha
    }
}

/// A rectangle in a part's units (its viewBox), with a corner radius.
public struct SpeckleRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var rx: Double
}

/// One speckled element of a part: a rectangle filled through a filter, or with a pattern tile
/// drawn through one, at an opacity, inside a clip.
public struct SpeckleOp: Equatable, Sendable {
    public var part: String
    public var filter: SpeckleFilter
    /// The element's rectangle in its own user space.
    public var rect: SpeckleRect
    /// Its user space's offset in the part (the groups' translations).
    public var tx: Double
    public var ty: Double
    public var opacity: Double
    /// The clip, in the part's units (nil: none).
    public var clip: SpeckleRect?
    /// A pattern tile's size (`patternUnits="userSpaceOnUse"`, from the user space's origin),
    /// whose one rectangle the filter fills; nil: the element itself is filtered.
    public var tile: (Double, Double)?

    public static func == (a: SpeckleOp, b: SpeckleOp) -> Bool {
        a.part == b.part && a.filter == b.filter && a.rect == b.rect && a.tx == b.tx
            && a.ty == b.ty && a.opacity == b.opacity && a.clip == b.clip
            && a.tile?.0 == b.tile?.0 && a.tile?.1 == b.tile?.1
    }
}

public enum Speckle {
    /// The table's columns.
    public static let header = [
        "part", "x", "y", "w", "h", "rx", "tx", "ty", "opacity", "clip", "tile", "freq_x",
        "freq_y", "octaves", "seed", "stitch", "color", "alpha",
    ].joined(separator: "\t")

    /// `ops` as the table's text.
    public static func table(_ ops: [SpeckleOp]) -> String {
        func n(_ v: Double) -> String {
            v == v.rounded() && abs(v) < 1e9 ? String(Int(v)) : String(v)
        }
        func nf(_ v: Float) -> String {
            v == v.rounded() ? String(Int(v)) : String(v)
        }
        func r(_ c: SpeckleRect?) -> String {
            guard let c else { return "-" }
            return [c.x, c.y, c.w, c.h, c.rx].map(n).joined(separator: " ")
        }
        var lines = [header]
        for o in ops {
            let f = o.filter
            lines.append([
                o.part, n(o.rect.x), n(o.rect.y), n(o.rect.w), n(o.rect.h), n(o.rect.rx),
                n(o.tx), n(o.ty), n(o.opacity), r(o.clip),
                o.tile.map { "\(n($0.0)) \(n($0.1))" } ?? "-", n(f.freq_x), n(f.freq_y),
                String(f.octaves), String(f.seed), f.stitch ? "1" : "0",
                [f.color.0, f.color.1, f.color.2].map(nf).joined(separator: " "),
                f.alpha.map(nf).joined(separator: " "),
            ].joined(separator: "\t"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The ops of a table's text.
    public static func parse(_ text: String) -> [SpeckleOp] {
        text.split(separator: "\n").dropFirst().map { line in
            let c = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let d = { (i: Int) in Double(c[i])! }
            let nums = { (s: String) in s.split(separator: " ").map { Double($0)! } }
            let rect = { (s: String) -> SpeckleRect? in
                if s == "-" { return nil }
                let v = nums(s)
                return SpeckleRect(x: v[0], y: v[1], w: v[2], h: v[3], rx: v[4])
            }
            let col = nums(c[16]).map(Float.init)
            return SpeckleOp(
                part: c[0], filter: SpeckleFilter(
                    freq_x: d(11), freq_y: d(12), octaves: Int(c[13])!, seed: Int32(c[14])!,
                    stitch: c[15] == "1", color: (col[0], col[1], col[2]),
                    alpha: nums(c[17]).map(Float.init)),
                rect: SpeckleRect(x: d(1), y: d(2), w: d(3), h: d(4), rx: d(5)), tx: d(6),
                ty: d(7), opacity: d(8), clip: rect(c[9]),
                tile: c[10] == "-" ? nil : { let t = nums(c[10]); return (t[0], t[1]) }())
        }
    }

    /// The table of the fixtures (`Resources/speckle.tsv`).
    public static let embedded: [SpeckleOp] = {
        let url = Bundle.module.url(forResource: "speckle", withExtension: "tsv")!
        return parse(try! String(contentsOf: url, encoding: .utf8))
    }()

    /// The speckled parts the panel draws (its plates and the wood). Each is split in two in
    /// the catalog, at its speckle: the part itself, which ends with its speckle elements
    /// (hidden there: Apple's renderer would paint them as plain rectangles), and
    /// `over_name(part)`, the rest of its elements. The app draws the part, its speckle over
    /// it, then its over-part. The other speckled parts are not split: `desk_tile` is
    /// only speckle (the app draws its speckle as the desk around the panel), and `panel`,
    /// `about_plate` and `bg_transport_plugin` are not drawn on the iPad.
    public static let split: Set<String> = {
        let bg = Set(LAYOUT_ROWS.compactMap { c in c.kind == "bg" ? c.part : nil })
        return Set(embedded.map(\.part)).intersection(bg)
    }()

    /// The over-part of the split part `name`.
    public static func over_name(_ name: String) -> String {
        name + "_over"
    }

    /// The ops of the part `name`, in drawing order.
    public static func ops(_ name: String, _ all: [SpeckleOp] = embedded) -> [SpeckleOp] {
        all.filter { $0.part == name }
    }
}

/// The filter's output alpha at one pixel, as resvg computes it: the turbulence's channels as
/// bytes, premultiplied by its alpha (`multiply_alpha`), demultiplied for the color matrix
/// (`demultiply_alpha`), and the matrix's alpha row in resvg's order (`color_matrix.rs`), to a
/// byte (`from_normalized`).
@inline(__always)
private func filter_alpha(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ alpha: UInt8,
                          _ m: (Float, Float, Float, Float, Float)) -> UInt8 {
    let a = Float(alpha) / 255.0
    @inline(__always) func normalized(_ c: UInt8) -> Float {
        let pre = UInt8(Float(c) * a + 0.5)
        return Float(as_u8(Float(pre) / a + 0.5)) / 255.0
    }
    let new_a = normalized(r) * m.0 + normalized(g) * m.1 + normalized(b) * m.2 + a * m.3 + m.4
    return UInt8(f32_bound(0.0, new_a, 1.0) * 255.0)
}

/// The filter's alpha over a `width` x `height` region whose offset is `(ox, oy)` at `scale`.
/// Only the channels the alpha row reads are made: a channel of weight 0 adds +0 either way.
func filter_region(_ f: SpeckleFilter, _ width: Int, _ height: Int, _ ox: Double,
                   _ oy: Double, _ scale: Double) -> [UInt8] {
    let t = Turbulence(seed: f.seed)
    let m = (f.alpha[0], f.alpha[1], f.alpha[2], f.alpha[3], f.alpha[4])
    let used = (m.0 != 0, m.1 != 0, m.2 != 0)
    let params = NoiseParams(f)
    return withExtendedLifetime(t) {
        let noise = t.noise
        return [UInt8](unsafeUninitializedCapacity: width * height) { out, count in
            let base = out.baseAddress!
            rows(height) { y in
                for x in 0..<width {
                    func ch(_ c: Int) -> UInt8 {
                        noise.channel_byte(c, x, y, width, height, ox, oy, scale, scale, params)
                    }
                    base[y * width + x] = filter_alpha(
                        used.0 ? ch(0) : 0, used.1 ? ch(1) : 0, used.2 ? ch(2) : 0, ch(3), m)
                }
            }
            count = width * height
        }
    }
}

/// Whether the pixel center `(px, py)` (part units) is in `r`, its corners rounded.
private func inside(_ r: SpeckleRect, _ px: Double, _ py: Double) -> Bool {
    guard px >= r.x, py >= r.y, px < r.x + r.w, py < r.y + r.h else { return false }
    let k = min(r.rx, r.w / 2, r.h / 2)
    if k <= 0 { return true }
    let cx = min(max(px, r.x + k), r.x + r.w - k)
    let cy = min(max(py, r.y + k), r.y + r.h - k)
    return (px - cx) * (px - cx) + (py - cy) * (py - cy) <= k * k
}

/// The speckle of a part drawn alone at `scale` pixels per unit: premultiplied RGBA, `width` x
/// `height` pixels with the part's viewBox origin `(vx, vy)` at the top left, to draw over the
/// part (source over). Nil when the part has no speckle.
public func speckle_overlay(_ ops: [SpeckleOp], _ vx: Double, _ vy: Double, _ width: Int,
                            _ height: Int, _ scale: Double) -> [UInt8]? {
    if ops.isEmpty {
        return nil
    }
    let out = UnsafeMutableBufferPointer<Float>.allocate(capacity: width * height * 4)
    out.initialize(repeating: 0)
    defer { out.deallocate() }
    for op in ops {
        // the canvas transform of the element's user space: scale, then its offset
        let ctx = (op.tx - vx) * scale
        let cty = (op.ty - vy) * scale
        let alpha: @Sendable (Int, Int) -> UInt8
        let x0, y0, x1, y1: Int
        // the element's box in canvas pixels, rounded out (resvg's region)
        x0 = max(0, Int(((op.rect.x) * scale + ctx).rounded(.down)))
        y0 = max(0, Int(((op.rect.y) * scale + cty).rounded(.down)))
        x1 = min(width, Int(((op.rect.x + op.rect.w) * scale + ctx).rounded(.up)))
        y1 = min(height, Int(((op.rect.y + op.rect.h) * scale + cty).rounded(.up)))
        if x1 <= x0 || y1 <= y0 { continue }
        if let (tw, th) = op.tile {
            // the tile drawn alone at the scale (region at its origin), then repeated from the
            // user space's origin, sampled at the nearest pixel
            let n = max(1, Int((tw * scale).rounded()))
            let m = max(1, Int((th * scale).rounded()))
            let tile = tile_cache.get(op.filter, n, m, scale)
            alpha = { x, y in
                let ux = (Double(x) + 0.5 - ctx) / scale
                let uy = (Double(y) + 0.5 - cty) / scale
                var i = Int(((ux.truncatingRemainder(dividingBy: tw) + tw)
                    .truncatingRemainder(dividingBy: tw)) / tw * Double(n))
                var j = Int(((uy.truncatingRemainder(dividingBy: th) + th)
                    .truncatingRemainder(dividingBy: th)) / th * Double(m))
                i = min(i, n - 1)
                j = min(j, m - 1)
                return tile[j * n + i]
            }
        } else {
            // offset: the region's position less the canvas translation (resvg's
            // `apply_turbulence`)
            let w = x1 - x0
            let region = filter_region(op.filter, w, y1 - y0, Double(x0) - ctx,
                                       Double(y0) - cty, scale)
            alpha = { x, y in region[(y - y0) * w + (x - x0)] }
        }
        let (cr, cg, cb) = op.filter.color
        let own = SpeckleRect(x: op.rect.x + op.tx, y: op.rect.y + op.ty, w: op.rect.w,
                              h: op.rect.h, rx: op.rect.rx)
        let out = out
        rows(y1 - y0) { row in
            let y = y0 + row
            for x in x0..<x1 {
                let px = Double(x) + 0.5
                let py = Double(y) + 0.5
                // the element's own rectangle (the composite "in") and the clip, in part units
                let ux = px / scale + vx
                let uy = py / scale + vy
                if !inside(own, ux, uy) {
                    continue
                }
                if let c = op.clip, !inside(c, ux, uy) {
                    continue
                }
                let a = Float(alpha(x, y)) / 255.0 * Float(op.opacity)
                if a == 0 { continue }
                let i = (y * width + x) * 4
                out[i] = cr * a + out[i] * (1 - a)
                out[i + 1] = cg * a + out[i + 1] * (1 - a)
                out[i + 2] = cb * a + out[i + 2] * (1 - a)
                out[i + 3] = a + out[i + 3] * (1 - a)
            }
        }
    }
    return out.map { UInt8(max(0, min(255, $0 * 255 + 0.5))) }
}

/// `body` for each row of `count`, on every core, in bands of a few rows.
private func rows(_ count: Int, _ body: (Int) -> Void) {
    let band = 8
    // Safe: every caller's body writes only its own rows, and reads what no row writes.
    nonisolated(unsafe) let body = body
    DispatchQueue.concurrentPerform(iterations: (count + band - 1) / band) { b in
        for y in b * band..<min(count, (b + 1) * band) {
            body(y)
        }
    }
}

/// The grain tiles, by filter and size: every plate uses the same two.
final class TileCache: @unchecked Sendable {
    // Safe to share: every access holds the lock.
    private let lock = NSLock()
    private var tiles: [String: [UInt8]] = [:]

    func get(_ f: SpeckleFilter, _ n: Int, _ m: Int, _ scale: Double) -> [UInt8] {
        let key = "\(f.seed) \(f.freq_x) \(f.freq_y) \(f.octaves) \(f.alpha) \(n) \(m) \(scale)"
        lock.lock()
        if let t = tiles[key] {
            lock.unlock()
            return t
        }
        lock.unlock()
        let t = filter_region(f, n, m, 0, 0, scale)
        lock.lock()
        tiles[key] = t
        lock.unlock()
        return t
    }
}

let tile_cache = TileCache()

/// The speckle of each part of `parts` (name, viewBox origin, pixel size) at `scale`, by
/// name (none for a part with no speckle). Each part is made on every core.
public func speckle_overlays(_ parts: [(String, Double, Double, Int, Int)], _ scale: Double,
                             _ all: [SpeckleOp] = Speckle.embedded) -> [String: [UInt8]] {
    var out: [String: [UInt8]] = [:]
    for (name, vx, vy, w, h) in parts {
        out[name] = speckle_overlay(Speckle.ops(name, all), vx, vy, w, h, scale)
    }
    return out
}
