// Rust's `as i64` from floats (the Rust reference's documented
// semantics: truncation toward zero, saturation, NaN to 0).

import Testing
@testable import RBEngine
import RBTestKit

@Suite struct NumericsTests {
    @Test func truncationTowardZero() {
        #expect(asI64(2.9) == 2)
        #expect(asI64(-2.9) == -2)
        #expect(asI64(0.999_999) == 0)
        #expect(asI64(-0.0) == 0)
        #expect(asI64(Float(1023.75)) == 1023)
        #expect(asI64(Float(-0.5)) == 0)
    }

    @Test func boundsSaturate() {
        #expect(asI64(9.3e18) == .max)
        #expect(asI64(-9.3e18) == .min)
        #expect(asI64(9_223_372_036_854_775_808.0) == .max)  // 2^63
        #expect(asI64(-9_223_372_036_854_775_808.0) == .min)  // -2^63, exactly in range
        #expect(asI64(9_223_372_036_854_774_784.0) == 9_223_372_036_854_774_784)  // 2^63 - 1024
        #expect(asI64(Float.greatestFiniteMagnitude) == .max)
        #expect(asI64(-Float.greatestFiniteMagnitude) == .min)
    }

    @Test func infinitiesAndNaN() {
        #expect(asI64(Double.infinity) == .max)
        #expect(asI64(-Double.infinity) == .min)
        #expect(asI64(Double.nan) == 0)
        #expect(asI64(Float.infinity) == .max)
        #expect(asI64(-Float.nan) == 0)
    }

    @Test func narrowingAsRustDoes() {
        // `x as i64 as u8` and `as i16`: the integer narrowings wrap
        #expect(UInt8(truncatingIfNeeded: asI64(300.7)) == 44)
        #expect(Int16(truncatingIfNeeded: asI64(-40_000.2)) == 25_536)
        #expect(Int32(truncatingIfNeeded: asI64(Double.infinity)) == -1)
    }
}
