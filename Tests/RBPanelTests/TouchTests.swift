// the tests of crates/orb-ui/tests/touch.rs, under their names,
// run on the controller headless at 1:1 (window 624 x 510 points, so panel units are screen
// points; `nearEdge` is a touch within `EDGE` of that window's edge).
//
// Left out:
// - `a_touch_that_ended_under_the_error_box_lets_go`: there is no error box yet;
// - `touches_do_nothing_unless_the_host_turns_them_on`: egui's switch between its touch and
//   its pointer events; here the app sends touches to `touch` and nothing to the pointer.
//
// `touch_grabs_what_the_mouse_grabs` compares egui's hit test with the touch path's in Rust.
// Here the pointer path has no hit test of its own (it is `touch_target_at`, Controller.swift),
// so the test checks that a pointer press grabs, by its effect on the controller, the target
// `touch_target_at` names.

import Testing
@testable import RBPanel

private final class Harness {
    let ctl = Controller(panel: Panel())
    var time: Double = 0
    /// The fingers down (egui's `any_touches`).
    var down: Set<UInt64> = []

    var panel: Panel {
        get { ctl.panel }
        set { ctl.panel = newValue }
    }

    init() {
        frame()
    }

    func frame() {
        time += 0.016
        ctl.frame(time: time, anyTouches: !down.isEmpty)
    }

    func touch(_ id: UInt64, _ phase: TouchPhase, _ p: Pos2) {
        time += 0.016
        switch phase {
        case .start: down.insert(id)
        case .end, .cancel: down.remove(id)
        case .move: break
        }
        let nearEdge = p.x < EDGE || PANEL_W - p.x < EDGE || p.y < EDGE || PANEL_H - p.y < EDGE
        ctl.touch(id, phase, p, nearEdge: nearEdge, time: time)
        ctl.frame(time: time, anyTouches: !down.isEmpty)
    }

    func knob(_ id: String) -> Int {
        panel.knob(id)
    }
}

/// The center of the control `id` (the first of that id), panel units = points.
private func center(_ id: String) -> Pos2 {
    let c = controls().first { $0.id == id }!
    return Pos2(c.x + c.w / 2, c.y + c.h / 2)
}

/// The 808's step `i` (0-based) on its strip (`tr808.strip`: x 104, 16 cells of 16).
private func step808(_ i: Int) -> Pos2 {
    Pos2(104 + 16 * Float(i) + 8, 379)
}

private func + (a: Pos2, b: (Float, Float)) -> Pos2 {
    Pos2(a.x + b.0, a.y + b.1)
}

private let CUTOFF = "tb303_1.cutoff"
private let RESO = "tb303_1.reso"
private let LEVEL = "mixer1.level"

/// A point on `mixer1.level`'s handle at position 500 (track 109..163, handle 11 high: its top
/// at 21.5 from the track's top), so the touch grabs it without a jump.
private func on_level_handle() -> Pos2 {
    Pos2(466 + 7.5, 109 + 21.5 + 5.5)
}

@Suite struct TouchTests {
    @Test func one_finger_knob_drag_without_a_jump() {
        let h = Harness()
        h.panel.set_knob(CUTOFF, 0)
        let p = center(CUTOFF)
        h.touch(1, .start, p)
        #expect(h.knob(CUTOFF) == 0, "touch-down grabs the knob where it is")
        // the mouse's numbers (InteractionTests): 31 points up of a 62 span is half the range
        h.touch(1, .move, p + (0, -31))
        #expect(h.knob(CUTOFF) == 500)
        h.touch(1, .move, p + (20, -31))
        #expect(h.knob(CUTOFF) == 500, "horizontal motion is ignored")
        h.touch(1, .end, p + (20, -31))
        #expect(h.knob(CUTOFF) == 500)
        // a new touch starts from the value it finds
        h.touch(2, .start, p)
        h.touch(2, .move, p + (0, 15.5))
        #expect(h.knob(CUTOFF) == 250)
    }

    @Test func tap_on_a_step_toggles_it() {
        let h = Harness()
        #expect(h.panel.inst808 == 1)
        #expect(!h.panel.steps808[1][2])
        h.touch(7, .start, step808(2))
        h.touch(7, .end, step808(2))
        #expect(h.panel.steps808[1][2], "a tap lights the step")
        h.touch(8, .start, step808(2))
        h.touch(8, .end, step808(2))
        #expect(!h.panel.steps808[1][2], "a second tap clears it")
        // a drag paints every step crossed, as the mouse does
        h.touch(9, .start, step808(0))
        h.touch(9, .move, step808(3))
        h.touch(9, .end, step808(3))
        #expect(Array(h.panel.steps808[1][..<5]) == [true, true, true, true, false])
    }

