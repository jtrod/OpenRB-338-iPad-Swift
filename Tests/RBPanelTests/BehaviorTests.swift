// the unit tests of crates/orb-ui/src/behavior.rs, under their
// names. Left out: `the_909_step_modifiers_are_cmd_and_option_on_macos`, which tests
// `step_mods` on egui's keyboard modifiers (the keyboard is not ported).

import Testing
@testable import RBPanel

/// The modern skin's control `id` (of `kind`).
private func ctl(_ kind: String, _ id: String) -> Ctl {
    MODERN_LAYOUT.controls.first { $0.id == id && $0.kind == kind }!
}

private func knob_span(_ id: String) -> Float {
    ctl("knob", id).knob_span()
}

/// The original's mixer fader, the modern skin's.
private func mixer_fader() -> Fader {
    ctl("fader", "mixer1.level").fader()
}

/// A drum machine's section origin and hit areas in the modern skin.
private func areas(_ section: String) -> ((Float, Float), [SelectArea]) {
    let o = section == "tr808" ? TR808_ORIGIN : TR909_ORIGIN
    return (o, MODERN_LAYOUT.selects.filter { $0.section == section }.map { $0.select_area() })
}

/// The hit tests in section pixels, through the modern skin's areas.
private func tr808_hit(_ x: Float, _ y: Float) -> Int? {
    let (o, a) = areas("tr808")
    return select_hit(a, o.0 + x, o.1 + y)
}

private func tr909_hit(_ x: Float, _ y: Float) -> Int? {
    let (o, a) = areas("tr909")
    return select_hit(a, o.0 + x, o.1 + y)
}

private func strip(_ section: String) -> (Float, Float, Float) {
    let s = MODERN_LAYOUT.strips.first { $0.section == section }!
    let o = section == "tr808" ? TR808_ORIGIN : TR909_ORIGIN
    return (o.0, s.x, s.cell())
}

private func tr808_step(_ x: Float) -> Int? {
    let (o, x0, cell) = strip("tr808")
    return strip_step(x0, cell, o + x)
}

private func tr909_step(_ x: Float) -> Int? {
    let (o, x0, cell) = strip("tr909")
    return strip_step(x0, cell, o + x)
}

/// The hit maths before the skin layer (task-266), constants of the original in section
/// pixels: the skin's data must give the same answers everywhere.
private enum Before {
    static func tr808_hit(_ x: Float, _ y: Float) -> Int? {
        if inRange(y, 71.0, 85.0) && inRange(x, 10.0, 274.0) {
            return asUsize((x - 10.0) / 22.0)
        }
        if inRange(y, 43.0, 55.0) && inRange(x, 78.0, 184.0) {
            return asUsize((x - 78.0) / 22.0) + 3
        }
        return nil
    }

    static func tr909_hit(_ x: Float, _ y: Float) -> Int? {
        if !(inRange(y, 4.0, 18.0) || inRange(y, 74.0, 84.0)) {
            return nil
        }
        let dx = asI32(x)
        let i: Int
        if dx < 26 {
            i = 0
        } else if dx < 236 {
            i = (dx - 26) / 42 + 1
        } else {
            i = (dx - 236) / 21 + 6
        }
        return (0...11).contains(i) ? i : nil
    }

    static func tr808_step(_ x: Float) -> Int? {
        let i = ((x - 14.0) / 16.0).rounded(.down)
        return inRange(i, 0.0, 16.0) ? asUsize(i) : nil
    }

    static func tr909_step(_ x: Float) -> Int? {
        let i = ((x - 26.0) / 21.0).rounded(.down)
        return inRange(i, 0.0, 16.0) ? asUsize(i) : nil
    }
}

@Suite struct BehaviorTests {
    @Test func knob_cutoff_measured_in_the_original() {
        // "CUTOFF dragged to 0, then 31 px up, saved as 64".
        var p = knob_drag(0, 100.0, 69.0, knob_span("tb303_1.cutoff"), false)
        #expect(p == 500)
        #expect(knob_send(p) == 64)
        // "RESO with Shift, 31 px up from 0, saved as 13".
        p = knob_drag(0, 100.0, 69.0, knob_span("tb303_1.reso"), true)
        #expect(p == 100)
        #expect(knob_send(p) == 13)
    }

