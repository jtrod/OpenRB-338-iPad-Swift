// The small types that stand for egui's in the port of crates/orb-ui: a point and a size in panel units, and Rust's saturating float-to-integer casts.
//
// Numbers. orb-ui's `f32` is `Float` here and its `i32` and `usize` are `Int`: the panel's
// numbers are small (positions 0..=1000, panel units 0..=624), so no `i32` arithmetic of the
// panel wraps. Rust's `as` from a float to an integer truncates toward zero and saturates
// (NaN is 0), where Swift's conversion traps: `asI32` and `asUsize` are Rust's casts.

/// egui's `Pos2`: a point in panel units.
public struct Pos2: Equatable, Sendable {
    public var x: Float
    public var y: Float

    public init(_ x: Float, _ y: Float) {
        self.x = x
        self.y = y
    }
}

/// egui's `Vec2`: a size in panel units.
public struct Vec2: Equatable, Sendable {
    public var x: Float
    public var y: Float

    public init(_ x: Float, _ y: Float) {
        self.x = x
        self.y = y
    }
}

/// Rust's `f as i32`: toward zero, saturating at `Int32`'s bounds, NaN as 0.
@inline(__always)
func asI32(_ f: Float) -> Int {
    if f.isNaN { return 0 }
    if f >= 2_147_483_647 { return Int(Int32.max) }
    if f <= -2_147_483_648 { return Int(Int32.min) }
    return Int(f.rounded(.towardZero))
}

/// Rust's `f as usize`: toward zero, negatives and NaN as 0.
@inline(__always)
func asUsize(_ f: Float) -> Int {
    if f.isNaN || f <= 0 { return 0 }
    return Int(f.rounded(.towardZero))
}

/// Rust's half-open `(lo..hi).contains(&v)`.
@inline(__always)
func inRange(_ v: Float, _ lo: Float, _ hi: Float) -> Bool {
    lo <= v && v < hi
}
