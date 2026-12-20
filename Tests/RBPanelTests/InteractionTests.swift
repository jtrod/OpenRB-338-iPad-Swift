// the widget tests of crates/orb-ui/tests/interaction.rs, under
// their names, run on the controller headless (one pointer event per frame, as the Rust harness
// sends them through egui, at 1:1: panel units are points).
//
// Left out:
// - `space_toggles_play_and_arrows_move_the_focus`: the computer keyboard;
// - `fader_shows_the_knobs_vertical_resize_cursor`: the cursor shapes;
// - `the_window_draws_at_any_size_and_density`: egui's rendering;
// - `the_pattern_commands_do_nothing_on_the_panel_without_a_song`: the Edit menu's commands
//   (copy, cut, paste, duplicate), which come with the Edit menu;
// - `every_part_loads_and_rasterizes_at_1x_2x_3x`: its art half is ArtTests.swift.
//
// In `tr909_step_click_cycles_and_modifiers_pick_the_value` the original's Ctrl and Alt are
// given as `Mods` (egui's mapping of the keys, `step_mods`, is the keyboard's and is left out),
// so its macOS-Ctrl step is gone.

import Testing
@testable import RBPanel

/// The Rust harness: a controller on a new panel, and the pointer's position.
private final class Harness {
    let ctl = Controller(panel: Panel())
    var pos = Pos2(0, 0)
    var time: Double = 0

    var panel: Panel {
        get { ctl.panel }
        set { ctl.panel = newValue }
    }

    init() {
        frame()
    }

    func frame() {
        time += 0.016
        ctl.frame(time: time)
    }

    /// The center of a control, panel units = points.
    static func center(_ id: String) -> Pos2 {
        let c = controls().first { $0.id == id }!
        return Pos2(c.x + c.w / 2, c.y + c.h / 2)
    }

    static func center_of(_ kind: String, _ id: String) -> Pos2 {
        let c = controls().first { $0.id == id && $0.kind == kind }!
        return Pos2(c.x + c.w / 2, c.y + c.h / 2)
    }

    func move_to(_ p: Pos2) {
        pos = p
        time += 0.016
        ctl.pointerMoved(p, time: time)
    }

    func down(shift: Bool = false, mods: Mods = Mods()) {
        time += 0.016
        ctl.pointerDown(shift: shift, mods: mods, time: time)
    }

    func up() {
        time += 0.016
        ctl.pointerUp(time: time)
    }

    func click(_ id: String) {
        move_to(Harness.center(id))
        down()
        up()
    }
}

private func - (a: Pos2, b: (Float, Float)) -> Pos2 {
    Pos2(a.x - b.0, a.y - b.1)
}

@Suite struct InteractionTests {
    @Test func knob_drag_up_increases_and_down_decreases() {
        let h = Harness()
        h.panel.set_knob("tb303_1.cutoff", 0)
        h.move_to(Harness.center("tb303_1.cutoff"))
        h.down()
        // Mouse down grabs without a jump.
        #expect(h.panel.knob("tb303_1.cutoff") == 0)
        let start = h.pos
        h.move_to(start - (0, 31))
        #expect(h.panel.knob("tb303_1.cutoff") == 500)
        // Horizontal motion is ignored.
        h.move_to(start - (-20, 31))
        #expect(h.panel.knob("tb303_1.cutoff") == 500)
        h.move_to(start - (0, 15.5))
        #expect(h.panel.knob("tb303_1.cutoff") == 250)
        h.up()
        h.move_to(start - (0, 100))
        #expect(h.panel.knob("tb303_1.cutoff") == 250, "released knobs stay")
    }

    @Test func knob_with_shift_at_mouse_down_is_five_times_finer() {
        let h = Harness()
        h.panel.set_knob("tb303_1.reso", 0)
        h.move_to(Harness.center("tb303_1.reso"))
        let start = h.pos
        h.down(shift: true)
        h.move_to(start - (0, 31))
        #expect(h.panel.knob("tb303_1.reso") == 100)
        let sent = h.panel.events.reversed().compactMap { e -> Int? in
            if case .set(let id, let value) = e, id == "tb303_1.reso" { return value }
            return nil
        }.first
        #expect(sent == 13)
    }

    /// Shift held from before the press, through the controller, the drag in frames of its
    /// own: 5 times finer, 31 px up from 0 is 100, the value 13 (docs/ui_spec.md section 2).
    @Test func knob_with_shift_held_before_the_press_is_five_times_finer() {
        let h = Harness()
        h.panel.set_knob("tb303_1.reso", 0)
        let start = Harness.center("tb303_1.reso")
        h.frame()
        h.move_to(start)
        h.frame()
        h.down(shift: true)
        for k in 1...4 {
            h.move_to(start - (0, 31 * Float(k) / 4))
        }
        #expect(h.panel.knob("tb303_1.reso") == 100)
        h.up()
        #expect(h.panel.knob("tb303_1.reso") == 100)
    }