    @Test func knob_clamps_ignores_nothing_and_has_per_machine_spans() {
        #expect(knob_drag(900, 0.0, -1000.0, 64.0, false) == KNOB_MAX)
        #expect(knob_drag(100, 0.0, 1000.0, 64.0, false) == 0)
        // Down decreases.
        #expect(knob_drag(500, 0.0, 10.0, 64.0, false) < 500)
        // the original's spans, the modern skin's data
        #expect(knob_span("tb303_2.tune") == 62.0)
        #expect(knob_span("tr808.bd_level") == 36.0)
        #expect(knob_span("tr909.flam") == 41.0)
        #expect(knob_span("mixer3.pan") == 64.0)
        #expect(knob_span("transport.shuffle") == 64.0)
        for c in MODERN_LAYOUT.controls where c.kind == "knob" {
            let want: Float
            switch c.section {
            case "tb303_1", "tb303_2": want = 62.0
            case "tr808": want = 36.0
            case "tr909": want = 41.0
            default: want = 64.0
            }
            #expect(c.knob_span() == want, "\(c.id)")
        }
    }

    @Test func knob_value_round_trip() {
        #expect(knob_send(0) == 0)
        #expect(knob_send(1000) == 127)
        for v in 0...127 {
            #expect(knob_send(knob_from_engine(v)) == v)
        }
        #expect(knob_angle(0) == -135.0)
        #expect(knob_angle(500) == 0.0)
        #expect(knob_angle(1000) == 135.0)
    }

    @Test func fader_jump_drag_and_handle() {
        let f = mixer_fader()
        // the original's: a track of 54, a handle of 11, k = 10000 / 43
        #expect((f.track, f.handle, f.travel(), f.k()) == (54, 11, 43, 232))
        for c in MODERN_LAYOUT.controls where c.kind == "fader" {
            #expect(c.fader() == f, "\(c.id)")
        }
        #expect(fader_handle_top(FADER_MAX, f) == 0.0)
        #expect(fader_handle_top(0, f) == 43.0)
        #expect(fader_on_handle(0, 45.0, f))
        #expect(!fader_on_handle(0, 30.0, f))
        #expect(fader_jump(0.0, f) == FADER_MAX)
        #expect(fader_jump(54.0, f) == 0)
        #expect(fader_jump(5.0, f) == FADER_MAX)
        // Mid-track.
        #expect(fader_jump(27.0, f) == (54 - 27 - 5 + 2) * 232 / 10)
        // Dragging the full travel up from the bottom reaches the top (within 3 steps).
        #expect(fader_drag(0, 50.0, 7.0, f) >= 990)
        #expect(fader_drag(0, 50.0, 60.0, f) == 0)
        #expect(fader_send(FADER_MAX) == 127)
        // a shorter track (the original's PCF: 45) has a shorter travel and a larger k
        let pcf = Fader(track: 45, handle: 11)
        #expect((pcf.travel(), pcf.k()) == (34, 294))
        #expect(fader_jump(45.0, pcf) == 0)
    }

    @Test func repeat_timing() {
        #expect(repeat_extra_steps(0) == 0)
        #expect(repeat_extra_steps(399) == 0)
        #expect(repeat_extra_steps(400) == 0)
        #expect(repeat_extra_steps(500) == 1)
        #expect(repeat_extra_steps(1400) == 10)
        #expect(repeat_extra_steps(2399) == 19)
        #expect(repeat_extra_steps(2400) == 20)
        // From 2400 ms one more per 20 ms: 22 (capped 100 ms steps at 2200 ms) + 10.
        #expect(repeat_extra_steps(2400 + 200) == 22 + 10)
    }

    @Test func pattern_grid() {
        #expect(pattern_grid_button(1.0, 1.0) == 1)
        #expect(pattern_grid_button(67.0, 1.0) == 4)
        #expect(pattern_grid_button(1.0, 39.0) == 5)
        #expect(pattern_grid_button(67.0, 39.0) == 8)
        #expect(pattern_grid_button(-5.0, 90.0) == 5)
    }