    @Test func two_knobs_at_once_each_follow_their_finger() {
        let h = Harness()
        h.panel.set_knob(CUTOFF, 0)
        h.panel.set_knob(RESO, 1000)
        let (a, b) = (center(CUTOFF), center(RESO))
        h.touch(1, .start, a)
        h.touch(2, .start, b)
        // both fingers move, in opposite directions
        h.touch(1, .move, a + (0, -31))
        h.touch(2, .move, b + (0, 31))
        #expect(h.knob(CUTOFF) == 500)
        #expect(h.knob(RESO) == 500)
        // the second finger passing over the first knob does not take it: the resonance
        // follows its 15.5 points below where it went down (the knobs share a row)
        h.touch(2, .move, a + (0, 15.5))
        #expect(h.knob(CUTOFF) == 500)
        #expect(h.knob(RESO) == 750)
    }

    @Test func a_held_button_stays_pressed_while_another_finger_turns_a_knob() {
        let h = Harness()
        h.panel.set_knob(CUTOFF, 0)
        let up = "transport.tempo_up"
        h.touch(1, .start, center(up))
        let a = center(CUTOFF)
        h.touch(2, .start, a)
        for k in 1...31 {
            h.touch(2, .move, a + (0, -Float(k)))
            #expect(h.panel.touch_held.contains(up))
        }
        #expect(h.knob(CUTOFF) == 500, "the knob follows its finger")
        h.touch(1, .end, center(up))
        #expect(!h.panel.touch_held.contains(up))
        #expect(h.panel.touch_held.contains(CUTOFF))
    }

    @Test func one_of_two_fingers_lifting_releases_only_its_control() {
        let h = Harness()
        h.panel.set_knob(CUTOFF, 0)
        h.panel.set_knob(RESO, 0)
        let (a, b) = (center(CUTOFF), center(RESO))
        h.touch(1, .start, a)
        h.touch(2, .start, b)
        h.touch(1, .move, a + (0, -15.5))
        h.touch(1, .end, a + (0, -15.5))
        #expect(h.knob(CUTOFF) == 250)
        h.touch(2, .move, b + (0, -31))
        #expect(h.knob(RESO) == 500, "the other knob keeps following its finger")
        #expect(h.knob(CUTOFF) == 250, "the lifted finger's knob stays where it was left")
        #expect(h.panel.touch_held == [RESO])
    }

    @Test func a_cancelled_touch_puts_back_what_it_changed() {
        let h = Harness()
        h.panel.set_knob(CUTOFF, 100)
        let a = center(CUTOFF)
        h.touch(1, .start, a)
        h.touch(1, .move, a + (0, -31))
        #expect(h.knob(CUTOFF) != 100)
        h.touch(1, .cancel, a + (0, -31))
        #expect(h.knob(CUTOFF) == 100)
        #expect(h.panel.touch_held.isEmpty)
        // a step strip too
        h.touch(2, .start, step808(0))
        h.touch(2, .move, step808(3))
        #expect(h.panel.steps808[1][3])
        h.touch(2, .cancel, step808(3))
        #expect(Array(h.panel.steps808[1][..<4]) == [false, false, false, false])
    }

    /// A press at the center of every control, strip and instrument area of the layout, and
    /// just outside each of its edges, grabs what a touch there grabs.
    @Test func touch_grabs_what_the_mouse_grabs() {
        let layout = MODERN_LAYOUT
        var points: [Pos2] = []
        for c in layout.controls + layout.strips + layout.selects {
            let (cx, cy) = (c.x + c.w / 2, c.y + c.h / 2)
            // the center, and 2 units outside each edge (the radius picks the closest there)
            points += [
                Pos2(cx, cy), Pos2(c.x - 2, cy), Pos2(c.x + c.w + 2, cy),
                Pos2(cx, c.y - 2), Pos2(cx, c.y + c.h + 2),
            ]
        }
        var checked = 0
        for p in points {
            // the pointer: what the press made the controller hold
            let m = Controller(panel: Panel())
            m.pointerMoved(p)
            m.pointerDown()
            let mouse = m.target
            // the touch, with egui's radius at 1:1
            let touch = touch_target_at(layout, p, INTERACT_RADIUS)
            #expect(touch == mouse, "at \(p)")
            checked += 1
        }
        #expect(checked > 500)
    }

