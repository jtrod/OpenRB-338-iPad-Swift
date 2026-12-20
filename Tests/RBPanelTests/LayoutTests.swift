// the 5 unit tests of crates/orb-ui/src/layout.rs and the table
// check of crates/orb-ui/src/skin/table.rs (`rows_and_params`), under their names.
//
// The Rust tests compare the table with the art generator (crates/orb-ui-art), which is not
// ported: its numbers that they read are copied below as `Art` (parts.rs and layout.rs of
// orb-ui-art at the Rust repo's commit 4b3c400), and the parts' sizes are read from the SVG
// fixtures' viewBoxes, as `PartSet::from_svgs` reads them.

import Testing
@testable import RBPanel

/// orb-ui-art's numbers that layout.rs's tests read.
private enum Art {
    static let LOGO_X: Float = 474.0
    static let LOGO_Y: Float = 1.0
    static let LOGO_W: Float = 134.0
    static let LOGO_H: Float = 48.0
    static let NAMES_808 = ["AC", "BD", "SD", "LT", "MT", "HT", "RS", "CP", "CB", "CY", "OH", "CH"]
    static let UPPER_808 = ["LC", "MC", "HC", "CL", "MA"]
    static let LEGEND_808: (Float, Float, Float, Float) = (11.6, 72.6, 17.8, 9.2)
    static let UPPER_CHIP_808: (Float, Float, Float, Float) = (78.6, 44.4, 17.8, 8.8)
    static let MOD_PICTURE: (Float, Float, Float) = (4.2, 3.7, 76.0)
    static let NAMES_909 = ["AC", "BD", "SD", "LT", "MT", "HT", "RS", "CP", "CH", "OH", "CC", "RC"]
    static let GR_COLORS = ["g", "g", "g", "y", "y", "y", "r", "r", "r"]

    static func chip_909(_ i: Int) -> (Float, Float, Float) {
        switch i {
        case 0: return (6.4, 18.4, 15.6)
        case 1...5:
            let x: Float = 26.8 + 42.0 * Float(i - 1)
            return (x, 39.6, x + 19.8)
        default:
            let x: Float = 236.8 + 42.0 * Float((i - 6) / 2)
            return i % 2 == 0 ? (x, 19.8, x + 10.6) : (x + 19.8, 19.8, x + 29.4)
        }
    }

    static func led_909(_ i: Int) -> (Float, Float) {
        switch i {
        case 0: return (10.0, 53.8)
        case 1...5: return (28.4 + 42.0 * Float(i - 1) + 3.6, 78.3)
        default:
            let x: Float = 238.4 + 42.0 * Float((i - 6) / 2)
            return (i % 2 == 0 ? x + 3.6 : x + 32.8, 78.3)
        }
    }

    /// layout.rs's `backgrounds`: each section's background at its origin, and the wordmark.
    static let backgrounds: [(String, Float, Float)] = {
        var v: [(String, Float, Float)] = [
            ("wood_left", 0, 0), ("wood_right", 608, 0), ("bg_transport", 16, 0),
            ("logo", LOGO_X, LOGO_Y),
        ]
        for r in 0..<4 {
            v.append(("bg_pattern_\(r + 1)", 16, 50 + 115 * Float(r)))
            v.append((r == 0 ? "focus_on" : "focus_off", 86, 50 + 115 * Float(r)))
        }
        v.append(("bg_tb303", 90, 50))
        v.append(("bg_tb303", 90, 165))
        v.append(("bg_tr808", 90, 280))
        v.append(("bg_tr909", 90, 395))
        for c in 0..<4 {
            v.append(("bg_mixer_\(c + 1)", 456, 50 + 115 * Float(c)))
        }
        v += [
            ("bg_master", 526, 50), ("bg_pcf", 526, 148), ("bg_delay", 526, 259),
            ("bg_dist", 526, 352), ("bg_comp", 526, 417),
        ]
        return v
    }()

    /// layout.rs's `foregrounds`: FG_TR808 and FG_PCF at their sections' origins.
    static let foregrounds: [(String, Float, Float)] = [
        ("fg_tr808", 90 + 78, 280 + 44), ("fg_pcf", 526 + 4, 148 + 103),
    ]
}

private func rows() -> [Ctl] {
    try! parse(LAYOUT_TSV)
}

