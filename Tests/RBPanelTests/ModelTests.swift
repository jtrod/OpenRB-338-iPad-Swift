// the 22 unit tests of crates/orb-ui/src/model.rs, under their
// names. Rust's `crate::art::part(n).is_some()` is `PartSet.embedded.part(n) != nil` (the
// table of the app's SVG fixtures).

import Testing
@testable import RBPanel

private func ctl(_ id: String) -> Ctl {
    controls().first { $0.id == id }!
}

private func hasPart(_ n: String) -> Bool {
    PartSet.embedded.part(n) != nil
}

@Suite struct ModelTests {
    @Test func tempo_clamps_and_steps_by_one_bpm() {
        var t = Transport()
        t.tempo_step(1)
        #expect(t.tempo_display() == 141)
        for _ in 0..<1000 {
            t.tempo_step(-1)
        }
        #expect(t.tempo == 20_000)
        for _ in 0..<1000 {
            t.tempo_step(1)
        }
        #expect(t.tempo == 500_000)
    }

    @Test func stop_stop_stop_reaches_bar_one() {
        var t = Transport()
        t.playing = true
        t.recording = true
        t.position = 5 * BAR + 100
        t.loop_start = 2 * BAR
        t.loop_end = 6 * BAR
        t.stop()
        #expect(!t.playing && !t.recording)
        #expect(t.position == 5 * BAR + 100)
        t.stop()
        #expect(t.position == 2 * BAR)
        t.stop()
        #expect(t.position == 0)
        #expect(t.bar_display() == 1)
    }

    @Test func wind_and_bar_steps() {
        var t = Transport()
        t.position = 3 * BAR + 5
        t.recording = true
        t.bar_step(true)
        #expect((t.position, t.recording) == (4 * BAR, true))
        t.bar_step(false)
        #expect((t.position, t.recording) == (3 * BAR, false))
        t.recording = true
        t.wind(true)
        #expect((t.bar_display(), t.recording) == (14, false))
        t.wind(false)
        t.wind(false)
        #expect(t.position == 0)
        for _ in 0..<200 {
            t.wind(true)
        }
        #expect(t.position == MAX_POS)
        #expect(t.bar_display() == 999)
    }

    @Test func loop_start_keeps_length_and_length_has_a_bar_minimum() {
        var t = Transport()
        t.loop_start = 2 * BAR
        t.loop_end = 6 * BAR
        t.loop_start_step(BAR)
        #expect((t.loop_start_display(), t.loop_length_display()) == (4, 4))
        t.loop_length_step(-10 * BAR)
        #expect(t.loop_length_display() == 1)
        t.loop_length_step(2 * BAR)
        #expect(t.loop_length_display() == 3)
        t.loop_start_step(-100 * BAR)
        #expect(t.loop_start == 0)
    }

    @Test func pattern_bank_and_lit_button() {
        var p = Panel()
        p.press("pattern1.bankC", 0.0)
        #expect(p.rows[0].pattern == 0)
        #expect(p.rows[0].lit_button() == nil)
        p.press("pattern1.pattern3", 0.0)
        #expect(p.rows[0].pattern == 18)
        #expect(p.rows[0].lit_button() == 2)
        #expect(p.events.last == .pattern(row: 0, pattern: 18))
        #expect(p.part_name(ctl("pattern1.pattern3"), false, 0.0) == "pat_btn_3_on")
        #expect(p.part_name(ctl("pattern1.pattern1"), false, 0.0) == "pat_btn_1_off")
        #expect(p.part_name(ctl("pattern1.bankC"), false, 0.0) == "bank_btn_C_on")
        p.press("pattern4.pattern2", 0.0)
        #expect(p.focus == 3)
    }

    @Test func steps_arrows_clamp_per_pattern() {
        var p = Panel()
        for _ in 0..<40 {
            p.arrow("pattern2.steps_down")
        }
        #expect(p.display("pattern2.steps") == 1)
        #expect(p.display("pattern1.steps") == 16)
        for _ in 0..<40 {
            p.arrow("pattern2.steps_up")
        }
        #expect(p.display("pattern2.steps") == 16)
        for _ in 0..<40 {
            p.arrow("delay.steps_up")
        }
        #expect(p.display("delay.steps") == 32)
        for _ in 0..<80 {
            p.arrow("pcf.pattern_down")
        }
        #expect(p.display("pcf.pattern") == 0)
    }

    @Test func displays_are_disabled_in_pattern_mode() {
        var p = Panel()
        #expect(p.display("transport.bar") == nil)
        #expect(p.display("transport.tempo") == 140)
        p.set_switch("transport.mode", 1)
        #expect(p.display("transport.bar") == 1)
        #expect(p.display("transport.loop_length") == 4)
        p.press("transport.record", 0.0)
        #expect(p.transport.recording)
        p.press("transport.mode", 0.0)
        #expect(!p.transport.song_mode && !p.transport.recording)
    }