    /// Fine adjustment (the sideways gesture): the same 31 points of travel give 500 coarse
    /// (half the range of a 62 span) and 100 fine, the desktop's Shift: 5 times the travel.
    @Test func fine_while_the_finger_is_away_from_the_knob_sideways() {
        let h = Harness()
        h.panel.set_knob(CUTOFF, 0)
        let a = center(CUTOFF)
        h.touch(1, .start, a)
        h.touch(1, .move, a + (0, -31))
        #expect(h.knob(CUTOFF) == 500, "over the knob: coarse")
        h.touch(1, .end, a + (0, -31))

        h.panel.set_knob(CUTOFF, 0)
        h.touch(2, .start, a)
        // sideways first: the knob stays, then the same 31 up is fine
        h.touch(2, .move, a + (60, 0))
        #expect(h.knob(CUTOFF) == 0)
        h.touch(2, .move, a + (60, -31))
        #expect(h.knob(CUTOFF) == 100, "sideways: a fifth of the change")
        // either side
        h.touch(2, .move, a + (-60, -31))
        #expect(h.knob(CUTOFF) == 100)
        h.touch(2, .move, a + (-60, -62))
        #expect(h.knob(CUTOFF) == 200)
        // back over the knob: coarse from there, without a jump
        h.touch(2, .move, a + (0, -62))
        #expect(h.knob(CUTOFF) == 200)
        h.touch(2, .move, a + (0, -93))
        #expect(h.knob(CUTOFF) == 700)
    }

    /// Faders: 10 units up is 232 coarse (k = 10000 / 43 travel, over 10); fine is 5 times the
    /// travel (2 units: 46), as for a knob (a design decision).
    @Test func fine_on_a_fader_sideways() {
        let h = Harness()
        h.panel.set_fader(LEVEL, 500)
        let a = on_level_handle()
        h.touch(1, .start, a)
        #expect(h.panel.fader(LEVEL) == 500, "on the handle: no jump")
        h.touch(1, .move, a + (0, -10))
        #expect(h.panel.fader(LEVEL) == 732)
        h.touch(1, .end, a + (0, -10))

        h.panel.set_fader(LEVEL, 500)
        h.touch(2, .start, a)
        h.touch(2, .move, a + (60, 0))
        h.touch(2, .move, a + (60, -10))
        #expect(h.panel.fader(LEVEL) == 546)
    }

    /// The spec's "A swipe from the bottom edge": a button touched near the screen's edge acts
    /// at touch-up, so a touch the system cancels leaves it as it was.
    @Test func a_cancelled_touch_near_the_edge_does_not_fire_a_button() {
        let h = Harness()
        // pattern4.shuffle and tr909.flam_button sit by the bottom edge, transport.loop by the
        // top
        for id in ["pattern4.shuffle", "tr909.flam_button", "transport.loop"] {
            let before = h.panel.toggle_on(id)
            h.touch(1, .start, center(id))
            #expect(h.panel.toggle_on(id) == before, "\(id): nothing at touch-down")
            h.touch(1, .move, center(id) + (0, -30))
            h.touch(1, .cancel, center(id) + (0, -30))
            #expect(h.panel.toggle_on(id) == before, "\(id): unchanged after a cancel")
            #expect(h.panel.touch_held.isEmpty, "\(id): not left pressed")
            // a tap still toggles it, at touch-up
            h.touch(2, .start, center(id))
            h.touch(2, .end, center(id))
            #expect(h.panel.toggle_on(id) == !before, "\(id): a tap toggles it")
        }
    }

    @Test func a_cancelled_touch_near_the_edge_does_not_step_a_repeat_button() {
        let h = Harness()
        let before = h.panel.rows[3]
        h.touch(1, .start, center("pattern4.steps_down"))
        for _ in 0..<40 {
            h.frame()
        }
        h.touch(1, .cancel, center("pattern4.steps_down"))
        #expect(h.panel.rows[3] == before, "no step taken")
        h.touch(2, .start, center("pattern4.steps_down"))
        h.touch(2, .end, center("pattern4.steps_down"))
        #expect(h.panel.rows[3] != before, "a tap takes one step")
    }

    @Test func a_button_away_from_the_edge_still_acts_at_touch_down() {
        let h = Harness()
        let id = "pattern1.shuffle"
        let before = h.panel.toggle_on(id)
        h.touch(1, .start, center(id))
        #expect(h.panel.toggle_on(id) == !before)
        h.touch(1, .end, center(id))
    }
}