private func sorted(_ v: [(String, Float, Float)]) -> [(String, Float, Float)] {
    v.sorted { a, b in
        if a.0 != b.0 { return a.0 < b.0 }
        if a.1 != b.1 { return a.1 < b.1 }
        return a.2 < b.2
    }
}

private func same(_ a: [(String, Float, Float)], _ b: [(String, Float, Float)]) -> Bool {
    a.elementsEqual(b) { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }
}

@Suite struct LayoutTests {
    @Test func layout_has_every_control() {
        let c = controls()
        // 348 before task-179, which added each 303's rest LED
        #expect(c.count == 350)
        #expect(c.allSatisfy { $0.w > 0 && $0.h > 0 })
        let play = c.first { $0.id == "transport.play" }!
        #expect((play.x, play.y, play.w, play.h) == (112.0, 21.0, 32.0, 25.0))
        #expect(play.family() == "btn_play_")
        #expect(play.name() == "play")
    }

    /// The backgrounds the modern skin draws, the foregrounds and the focus bars are the art
    /// generator's places, the parts' sizes.
    @Test func backgrounds_match_the_art_generator() throws {
        let parts = try PartSet.from_svgs(Fixtures.svgs())
        let size = { (name: String) -> (Float, Float) in
            let p = parts.part(name)!
            return (p.w, p.h)
        }
        let rows = rows()
        let want = sorted(Art.backgrounds.filter { !$0.0.hasPrefix("focus_") })
        let got = sorted(rows.filter { $0.kind == "bg" || $0.kind == "logo" }.map { r in
            #expect(size(r.part) == (r.w, r.h), "\(r.id)")
            return (r.part, r.x, r.y)
        })
        #expect(same(got, want))
        let fg = rows.filter { $0.kind == "fg" }.map { r in
            #expect(size(r.part) == (r.w, r.h), "\(r.id)")
            return (r.part, r.x, r.y)
        }
        #expect(same(fg, Art.foregrounds))
        let bars = rows.filter { $0.kind == "focus" }.map { [$0.x, $0.y, $0.w, $0.h] }
        let wantBars = (0..<4).map { r in [86.0, 50.0 + 115.0 * Float(r), 4.0, 115.0] as [Float] }
        #expect(bars == wantBars)
        // the drum machines' origins are their backgrounds'
        let bg = { (id: String) in rows.first { $0.id == id }.map { [$0.x, $0.y] } }
        #expect(bg("tr808.bg") == [TR808_ORIGIN.0, TR808_ORIGIN.1])
        #expect(bg("tr909.bg") == [TR909_ORIGIN.0, TR909_ORIGIN.1])
    }

    /// The rows' focus areas: x 16..526, y 50 + 115 r (`sub_42ADBB`).
    @Test func the_rows_focus_areas() {
        let l = MODERN_LAYOUT
        let at = { (x: Float, y: Float) in l.row_at(Pos2(x, y)) }
        #expect(at(100.0, 60.0) == 0)
        #expect(at(100.0, 164.9) == 0)
        #expect(at(100.0, 165.0) == 1)
        #expect(at(100.0, 509.0) == 3)
        #expect(at(100.0, 510.0) == nil)
        #expect(at(10.0, 60.0) == nil)
        #expect(at(525.9, 60.0) == 0)
        #expect(at(526.0, 60.0) == nil)
        #expect(at(100.0, 20.0) == nil)
        #expect(l.size == Vec2(PANEL_W, PANEL_H))
    }