    @Test func fader_jumps_to_the_pointer_and_drags() {
        let h = Harness()
        h.panel.set_fader("master.fader", 0)
        // Track top is y = 75: pressing near the top jumps the handle's center there.
        h.move_to(Pos2(566.5, 75 + 6))
        h.down()
        #expect(h.panel.fader("master.fader") >= 990)
        h.up()
        // Grab the handle (now at the top) and drag down 21.5 px: about half.
        h.move_to(Pos2(566.5, 75 + 5))
        h.down()
        let p0 = h.panel.fader("master.fader")
        h.move_to(Pos2(566.5, 75 + 5 + 21.5))
        let p = h.panel.fader("master.fader")
        #expect(p < p0 && (450...550).contains(p), "p0 \(p0) p \(p)")
        h.up()
    }

    @Test func two_position_switch_flips_on_a_click_anywhere() {
        let h = Harness()
        // The 303 waveform switch is horizontal, 16 x 12 at (119, 71). A click on the half
        // that is already selected flips it too.
        let left = Pos2(119 + 3, 77)
        h.move_to(left)
        h.down()
        #expect(h.panel.switch_("tb303_1.wave") == 1)
        // Dragging does not flip it back.
        h.move_to(Pos2(119 + 13, 77))
        #expect(h.panel.switch_("tb303_1.wave") == 1)
        h.up()
        h.move_to(left)
        h.down()
        h.up()
        #expect(h.panel.switch_("tb303_1.wave") == 0)
        // The delay's triplet switch is vertical: a click on its top half flips it.
        h.move_to(Pos2(579, 281 + 3))
        h.down()
        h.up()
        #expect(h.panel.switch_("delay.triplet") == 1)
    }

    @Test func toggles_flip_at_mouse_down_and_triggers_fire_once() {
        let h = Harness()
        h.move_to(Harness.center("transport.loop"))
        h.down()
        #expect(h.panel.transport.looping, "toggle acts at mouse down")
        h.up()
        h.click("transport.loop")
        #expect(!h.panel.transport.looping)
        h.click("transport.play")
        #expect(h.panel.transport.playing)
        // The mode switch is a toggle too.
        h.click("transport.mode")
        #expect(h.panel.transport.song_mode)
        h.panel.events.removeAll()
        h.move_to(Harness.center_of("trigger", "tb303_1.accent"))
        h.down()
        h.up()
        #expect(h.panel.events.count == 1)
        #expect(h.panel.synth[0].step(0).accent)
    }

    @Test func repeat_button_steps_once_then_repeats_while_held() {
        let h = Harness()
        h.move_to(Harness.center("transport.tempo_up"))
        h.down()
        #expect(h.panel.transport.tempo_display() == 141)
        // Held for 0.3 s: still one step (repeat starts at 400 ms).
        for _ in 0..<18 {
            h.frame()
        }
        #expect(h.panel.transport.tempo_display() == 141)
        // Held past 1.4 s: 1 + 10 steps.
        h.time += 1.1
        h.frame()
        let t = h.panel.transport.tempo_display()
        #expect((150...153).contains(t), "tempo \(t)")
        h.up()
        let after = h.panel.transport.tempo_display()
        h.time += 2.0
        h.frame()
        #expect(h.panel.transport.tempo_display() == after)
        h.click("transport.tempo_down")
        #expect(h.panel.transport.tempo_display() == after - 1)
    }

    @Test func bar_arrows_and_wind_move_the_song_position() {
        let h = Harness()
        // pattern mode: no effect (the song-mode block of `sub_42A058`, 0x42A074)
        h.click("transport.ff")
        #expect(h.panel.transport.position == 0)
        h.click("transport.mode")
        h.click("transport.ff")
        #expect(h.panel.transport.position == 10 * BAR)
        h.click("transport.bar_up")
        #expect(h.panel.transport.position == 11 * BAR)
        h.click("transport.rewind")
        #expect(h.panel.transport.position == BAR)
    }

    @Test func pattern_buttons_select_and_give_the_row_the_focus() {
        let h = Harness()
        #expect(h.panel.focus == 0)
        h.click("pattern3.pattern6")
        #expect(h.panel.rows[2].pattern == 5)
        #expect(h.panel.focus == 2)
        h.click("pattern3.bankB")
        #expect(h.panel.rows[2].bank == 1)
        #expect(h.panel.rows[2].pattern == 5, "a bank click changes no pattern")
        h.click("pattern3.pattern1")
        #expect(h.panel.rows[2].pattern == 8)
        // A click anywhere in a row (here a drum machine knob area) moves the focus.
        h.click("tr909.bd_tune")
        #expect(h.panel.focus == 3)
    }

