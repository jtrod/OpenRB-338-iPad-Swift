// Rust's numeric conversions that Swift spells differently. The engine follows the numerics rules
// of crates/orb-engine/src/lib.rs (Docs/initial_investigation.md section 4): compute in Double,
// round to Float where the original stores a float, never fuse a multiply and an add, and convert
// a float to an integer by truncation.
//
// Every float-to-integer conversion of the engine is Rust's `as i64` (from `f64`, or from `f32`),
// followed by integer narrowings (`as i32`, `as u8`, ...), which Swift writes as
// `init(truncatingIfNeeded:)`. Rust's `as i64` truncates toward zero, saturates at the bounds
// (the infinities included), and gives 0 for NaN; Swift's `Int64(x)` traps on all three, so the
// engine uses `asI64` instead.

/// Rust's `x as i64` for an `f64`.
@inline(__always)
public func asI64(_ x: Double) -> Int64 {
    if x.isNaN {
        return 0
    }
    // 2^63 is exact in Double; every Double below it truncates into range.
    if x >= 9_223_372_036_854_775_808.0 {
        return .max
    }
    if x <= -9_223_372_036_854_775_808.0 {
        return .min
    }
    return Int64(x)
}

/// Rust's `x as i64` for an `f32`.
@inline(__always)
public func asI64(_ x: Float) -> Int64 {
    asI64(Double(x))
}