    @Test func tr909_step_cycle_and_modifiers() {
        let none = Mods()
        #expect(tr909_step_value(0, false, false, none) == 1)
        #expect(tr909_step_value(1, false, false, none) == 2)
        #expect(tr909_step_value(2, false, false, none) == 0)
        let ca = Mods(ctrl: true, alt: true)
        #expect(tr909_step_value(0, false, false, ca) == 3)
        #expect(tr909_step_value(3, false, false, ca) == 0)
        let c = Mods(ctrl: true, alt: false)
        #expect(tr909_step_value(0, false, false, c) == 1)
        #expect(tr909_step_value(1, false, false, c) == 0)
        let a = Mods(ctrl: false, alt: true)
        #expect(tr909_step_value(2, false, false, a) == 0)
        #expect(tr909_step_value(0, false, false, a) == 2)
        #expect(tr909_step_value(0, false, true, none) == 3)
        // The accent row is on/off with the stored "on" = 2.
        #expect(tr909_step_value(0, true, false, none) == 2)
        #expect(tr909_step_value(1, true, false, none) == 0)
    }

    @Test func the_modern_skin_hits_as_the_constants_did() {
        let (_, a8) = areas("tr808")
        let (_, a9) = areas("tr909")
        let (o8, o9) = (TR808_ORIGIN, TR909_ORIGIN)
        let s8 = strip("tr808")
        let s9 = strip("tr909")
        // every quarter pixel of the sections and 100 px around them (a drag leaves the area);
        // one expectation for the whole sweep, with the first point that differs
        var bad: String?
        outer: for yi in -400..<((115 + 100) * 4) {
            let y = Float(yi) / 4.0
            for xi in -400..<((366 + 100) * 4) {
                let x = Float(xi) / 4.0
                if select_hit(a8, o8.0 + x, o8.1 + y) != Before.tr808_hit(x, y) {
                    bad = "808 \(x) \(y)"
                    break outer
                }
                if select_hit(a9, o9.0 + x, o9.1 + y) != Before.tr909_hit(x, y) {
                    bad = "909 \(x) \(y)"
                    break outer
                }
            }
        }
        #expect(bad == nil)
        for xi in -400..<((366 + 100) * 4) {
            let x = Float(xi) / 4.0
            #expect(strip_step(s8.1, s8.2, s8.0 + x) == Before.tr808_step(x), "\(x)")
            #expect(strip_step(s9.1, s9.2, s9.0 + x) == Before.tr909_step(x), "\(x)")
        }
    }

    @Test func instrument_selection() {
        #expect(tr808_hit(10.0, 75.0) == 0)
        #expect(tr808_hit(273.0, 75.0) == 11)
        #expect(tr808_hit(274.0, 75.0) == nil)
        #expect(tr808_hit(78.0, 50.0) == 3)
        #expect(tr808_hit(183.0, 50.0) == 7)
        #expect(tr808_hit(50.0, 100.0) == nil)
        #expect(tr909_hit(10.0, 10.0) == 0)
        #expect(tr909_hit(26.0, 10.0) == 1)
        #expect(tr909_hit(235.0, 10.0) == 5)
        #expect(tr909_hit(236.0, 75.0) == 6)
        #expect(tr909_hit(361.0, 83.0) == 11)
        #expect(tr909_hit(361.0, 86.0) == nil)
        #expect(tr909_hit(362.0, 10.0) == nil)
        #expect(tr909_hit(10.0, 50.0) == nil)
        #expect(tr909_hit(100.0, 50.0) == nil)
        #expect(tr808_step(13.0) == nil)
        #expect(tr808_step(14.0) == 0)
        #expect(tr808_step(269.0) == 15)
        #expect(tr808_step(270.0) == nil)
        #expect(tr909_step(26.0) == 0)
        #expect(tr909_step(361.0) == 15)
        #expect(tr909_step(362.0) == nil)
    }

    @Test func digits_right_aligned_with_blank_leading_zeros() {
        #expect(digit_frames(140, 3) == [1, 4, 0])
        #expect(digit_frames(3, 2) == [nil, 3])
        #expect(digit_frames(0, 2) == [nil, 0])
        #expect(digit_frames(nil, 2) == [nil, nil])
        #expect(digit_frames(1000, 3) == [9, 9, 9])
    }
}