    @Test func mixer_pcf_and_comp_are_exclusive() {
        var p = Panel()
        p.press("mixer2.pcf", 0.0)
        #expect(p.toggle_on("mixer2.pcf") && !p.toggle_on("mixer3.pcf"))
        p.press("mixer3.pcf", 0.0)
        #expect(!p.toggle_on("mixer2.pcf") && p.toggle_on("mixer3.pcf"))
        p.press("mixer3.pcf", 0.0)
        #expect(p.pcf_id == 0)
        p.press("mixer1.comp", 0.0)
        #expect(p.comp_id == 2)
        p.press("master.comp", 0.0)
        #expect(p.comp_id == 1)
        #expect(!p.toggle_on("mixer1.comp") && p.toggle_on("master.comp"))
        // Dist is independent per channel.
        p.press("mixer1.dist", 0.0)
        p.press("mixer2.dist", 0.0)
        #expect(p.toggle_on("mixer1.dist") && p.toggle_on("mixer2.dist"))
    }

    @Test func knob_events_only_when_the_sent_value_changes() {
        var p = Panel()
        p.set_knob("tb303_1.cutoff", 500)
        p.events.removeAll()
        p.set_knob("tb303_1.cutoff", 501)
        #expect(p.events.isEmpty)
        p.set_knob("tb303_1.cutoff", 520)
        #expect(p.events == [.set(id: "tb303_1.cutoff", value: 66)])
    }

    @Test func the_legend_selects_the_instrument() {
        var p = Panel()
        #expect(p.inst808 == 1)
        p.select_instrument(true, 7)
        #expect(p.inst808 == 7)
    }

    @Test func tr909_hihats_exclude_each_other() {
        var p = Panel()
        p.inst909 = 8
        p.set_step909(3, 1)
        p.inst909 = 9
        p.set_step909(3, 2)
        #expect(p.steps909[8][3] == 0)
        #expect(p.steps909[9][3] == 2)
        p.inst909 = 1
        #expect(p.step909_new_value(3, Mods()) == 1)
    }

    @Test func running_light_inverts_the_playing_step() {
        var p = Panel()
        p.steps808[1][0] = true
        p.playing_step808 = 0
        let c = ctl("tr808.step1")
        #expect(p.part_name(c, false, 0.0) == "step808_red_off")
        p.playing_step808 = 1
        #expect(p.part_name(c, false, 0.0) == "step808_red_on")
        let c9 = ctl("tr909.step5")
        p.playing_step909 = 4
        #expect(p.part_name(c9, false, 0.0) == "step909_2")
    }

    /// task-179: the header meters have four segments; the 11 states map so that any signal
    /// lights one and the red one lights where the master's red segments do (state 9).
    @Test func header_meters_map_the_11_states_to_4_segments() {
        var p = Panel()
        let c = ctl("mixer2.meter")
        // the map is the modern skin's data (the header meters' `map` in layout.tsv)
        let seg = c.params.nums("map")!
        #expect(seg == [0.0, 1.0, 1.0, 1.0, 2.0, 2.0, 2.0, 3.0, 3.0, 4.0, 4.0])
        #expect(zip(seg, seg.dropFirst()).allSatisfy { $0 <= $1 })
        for c in controls() where c.family() == "meter_14x14_" {
            #expect(c.params.nums("map") == seg, "\(c.id)")
        }
        // the meter bytes on the original's scale (decision task-254)
        for (byte, want) in [
            (0, 0), (1, 0), (2, 1), (6, 1), (7, 2), (29, 2), (30, 3), (80, 3), (81, 4),
            (127, 4), (200, 4),
        ] as [(UInt8, Int)] {
            p.meters[c.id] = byte
            #expect(p.part_name(c, false, 0.0) == "meter_14x14_\(want)")
        }
        // the master's keep their 11 states
        let m = ctl("master.meter_l")
        for (byte, want) in [(29, 6), (30, 7), (126, 9), (127, 10)] as [(UInt8, Int)] {
            p.meters[m.id] = byte
            #expect(p.part_name(m, false, 0.0) == "meter_15x56_\(want)")
        }
    }

    /// Decision task-254: the main panel's meter state is the original's 11-frame master meter.
    @Test func main_panel_meter_state_follows_the_originals_scale() {
        let starts: [UInt8] = [0, 2, 3, 5, 7, 12, 19, 30, 49, 81, 127]
        for (s, b) in starts.enumerated() {
            #expect(meter_state(b) == UInt8(s), "byte \(b)")
            if b > 0 {
                #expect(meter_state(b - 1) == UInt8(s) - 1, "byte \(b - 1)")
            }
        }
        #expect(meter_state(127) == 10)
        #expect(meter_state(255) == 10)
    }

