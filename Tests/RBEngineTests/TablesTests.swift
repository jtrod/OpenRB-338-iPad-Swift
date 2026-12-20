// the generated tables against the original's run-time dumps
// (Fixtures/tables, from rbhost `--dump-tables`). Follows crates/orb-engine/src/tables/tests.rs;
// the tests of the static tables and builder constants against ReBirth.dll's bytes need the CD
// image and are not ported.

import Foundation
import Testing
@testable import RBEngine
import RBTestKit


func tableFixture(_ name: String) -> [UInt8] {
    let url = engineRepoRoot.appendingPathComponent("Fixtures/tables").appendingPathComponent(name)
    return [UInt8](try! Data(contentsOf: url))
}

func fixtureF32(_ name: String) -> [UInt32] {
    let b = tableFixture(name)
    precondition(b.count % 4 == 0, "\(name): length")
    return stride(from: 0, to: b.count, by: 4).map {
        UInt32(b[$0]) | UInt32(b[$0 + 1]) << 8 | UInt32(b[$0 + 2]) << 16 | UInt32(b[$0 + 3]) << 24
    }
}

func fixtureU16(_ name: String) -> [UInt16] {
    let b = tableFixture(name)
    precondition(b.count % 2 == 0, "\(name): length")
    return stride(from: 0, to: b.count, by: 2).map { UInt16(b[$0]) | UInt16(b[$0 + 1]) << 8 }
}

/// `got` equals the dump bit for bit; on a mismatch, the count, the first entries and the
/// largest difference in ulps. (tests.rs `assert_f32`)
func expectF32(_ name: String, _ got: [Float], sourceLocation: SourceLocation = #_sourceLocation) {
    let want = fixtureF32(name)
    #expect(got.count == want.count, "\(name): length", sourceLocation: sourceLocation)
    let bad = zip(got, want).enumerated().filter { $0.1.0.bitPattern != $0.1.1 }
        .map { ($0.0, $0.1.0.bitPattern, $0.1.1) }
    let maxUlps = bad.map { abs(Int64($0.1) - Int64($0.2)) }.max() ?? 0
    #expect(
        bad.isEmpty,
        "\(name): \(bad.count) of \(got.count) entries differ, up to \(maxUlps) ulps; first: \(bad.prefix(8))",
        sourceLocation: sourceLocation)
}

func flat2(_ t: [[SIMD2<Float>]]) -> [Float] { t.flatMap { $0.flatMap { [$0.x, $0.y] } } }
func flat3(_ t: [[SIMD3<Float>]]) -> [Float] { t.flatMap { $0.flatMap { [$0.x, $0.y, $0.z] } } }
func flat4(_ t: [[SIMD4<Float>]]) -> [Float] { t.flatMap { $0.flatMap { [$0.x, $0.y, $0.z, $0.w] } } }

/// The smallest distance, in Double ulps, of a Float store's value from a Float rounding
/// midpoint. (tests.rs `MARGIN`, `record_store`)
final class MarginRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var margin = Double.infinity

    func record(_ x: Double) {
        if x == 0.0 || !x.isFinite {
            return
        }
        let r = Float(x)
        let a = abs(x)
        let ra = abs(r)
        // the Float neighbor of r on x's side, then the midpoint between them (exact in Double)
        let nb = a > Double(ra) ? Float(bitPattern: ra.bitPattern + 1) : Float(bitPattern: ra.bitPattern - 1)
        let mid = (Double(ra) + Double(nb)) / 2.0
        let ulp = Double(bitPattern: a.bitPattern + 1) - a
        let m = abs(a - mid) / ulp
        lock.withLock { margin = min(margin, m) }
    }

    func take() -> Double {
        lock.withLock {
            defer { margin = .infinity }
            return margin
        }
    }
}