    @Test func tr808_steps_paint_across_a_drag_and_erase_from_a_lit_step() {
        let h = Harness()
        #expect(h.panel.inst808 == 1)
        // Steps 1-4 at x = 106 + 16 i, y = 371 + 8.
        h.move_to(Pos2(106 + 8, 379))
        h.down()
        h.move_to(Pos2(106 + 16 * 3 + 8, 379))
        h.up()
        #expect(Array(h.panel.steps808[1][..<5]) == [true, true, true, true, false])
        // Starting on a lit step erases every step crossed.
        h.move_to(Pos2(106 + 16 * 3 + 8, 379))
        h.down()
        h.move_to(Pos2(106 + 16 + 8, 379))
        h.up()
        #expect(Array(h.panel.steps808[1][..<5]) == [true, false, false, false, false])
    }

    @Test func tr909_step_click_cycles_and_modifiers_pick_the_value() {
        let h = Harness()
        let step = { (i: Int) in Pos2(119 + 21 * Float(i) + 10, 481 + 8) }
        h.move_to(step(0))
        h.down()
        h.up()
        #expect(h.panel.steps909[1][0] == 1)
        h.down()
        h.up()
        #expect(h.panel.steps909[1][0] == 2)
        h.down()
        h.up()
        #expect(h.panel.steps909[1][0] == 0)
        // the original's Ctrl and Alt
        h.move_to(step(2))
        h.down(mods: Mods(ctrl: true, alt: true))
        h.up()
        #expect(h.panel.steps909[1][2] == 3)
        h.move_to(step(3))
        h.down(mods: Mods(ctrl: true))
        h.up()
        #expect(h.panel.steps909[1][3] == 1)
        h.down(mods: Mods(alt: true))
        h.up()
        #expect(h.panel.steps909[1][3] == 2)
        // no modifier: the plain cycle, 2 -> 0
        h.down()
        h.up()
        #expect(h.panel.steps909[1][3] == 0)
        // A drag sets every crossed step to the new value.
        h.move_to(step(5))
        h.down()
        h.move_to(step(8))
        h.up()
        #expect(Array(h.panel.steps909[1][5..<10]) == [1, 1, 1, 1, 0])
    }

    @Test func instrument_legends_select_and_drag_keeps_selecting() {
        let h = Harness()
        // The 808 legend: 12 cells of 22 px from x 100, y 351..365.
        h.move_to(Pos2(100 + 22 * 9 + 5, 358))
        h.down()
        #expect(h.panel.inst808 == 9)
        h.move_to(Pos2(100 + 22 * 11 + 5, 358))
        #expect(h.panel.inst808 == 11)
        h.up()
        // The 909 legend, AC included; the area under AC's level knob no longer selects.
        h.move_to(Pos2(90 + 10, 395 + 50))
        h.down()
        h.up()
        #expect(h.panel.inst909 == 1)
        h.move_to(Pos2(90 + 10, 395 + 10))
        h.down()
        h.up()
        #expect(h.panel.inst909 == 0)
        h.move_to(Pos2(90 + 26 + 42 * 2 + 5, 395 + 10))
        h.down()
        h.up()
        #expect(h.panel.inst909 == 3)
    }

    @Test func view_keeps_the_aspect_ratio_and_letterboxes() {
        let wide = View.fit(PanelRect(0, 0, 1248, 510), 1)
        #expect(wide.scale == 1)
        #expect(wide.origin == Pos2(312, 0))
        let tall = View.fit(PanelRect(0, 0, 312, 600), 1)
        #expect(tall.scale == 0.5)
        #expect(tall.origin.x == 0)
        #expect(tall.origin.y == ((600 - 255) / 2 as Float).rounded())
        let p = wide.to_panel(Pos2(wide.origin.x + 100, wide.origin.y + 50))
        #expect(p == Pos2(100, 50))
    }

    @Test func a_double_click_on_a_knob_of_the_panel_without_a_song_does_nothing() {
        // the reset is to the knob's value in a new empty song (WiredTests); a panel without a
        // link has no song
        let h = Harness()
        h.panel.set_knob("tb303_1.cutoff", 300)
        h.click("tb303_1.cutoff")
        h.click("tb303_1.cutoff")
        #expect(h.panel.knob("tb303_1.cutoff") == 300)
    }
}