    /// The logo: the hit rectangle of `sub_42A799`, clipped to the transport: panel x
    /// 474..607, y 1..48 (docs/ui_spec.md section 3), which the logo part covers exactly.
    @Test func the_logo() {
        let l = MODERN_LAYOUT
        let on_logo = { (x: Float, y: Float) in l.on_logo(Pos2(x, y)) }
        #expect(on_logo(474.0, 1.0) && on_logo(607.9, 48.9))
        #expect(!on_logo(473.9, 10.0) && !on_logo(608.0, 10.0))
        #expect(!on_logo(500.0, 0.9) && !on_logo(500.0, 49.0))
        #expect((Art.LOGO_X, Art.LOGO_Y) == (474.0, 1.0))
        #expect(on_logo(Art.LOGO_X, Art.LOGO_Y)
            && on_logo(Art.LOGO_X + Art.LOGO_W - 0.1, Art.LOGO_Y + Art.LOGO_H - 0.1))
        #expect(!on_logo(Art.LOGO_X + Art.LOGO_W, Art.LOGO_Y)
            && !on_logo(Art.LOGO_X, Art.LOGO_Y + Art.LOGO_H))
    }

    /// The selection marks' places are the art generator's.
    @Test func the_selection_marks_match_the_art() {
        let rows = rows()
        let mark = { (id: String) in rows.first { $0.id == id && $0.kind == "mark" }! }
        let (o8, o9) = (TR808_ORIGIN, TR909_ORIGIN)
        let close = { (a: Float, b: Float) in abs(a - b) < 1e-3 }
        for (k, name) in Art.NAMES_808.enumerated() {
            let m = mark("tr808.mark_\(name)")
            let (x, y, w, h) = Art.LEGEND_808
            #expect(close(m.x, o8.0 + x + 22.0 * Float(k)) && close(m.y, o8.1 + y))
            #expect(m.w == w && m.h == h && m.part == "sel808_\(name)")
        }
        for (k, name) in Art.UPPER_808.enumerated() {
            let m = mark("tr808.mark_\(name)")
            let (x, y, _, _) = Art.UPPER_CHIP_808
            #expect(close(m.x, o8.0 + x + 22.0 * Float(k)) && close(m.y, o8.1 + y))
            #expect(m.param("upper") == "1")
        }
        let parts = PartSet.embedded
        for (i, name) in Art.NAMES_909.enumerated() {
            let (x, w, _) = Art.chip_909(i)
            let m = mark("tr909.mark_\(name)")
            #expect(close(m.x, o9.0 + x) && close(m.w, w), "chip \(i)")
            let sel = parts.part("sel909_\(name)")!
            #expect(abs(sel.w - w) < 1e-3, "sel909 \(i)")
            let (cx, cy) = Art.led_909(i)
            let l = mark("tr909.led_\(name)")
            #expect(close(l.x + 2.5, o9.0 + cx) && close(l.y + 2.5, o9.1 + cy), "led \(i)")
        }
        // the mod window's picture and the gain-reduction LEDs' colors
        let mv = rows.first { $0.kind == "modview" }!
        let (px, py, side) = Art.MOD_PICTURE
        #expect(mv.params.nums("picture") == [px, py, side, side])
        for (i, color) in Art.GR_COLORS.enumerated() {
            let c = rows.first { $0.id == "comp.gr\(i + 1)" }!
            #expect(c.param("off") == "gr_led_off_\(color)")
        }
    }

    /// skin/table.rs's test.
    @Test func rows_and_params() throws {
        let t = "id\tsection\tkind\tpart\tx\ty\tw\th\tparams\n"
            + "a.k\ta\tknob\tknob_x\t1\t2\t3\t4\tspan=36\n"
            + "a.f\ta\tfader\tfader_track\t0\t0\t15\t45\thandle=11\n"
            + "a.b\ta\ttrigger\tbtn_rest\t0\t0\t5\t5\n"
        let rows = try parse(t)
        #expect(rows.count == 3)
        #expect(rows[0].knob_span() == 36.0)
        #expect(rows[2].knob_span() == DEFAULT_KNOB_SPAN)
        let f = rows[1].fader()
        #expect((f.track, f.handle, f.travel()) == (45, 11, 34))
        #expect(rows[2].family() == "btn_")
        #expect(rows[2].contains(Pos2(0.0, 4.9)) && !rows[2].contains(Pos2(5.0, 1.0)))
        #expect(throws: TableError.self) { try parse("h\nx\ty\n") }
        #expect(throws: TableError.self) { try Params.parse("a=1 b") }
        let p = try Params.parse("cells=94:22:0,116:42:1 n=1,2")
        #expect(p.nums("n") == [1.0, 2.0])
        var c = Ctl()
        c.params = p
        #expect(c.segments().count == 2)
        #expect(c.segments()[1].first == 1)
    }

    /// Not a Rust test: the bundled parts table (`parts.tsv`) is the SVG fixtures' viewBoxes
    /// (an over-part is drawn with its part, at its size:).
    @Test func thePartsTableIsTheFixtures() throws {
        let fromSvgs = try PartSet.from_svgs(Fixtures.svgs().filter { !$0.0.hasSuffix("_over") })
        #expect(fromSvgs.parts.count == 251)
        #expect(PartSet.embedded.parts == fromSvgs.parts)
    }
}