    /// task-253: the original's peak-meter table `sub_424220` and the frame its draw
    /// `sub_4249A8` shows, for the master's 11 frames and the header meters' 4.
    @Test func peak_meter_frames_follow_the_originals_log_scale() {
        #expect(([0, 1, 2, 3, 30, 81, 126, 127, 128, 255] as [UInt8]).map(peak_meter_level)
            == [0, 0, 18, 28, 89, 115, 126, 127, 127, 127])
        let levels = (0...127).map { peak_meter_level(UInt8($0)) }
        #expect(zip(levels, levels.dropFirst()).allSatisfy { $0 <= $1 })
        for (frames, starts) in [
            (11, [0, 2, 3, 5, 7, 12, 19, 30, 49, 81, 127]), (4, [0, 6, 26, 127]),
        ] as [(UInt16, [UInt8])] {
            for (f, b) in starts.enumerated() {
                #expect(peak_meter_frame(b, frames) == UInt16(f), "\(frames) frames, byte \(b)")
                if b > 0 {
                    #expect(peak_meter_frame(b - 1, frames) == UInt16(f) - 1,
                            "\(frames) frames, byte \(b - 1)")
                }
            }
            #expect(peak_meter_frame(255, frames) == frames - 1)
        }
        #expect(peak_meter_frame(127, 1) == 0)
    }

    /// task-179 (review round 2): a routing key shows pressed only while the mouse is down on
    /// it, in its lamp's state; the other toggles (the on/off lamps) have no pressed look.
    @Test func routing_keys_show_pressed_only_while_held() {
        var p = Panel()
        for id in ["mixer1.dist", "mixer1.pcf", "mixer1.comp", "master.comp"] {
            let c = ctl(id)
            var state = p.toggle_on(id) ? "on" : "off"
            #expect(p.part_name(c, false, 0.0) == "mixsw_\(state)", "\(id)")
            #expect(p.part_name(c, true, 0.0) == "mixsw_\(state)_pressed")
            p.press(id, 0.0)
            state = p.toggle_on(id) ? "on" : "off"
            #expect(p.part_name(c, false, 0.0) == "mixsw_\(state)", "\(id)")
        }
        #expect(!p.part_name(ctl("mixer1.mute"), true, 0.0).hasSuffix("_pressed"))
        #expect(!p.part_name(ctl("pcf.on"), true, 0.0).hasSuffix("_pressed"))
    }

    /// task-252: the original's byte-to-LED mapping (`sub_4044FD`, `sub_424D5D`) at each
    /// threshold and at 0, 18 (unity gain) and 127.
    @Test func gain_reduction_byte_to_lit_leds() {
        let firsts: [(UInt8, Int)] = [
            (2, 1), (4, 2), (6, 3), (9, 4), (16, 5), (26, 6), (44, 7), (75, 8),
        ]
        for (b, n) in firsts {
            #expect(gr_lit(b) == n, "byte \(b)")
            #expect(gr_lit(b - 1) == n - 1, "byte \(b - 1)")
        }
        #expect(gr_lit(0) == 0)
        #expect(gr_lit(1) == 0)
        #expect(gr_lit(18) == 5)
        #expect(gr_lit(126) == 8)
        #expect(gr_lit(127) == 9)
        #expect(gr_lit(255) == 9)
        // a bar: never fewer LEDs for a larger byte
        let bar = (1...255).allSatisfy { (b: Int) -> Bool in
            gr_lit(UInt8(b)) >= gr_lit(UInt8(b - 1))
        }
        #expect(bar)
    }

    /// task-252 (decision task-251): the gain-reduction LEDs are a bar from the left in the
    /// colors of their places, unlit in the same colors; task-179: the 303 has a rest LED
    /// beside the note LED.
    @Test func gain_reduction_and_rest_leds() {
        var p = Panel()
        let part = { (p: Panel, id: String) -> String in p.part_name(ctl(id), false, 0.0) }
        let lit = ["gr_led_green", "gr_led_amber", "gr_led_red"]
        let off = ["gr_led_off_g", "gr_led_off_y", "gr_led_off_r"]
        let leds = { (p: Panel) -> [String] in (1...9).map { (i: Int) -> String in part(p, "comp.gr\(i)") } }
        let want = { (n: Int) -> [String] in (0..<9).map { (i: Int) -> String in i < n ? lit[i / 3] : off[i / 3] } }
        // unity gain: LEDs 1 to 5
        p.gr_byte = 18
        #expect(leds(p) == want(5))
        // the byte at its top: all nine
        p.gr_byte = 127
        #expect(leds(p) == want(9))
        // a byte of 0 (the master's COMP off: the engine clears the byte): none
        p.gr_byte = 0
        #expect(leds(p) == want(0))
        p.gr_byte = 75
        #expect(part(p, "comp.gr8") == "gr_led_red")
        #expect(part(p, "comp.gr9") == "gr_led_off_r")
        let rest = p.synth[0].step(0).rest
        let led = { (on: Bool) in on ? "led_303_on" : "led_303_off" }
        #expect(part(p, "tb303_1.note_led") == led(!rest))
        #expect(part(p, "tb303_1.rest_led") == led(rest))
        p.press("tb303_1.note_pause", 0.0)
        #expect(part(p, "tb303_1.note_led") == led(rest))
        #expect(part(p, "tb303_1.rest_led") == led(!rest))
    }

    @Test func synth303_step_editor() {
        var p = Panel()
        p.press("tb303_1.back", 0.0)
        #expect(p.display("tb303_1.edit_step") == 16)
        p.press("tb303_1.step", 0.0)
        #expect(p.display("tb303_1.edit_step") == 1)
        // Outside pitch mode a key never advances.
        p.press("tb303_1.key7", 0.0)
        #expect(p.synth[0].step(0).note == 7)
        #expect(p.synth[0].edit == 0)
        // Pitch mode: on resets to step 1, a key advances.
        p.synth[0].edit = 5
        p.press("tb303_1.pitch_button", 0.0)
        #expect(p.synth[0].edit == 0)
        p.press("tb303_1.key4", 1.0)
        #expect((p.synth[0].patterns[0][0].note, p.synth[0].edit) == (4, 1))
        // The lit note flashes in pitch mode.
        #expect(p.synth[0].flash_until > 1.0)
        // Flags flip, rest flips, Clear empties.
        p.press("tb303_1.accent", 0.0)
        p.press("tb303_1.note_pause", 0.0)
        let s = p.synth[0].step(0)
        #expect(s.accent && !s.rest)
        p.press("tb303_1.clear", 0.0)
        #expect(p.synth[0].step(0) == Step303())
        #expect(p.synth[1].edit == 0)
    }

    @Test func every_control_has_a_part_for_its_state() {
        // A part name of the set for every control in two states.
        var p = Panel.demo()
        for pressed in [false, true] {
            for c in controls() {
                if ["knob", "fader", "display", "area"].contains(c.kind) {
                    continue
                }
                let n = p.part_name(c, pressed, 0.0)
                #expect(hasPart(n), "\(c.id): no part \(n)")
            }
            p.rows[0].bank = 2
        }
    }

    @Test func every_switch_value_draws_an_existing_part_by_the_engine_rule() {
        // A song may hold any byte in a switch's controller (task-156: a 303 waveform of 127).
        var p = Panel()
        let switches = controls().filter { ["switch", "hswitch", "vswitch"].contains($0.kind) }
        #expect(switches.count == 10)
        for c in switches {
            if c.id == "transport.mode" {
                // the mode switch shows a flag, not a controller value
                for on in [false, true] {
                    p.transport.song_mode = on
                    let n = p.part_name(c, false, 0.0)
                    #expect(n == "\(c.family())\(on ? 1 : 0)")
                    #expect(hasPart(n), "no part \(n)")
                }
                continue
            }
            for v in 0...255 {
                p.adopt(c.id, v)
                let n = p.part_name(c, false, 0.0)
                #expect(hasPart(n), "\(c.id) = \(v): no part \(n)")
                let want = c.id == "pcf.mode" ? (v == 1 ? 1 : 0) : (v != 0 ? 1 : 0)
                #expect(n == "\(c.family())\(want)", "\(c.id) = \(v)")
                // the stored value stays what the song holds (a save writes it back)
                #expect(p.switch_(c.id) == UInt8(v), "\(c.id)")
                #expect(p.value(c.id) == UInt8(v), "\(c.id)")
            }
        }
    }

    @Test func every_909_step_value_draws_the_frame_of_what_plays() {
        var p = Panel()
        let steps = controls().filter { $0.kind == "steps" && $0.section == "tr909" }
        #expect(steps.count == 16)
        for v in 0...255 {
            for playing in [nil, 3] as [Int?] {
                p.steps909[p.inst909] = [UInt8](repeating: UInt8(v), count: 16)
                p.playing_step909 = playing
                for c in steps {
                    let n = p.part_name(c, false, 0.0)
                    #expect(hasPart(n), "\(c.id) = \(v): no part \(n)")
                    // 0 dark, 1 low, 2 accent, and the flam frame for every value above 2;
                    // the playing step is inverted
                    let k = Int(c.name().dropFirst("step".count))! - 1
                    let frame: Int
                    switch (playing == k, v) {
                    case (true, 0): frame = 2
                    case (true, _): frame = 0
                    case (false, _): frame = min(v, 3)
                    }
                    #expect(n == "step909_\(frame)", "\(c.id) = \(v)")
                }
            }
        }
    }
}