@Suite struct TablesTests {
    /// The rounding margin of every generator's Float stores: a math library that is off by
    /// fewer Double ulps than this (before error growth through the formula) cannot change a
    /// stored Float. (tests.rs `store_margins`)
    @Test func storeMargins() {
        let rec = MarginRecorder()
        let builds: [(String, () -> Void)] = [
            ("t", { _ = levelCurve() }),
            ("pitch303", { _ = tb303Pitch() }),
            ("filt303", { _ = tb303Filter() }),
            ("pcf_lp", { _ = pcfLowpass() }),
            ("pcf_bp", { _ = pcfBandpass() }),
            ("dist_w", { _ = distShaper() }),
            ("dt909", { _ = tr909Decay() }),
            ("smooth303", { _ = tb303Smoother() }),
            ("smooth_pcf", { _ = pcfSmoother() }),
        ]
        var all = Double.infinity
        var report: [String] = []
        TableStores.$record.withValue({ rec.record($0) }) {
            for (name, build) in builds {
                build()
                let m = rec.take()
                report.append("\(name) \(m)")
                all = min(all, m)
            }
        }
        print("store margins (f64 ulps): \(report.joined(separator: ", "))")
        #expect(all >= 1358.0, "min margin \(all): \(report)")
    }

    @Test func levelCurveMatchesDump() {
        let t = levelCurve()
        expectF32("t.bin", t)
        #expect(t[127] == 1.0)
        #expect(t[0] == 0.0)
    }

    @Test func panMatchesDump() {
        let t = levelCurve()
        let pan = panTable(t)
        expectF32("pan.bin", flat2(pan))
        // the asymmetric law: b = 0 silences R, b = 127 leaves L = T[a - 124]
        #expect(pan[127][0] == SIMD2(t[127], t[0]))
        #expect(pan[127][127] == SIMD2(t[127 - 124], t[127]))
    }

    @Test func tb303PitchMatchesDump() {
        let p = tb303Pitch()
        expectF32("pitch303.bin", p)
        // index 3072 is C2, 65.4 Hz (the phase runs from -1 to 1)
        #expect(abs(Double(p[3072]) * 22050.0 - 65.406) < 0.001)
    }

    @Test func tb303FilterMatchesDump() {
        expectF32("filt303.bin", flat4(tb303Filter()))
    }

    @Test func pcfMatchesDump() {
        expectF32("pcf_lp.bin", flat3(pcfLowpass()))
        expectF32("pcf_bp.bin", flat3(pcfBandpass()))
    }

    @Test func distShaperMatchesDump() {
        let w = distShaper()
        expectF32("dist_w.bin", w.flatMap { $0 })
        #expect(w[0][128].bitPattern == 0x8000_0000, "W[t][128] is -0.0")
    }

    @Test func drumTablesMatchDump() {
        #expect(tr808TomStep() == fixtureU16("t808.bin"))
        #expect(tr909TomStep() == fixtureU16("t909.bin"))
        expectF32("dt909.bin", tr909Decay())
        #expect(tr808TomStep()[64] == 256)
        #expect(tr909TomStep()[0] == 188)
    }

    @Test func smoothersMatchDump() {
        for (name, s) in [("smooth303.bin", tb303Smoother()), ("smooth_pcf.bin", pcfSmoother())] {
            expectF32(name, [s.b2, s.a, s.g])
        }
    }

    @Test func tablesNewBuildsEverything() {
        let t = Tables()
        #expect(t.pan[64][64] == SIMD2(t.level[64], t.level[64]))
        #expect(t.tb303Filter[7][1023] == tb303Filter()[7][1023])
        // past the pitch table, the increment reads FILT flat; past FILT, 0
        #expect(t.tb303Inc(6144) == t.tb303Filter[0][0].x)
        #expect(t.tb303Inc(6144 + 4 * 1024 + 5) == t.tb303Filter[1][1].y)
        #expect(t.tb303Inc(6144 + 8 * 1024 * 4) == 0.0)
        #expect(t.tb303Inc(UInt32.max) == 0.0)
    }

    /// The static tables have the shapes of data.rs.
    @Test func staticTableShapes() {
        #expect(tb303Tune.count == 32)
        #expect(distGrid.count == 5 && distGrid.allSatisfy { $0.count == 5 })
        #expect(pcfDecay.count == 16 && pcfLengths.count == 55 && pcfResolutions.count == 55)
        #expect(pcfSteps.count == 55 && pcfSteps.allSatisfy { $0.count == 32 })
        #expect(pcfData.count == 4336)
        #expect(tr808SdSample.count == 5 && tr808SdNoiseSeq.count == 32 && tr808SdNoiseSample.count == 4)
        #expect(tr808Tone.count == 8 && tr808Decay.count == 16)
        #expect(tr909SdSample.count == 5 && tr909SdNoiseSeq.count == 32 && tr909SdNoiseSample.count == 4)
        #expect(tr909BdAttack.count == 8)
    }
}
