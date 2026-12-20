// the tests of crates/orb-ui/tests/wired.rs up to
// `the_songs_automation_moves_a_knob_on_after_a_double_click`, under their names. The panel is
// wired to a real player, headless: pointer events run through the controller at 1:1, each
// one a frame that ends with `Link.sync`, as `App::show` ends; the link sends the original
// panel's messages to a real `RBPlayer.Player`, and the test drives the audio callback
// (`Audio.renderI16`) itself, one engine call (1024 frames) at a time. What the panel sent is
// read from `Link.log`; what the engine did is read from the snapshot and from the engine's
// pattern arrays.
//
// The tests after it (whole patterns, copy, paste, cut, duplicate and Undo) come with the Edit
// menu.
//
// In `the_mode_switch_changes_mode_while_playing_and_space_plays_and_stops` the computer
// keyboard's Space (Play when stopped, Stop otherwise) is a click on Play, then on Stop: the
// keyboard is left out, and the two send what Space sends there.
//
// The 909 test's command key (Cmd on macOS, Ctrl elsewhere) is the original's Ctrl, given as
// `Mods(ctrl:)` (see InteractionTests).

import Foundation
import RBEngine
import RBPlayer
import RBSong
import RBTestKit
import Testing
@testable import RBPanel

private let tables = Tables()

/// A corpus song (`Corpus/songs/...`), read and converted. (`session::load_song`)
private func load_song(_ path: String) -> RBEngine.Song {
    let url = engineRepoRoot.appendingPathComponent("Corpus/songs").appendingPathComponent(path)
    let data = [UInt8](try! Data(contentsOf: url))
    return try! convert(try! RBSong.Song.parse(data))
}

private final class Harness {
    let ctl = Controller()
    let link: Link
    let audio: Audio
    var time: Double = 0
    var pos = Pos2(0, 0)

    var panel: Panel {
        get { ctl.panel }
        set { ctl.panel = newValue }
    }

    /// A panel on a new empty song.
    init() {
        let (l, a) = Link.make(tables, kit)
        link = l
        audio = a
        link.log = []
        ctl.link = link
        calls(1)
        _ = take_log()
    }

    /// A panel on a corpus song, loaded and made current.
    convenience init(song path: String) {
        self.init()
        load(path)
    }

    func load(_ path: String) {
        try! link.load(load_song(path), kit, &ctl.panel)
        calls(2)
        _ = take_log()
    }

    /// The end of a frame: what the panel did goes out, what the engine did comes in.
    func sync() {
        link.sync(&ctl.panel)
    }

    func frame() {
        time += 0.016
        ctl.frame(time: time)
        sync()
    }

    /// Runs `n` engine calls (the audio callback), then a UI frame that takes the snapshot.
    /// Returns the output.
    @discardableResult
    func calls(_ n: Int) -> [Int16] {
        var out: [Int16] = []
        var buf = [Int16](repeating: 0, count: 2 * audio.callFrames)
        for _ in 0..<n {
            audio.renderI16(&buf)
            out += buf
        }
        frame()
        return out
    }

    func snap() -> Snapshot {
        link.player_().snapshot()
    }

    /// The messages sent since the last call.
    func take_log() -> [Msg] {
        let l = link.log ?? []
        link.log = []
        return l
    }

    /// The engine's pattern array of row `r`.
    func engine_patterns(_ r: Int) -> [UInt8] {
        var p: [UInt8] = []
        _ = audio.currentSong.frame.devices.channels[r].patternsMut { p = $0 }
        return p
    }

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
        sync()
    }

    func down(_ mods: Mods = Mods()) {
        time += 0.016
        ctl.pointerDown(mods: mods, time: time)
        sync()
    }

    func up() {
        time += 0.016
        ctl.pointerUp(time: time)
        sync()
    }

    func click_at(_ p: Pos2) {
        move_to(p)
        down()
        up()
    }

    func click(_ id: String) {
        click_at(Harness.center(id))
    }

    /// Two clicks on the knob `id` within 0.1 s: a double click. Waits 0.4 s first, for the
    /// clicks before it to expire.
    func double_click_knob(_ id: String) {
        for _ in 0..<25 {
            frame()
        }
        let p = Harness.center_of("knob", id)
        click_at(p)
        click_at(p)
    }

    /// Drags a knob or fader `dy` panel units up (negative: down) from its center.
    func drag(_ id: String, _ dy: Float) {
        let start = Harness.center(id)
        move_to(start)
        down()
        move_to(Pos2(start.x, start.y - dy))
        up()
    }
}

/// A device message.
private func dev(_ d: Device, _ sub: UInt8, _ data: [UInt8]) -> Msg {
    .device(dev: d.id, sub: sub, data: data)
}

private func global(_ id: UInt8, _ value: UInt32) -> Msg {
    .global(id: id, value: value)
}

private let BAR32 = UInt32(BAR)

// ---- the list of controls and what they send ---------------------------------------------

/// The `{ctrl, v}` sub of the devices that have one.
private func sub_of(_ d: Device) -> UInt8 {
    param_sub(d)!
}

/// Every knob, fader and switch that sends a device `{ctrl, v}`: control id, device,
/// controller.
private func param_controls() -> [(String, Device, UInt8)] {
    var v: [(String, Device, UInt8)] = []
    for (k, d) in [(1, Device.tb303_1), (2, .tb303_2)] {
        for (n, c) in [("wave", 8), ("tune", 2), ("cutoff", 3), ("reso", 4), ("envmod", 5),
                       ("decay", 6), ("accent", 7)] as [(String, UInt8)] {
            v.append(("tb303_\(k).\(n)", d, c))
        }
    }
    let tr808: [(String, UInt8)] = [
        ("ac_level", 2), ("bd_level", 3), ("bd_tone", 4), ("bd_decay", 5), ("sd_level", 6),
        ("sd_tone", 7), ("sd_snappy", 8), ("lt_level", 9), ("lt_tuning", 10),
        ("slot3_switch", 11), ("mt_level", 12), ("mt_tuning", 13), ("slot4_switch", 14),
        ("ht_level", 15), ("ht_tuning", 16), ("slot5_switch", 17), ("rs_level", 18),
        ("slot6_switch", 19), ("cp_level", 20), ("slot7_switch", 21), ("cb_level", 22),
        ("cy_level", 23), ("cy_tone", 24), ("cy_decay", 25), ("oh_level", 26),
        ("oh_decay", 27), ("ch_level", 28),
    ]
    for (n, c) in tr808 {
        v.append(("tr808.\(n)", .tr808, c))
    }
    let tr909: [(String, UInt8)] = [
        ("ac_level", 2), ("bd_level", 3), ("bd_tune", 4), ("bd_attack", 5), ("bd_decay", 6),
        ("sd_level", 7), ("sd_tune", 8), ("sd_tone", 9), ("sd_snappy", 10), ("lt_level", 11),
        ("lt_tune", 12), ("lt_decay", 13), ("mt_level", 14), ("mt_tune", 15),
        ("mt_decay", 16), ("ht_level", 17), ("ht_tune", 18), ("ht_decay", 19),
        ("rs_level", 20), ("cp_level", 21), ("hh_level", 22), ("ch_decay", 23),
        ("oh_decay", 24), ("cc_level", 25), ("cc_tune", 26), ("rc_level", 27),
        ("rc_tune", 28), ("flam", 29),
    ]
    for (n, c) in tr909 {
        v.append(("tr909.\(n)", .tr909, c))
    }
    let fx: [(String, Device, UInt8)] = [
        ("delay.on", .delay, 0), ("delay.triplet", .delay, 2), ("delay.feedback", .delay, 3),
        ("delay.pan", .delay, 4), ("dist.on", .distortion, 0), ("dist.amount", .distortion, 1),
        ("dist.shape", .distortion, 2), ("comp.on", .compressor, 0),
        ("comp.ratio", .compressor, 1), ("comp.threshold", .compressor, 2), ("pcf.on", .pcf, 0),
        ("pcf.freq", .pcf, 1), ("pcf.q", .pcf, 2), ("pcf.amt", .pcf, 3), ("pcf.dec", .pcf, 5),
        ("pcf.mode", .pcf, 6),
    ]
    v += fx
    return v
}

/// The controls with no message: UI state, a display, a meter, or sent by other paths.
private let OTHER = ["tr808.mod_view", "tr909.flam_button", "tr909.flam"]

/// The live byte index of a device's controller in the snapshot's live block.
private func live_index(_ d: Device, _ ctrl: UInt8) -> Int {
    d == .tr909 ? Tr909Device.internalIndex(Int(ctrl)) : Int(ctrl)
}

/// The max |sample| of an output.
private func peak(_ o: [Int16]) -> Int {
    o.map { abs(Int($0)) }.max() ?? 0
}

private func knob_ids() -> [String] {
    controls().filter { $0.kind == "knob" }.map(\.id)
}

/// The engine's value of the knob `id`, from the snapshot.
private func engine_knob(_ h: Harness, _ id: String) -> UInt8 {
    let s = h.snap()
    let (section, name) = split_once(id)!
    if id == "transport.shuffle" {
        return s.shuffle
    } else if section.hasPrefix("mixer") {
        let ch = s.mixer.channel(Int(section.dropFirst("mixer".count))! - 1)
        return name == "pan" ? ch.pan : ch.send
    } else {
        let (d, ctrl) = link_controls()[id]!
        return s.live(d)[live_index(d, ctrl)]
    }
}

@Suite struct WiredTests {
    @Test func every_knob_fader_and_switch_sends_its_device_message_and_the_engine_takes_it() {
        let h = Harness()
        for (id, d, ctrl) in param_controls() {
            let c = controls().first { $0.id == id && $0.kind != "trigger" }!
            _ = h.take_log()
            switch c.kind {
            // up, or down from the top
            case "knob":
                let up = h.panel.knob(id) < 500
                h.drag(id, up ? 20 : -20)
            case "hswitch", "vswitch":
                // the half that changes the value
                let one = h.panel.switch_(id) == 1
                let (fx, fy): (Float, Float) = c.kind == "hswitch"
                    ? (one ? 0.25 : 0.75, 0.5) : (0.5, one ? 0.25 : 0.75)
                h.click_at(Pos2(c.x + c.w * fx, c.y + c.h * fy))
            case "fader":
                let up = h.panel.fader(id) < 500
                h.drag(id, up ? 12 : -12)
            case "toggle":
                h.click(id)
            default:
                Issue.record("\(id): kind \(c.kind)")
            }
            let value: UInt8
            switch c.kind {
            case "knob": value = UInt8(knob_send(h.panel.knob(id)))
            case "fader": value = UInt8(fader_send(h.panel.fader(id)))
            case "toggle": value = h.panel.toggle_on(id) ? 1 : 0
            default: value = h.panel.switch_(id)
            }
            let log = h.take_log()
            // a fader pressed off its handle first jumps to the pointer: its last value counts
            #expect(log.last == dev(d, sub_of(d), [ctrl, value]), "\(id): wrong message")
            let all = c.kind == "fader" ? 2 : 1
            #expect(log.count <= all, "\(id): \(log)")
            h.calls(2)
            #expect(h.snap().live(d)[live_index(d, ctrl)] == value,
                    "\(id): the engine did not take \(value)")
        }
        // every control of those kinds is in the list or in OTHER
        let listed = param_controls().map(\.0)
        for c in controls()
        where ["knob", "fader", "hswitch", "vswitch"].contains(c.kind)
            && (c.section.hasPrefix("tb303")
                || ["tr808", "tr909", "delay", "dist", "comp", "pcf"].contains(c.section))
        {
            #expect(listed.contains(c.id) || OTHER.contains(c.id), "\(c.id) has no entry")
        }
    }

    @Test func the_flam_knob_the_mod_view_and_the_flam_button() {
        let h = Harness()
        // The 909 flam knob is controller 29 of the 909.
        h.drag("tr909.flam", 10)
        let v = knob_send(h.panel.knob("tr909.flam"))
        #expect(h.take_log() == [dev(.tr909, 74, [29, UInt8(v)])])
        // The mod's window and the Flam button are UI state: nothing is sent.
        h.click("tr808.mod_view")
        h.click("tr909.flam_button")
        #expect(h.take_log() == [])
    }

    @Test func the_mixer_sends_msg_145_and_147() {
        let h = Harness()
        for c in UInt8(0)..<4 {
            let n = c + 1
            // (control, field k of msg 147): mute 0, level 1, pan 2, delay send 3, dist 4
            _ = h.take_log()
            h.click("mixer\(n).mute")
            #expect(h.take_log() == [dev(.mixer, 147, [c, 0, 0])], "mute \(n)")
            h.click("mixer\(n).mute")
            _ = h.take_log()
            // a press off the handle jumps it to the pointer, the drag then moves it: two values
            h.drag("mixer\(n).level", 12)
            let lv = fader_send(h.panel.fader("mixer\(n).level"))
            let log = h.take_log()
            #expect(log.last == dev(.mixer, 147, [c, 1, UInt8(lv)]))
            #expect(log.allSatisfy { m in
                if case .device(0, 147, let data) = m { return Array(data[..<2]) == [c, 1] }
                return false
            })
            h.drag("mixer\(n).pan", 20)
            let pv = knob_send(h.panel.knob("mixer\(n).pan"))
            #expect(h.take_log() == [dev(.mixer, 147, [c, 2, UInt8(pv)])])
            h.drag("mixer\(n).delay", 20)
            let dv = knob_send(h.panel.knob("mixer\(n).delay"))
            #expect(h.take_log() == [dev(.mixer, 147, [c, 3, UInt8(dv)])])
            h.click("mixer\(n).dist")
            #expect(h.take_log() == [dev(.mixer, 147, [c, 4, 1])])
            // PCF and Comp are exclusive ids: c + 1 and c + 2
            h.click("mixer\(n).pcf")
            #expect(h.take_log() == [dev(.mixer, 145, [2, c + 1])])
            h.click("mixer\(n).comp")
            #expect(h.take_log() == [dev(.mixer, 145, [1, c + 2])])
            h.calls(2)
            let m = h.snap().mixer
            let ch = m.channel(Int(c))
            #expect(m.pcfId == c + 1 && m.compId == c + 2 && ch.dist == 1 && ch.enabled == 1)
            #expect(Int(ch.level) == fader_send(h.panel.fader("mixer\(n).level")))
            #expect(Int(ch.pan) == knob_send(h.panel.knob("mixer\(n).pan")))
            #expect(Int(ch.send) == knob_send(h.panel.knob("mixer\(n).delay")))
            // the radio switches turn off with a second click
            h.click("mixer\(n).pcf")
            #expect(h.take_log() == [dev(.mixer, 145, [2, 0])])
            h.click("mixer\(n).comp")
            #expect(h.take_log() == [dev(.mixer, 145, [1, 0])])
        }
        // the master: the fader is id 0, its Comp switch the compressor id 1
        h.drag("master.fader", 10)
        let v = fader_send(h.panel.fader("master.fader"))
        #expect(h.take_log().last == dev(.mixer, 145, [0, UInt8(v)]))
        h.click("master.comp")
        #expect(h.take_log() == [dev(.mixer, 145, [1, 1])])
        h.calls(2)
        let m = h.snap().mixer
        #expect(Int(m.master) == v && m.compId == 1)
    }

    @Test func the_effect_arrows_send_steps_and_the_pcf_wave() {
        let h = Harness()
        h.click("delay.steps_up")
        h.click("delay.steps_down")
        h.click("delay.steps_down")
        #expect(h.take_log() == [dev(.delay, 84, [1, 4]), dev(.delay, 84, [1, 3]),
                                 dev(.delay, 84, [1, 2])])
        // the panel shows the engine's wave (the new song's default, 24) and steps from there
        let wave = h.snap().live(.pcf)[4]
        #expect(h.panel.display("pcf.pattern") == Int(wave))
        h.click("pcf.pattern_up")
        h.click("pcf.pattern_up")
        #expect(h.take_log() == [dev(.pcf, 114, [4, wave + 1]), dev(.pcf, 114, [4, wave + 2])])
        h.calls(2)
        let s = h.snap()
        #expect(s.live(.delay)[1] == 2)
        #expect(s.live(.pcf)[4] == wave + 2)
        #expect(h.panel.display("delay.steps") == 2)
        #expect(h.panel.display("pcf.pattern") == Int(wave) + 2)
    }

    @Test func the_transport_sends_msg_35() {
        let h = Harness()
        h.click("transport.mode")
        h.click("transport.loop")
        h.click("transport.tempo_up")
        h.drag("transport.shuffle", 10)
        let shuffle = UInt32(knob_send(h.panel.knob("transport.shuffle")))
        h.click("transport.loop_start_up")
        h.click("transport.loop_length_up")
        h.click("transport.ff")
        h.click("transport.bar_up")
        h.click("transport.record")
        h.click("transport.record")
        h.click("transport.play")
        h.calls(2)
        #expect(h.take_log() == [
            global(0, 1),
            global(3, 1),
            global(4, 141_000),
            global(20, shuffle),
            // loop start up: {12, start} then {16, end} (the new song's loop is bar 1, one
            // bar long: the length is kept)
            global(12, BAR32),
            global(16, 2 * BAR32),
            // length up
            global(16, 3 * BAR32),
            // fast forward 10 bars, bar up
            global(8, 10 * BAR32),
            global(8, 11 * BAR32),
            global(2, 1),
            global(2, 0),
            global(1, 1),
        ])
        let s = h.snap()
        #expect(s.playing && s.songMode && s.loopOn)
        #expect(s.tempo == 141_000 && UInt32(s.shuffle) == shuffle && s.loopStart == BAR32
            && s.loopEnd == 3 * BAR32)
        // Stop while playing is {1, 0}; stopped, Stop locates ({8, t}) to the loop start, then
        // to 0
        h.click("transport.stop")
        #expect(h.take_log() == [global(1, 0)])
        h.calls(2)
        #expect(!h.snap().playing)
        h.click("transport.stop")
        h.click("transport.stop")
        h.calls(2)
        let log = h.take_log()
        #expect(log.count == 2)
        if case .global(8, _) = log.first {} else { Issue.record("\(log)") }
        #expect(log.last == global(8, 0))
        #expect(h.snap().tick == 0)
        #expect(h.panel.display("transport.bar") == 1)
    }

    @Test func the_pattern_sections_send_the_selection_the_header_and_the_switch() {
        let h = Harness()
        for (r, d) in ROW_DEVICES.enumerated() {
            let n = r + 1
            let (hdr, base): (UInt8, UInt8) = r < 2 ? (42, 40) : r == 2 ? (59, 57) : (76, 74)
            _ = h.take_log()
            // bank C, button 3: pattern 18; the bank click alone sends nothing
            h.click("pattern\(n).bankC")
            #expect(h.take_log() == [])
            h.click("pattern\(n).pattern3")
            #expect(h.take_log() == [dev(d, base, [1, 18])])
            // Shuffle and Steps are the header of the selected pattern
            h.click("pattern\(n).shuffle")
            h.click("pattern\(n).steps_down")
            #expect(h.take_log() == [dev(d, hdr, [18, 0, 1]), dev(d, hdr, [18, 1, 15])])
            // on/off is controller 0
            h.click("pattern\(n).on")
            #expect(h.take_log() == [dev(d, base, [0, 0])])
            h.calls(2)
            let live = h.snap().live(d)
            #expect([live[0], live[1]] == [0, 18])
            // the engine holds the header
            let pat = h.engine_patterns(r)
            let len = r < 2 ? 98 : 194
            #expect(Array(pat[18 * len..<18 * len + 2]) == [1, 15], "row \(n)")
        }
    }

    /// The 808's and the 909's BD step 2 on their strips.
    private func edit_pattern_32_steps(_ h: Harness) {
        h.click("tb303_1.key7")
        h.click("tb303_2.key7")
        let o = TR808_ORIGIN
        h.click_at(Pos2(o.0 + 16 + 8, o.1 + 91 + 8))
        let p = TR909_ORIGIN
        h.click_at(Pos2(p.0 + 29 + 10, p.1 + 86 + 8))
    }

    @Test func pattern_32_on_every_row_stopped_and_playing_does_not_panic() {
        // task-077: fill_views read 12-byte drum steps on the 303 rows and ran past pattern 31
        let h = Harness()
        for playing in [false, true] {
            if playing {
                h.click("transport.play")
            }
            for n in 1...4 {
                // bank D, button 8: pattern 32 (index 31)
                h.click("pattern\(n).bankD")
                h.click("pattern\(n).pattern8")
                h.calls(2)
            }
            // edit a step of pattern 32 on each row
            edit_pattern_32_steps(h)
            h.calls(4)
            // the 808 step toggles (1, then 0); the 909 BD step cycles off, low (1), high (2)
            let want: [UInt8] = playing ? [7, 7, 0, 2] : [7, 7, 1, 1]
            for (r, w) in want.enumerated() {
                let len = r < 2 ? 98 : 194
                #expect(h.panel.rows[r].pattern == 31, "row \(r)")
                let pat = h.engine_patterns(r)
                #expect(pat.count == 32 * len)
                // 303: the note of step 1 at 2; drums: the BD column (1) of step 1 at 2 + 1
                let at = 31 * len + (r < 2 ? 2 : 3)
                #expect(pat[at] == w, "row \(r) playing \(playing)")
                #expect(h.link.patterns()[r][at] == w, "row \(r) link")
            }
        }
        h.click("transport.stop")
        h.calls(2)
    }

    @Test func a_song_whose_pattern_select_is_past_31_opens_on_pattern_32() {
        // task-077: the select byte of a song file was stored unclamped
        for byte: UInt8 in [32, 255] {
            let h = Harness()
            var song = load_song("shipped/Calm.rbs")
            song.tb303[0].params[1] = byte
            song.tb303[1].params[1] = byte
            song.tr808.params[1] = byte
            song.tr909.params[1] = byte
            try! h.link.load(song, kit, &h.ctl.panel)
            for r in 0..<4 {
                #expect(h.panel.rows[r].pattern == 31, "row \(r) byte \(byte)")
            }
            h.calls(2)
            edit_pattern_32_steps(h)
            h.click("transport.play")
            h.calls(4)
        }
    }

    @Test func the_303_step_editor_edits_the_pattern_as_the_original() {
        let h = Harness()
        // key 7 (G) on the edit step 1 of pattern 0: sub 45 {pattern, step, field 0 note, 7}
        h.click("tb303_1.key7")
        // (`tb303_1.accent` is both the accent knob and the accent button)
        h.click_at(Harness.center_of("trigger", "tb303_1.accent"))
        h.click("tb303_1.slide")
        h.click("tb303_1.up")
        h.click("tb303_1.down")
        h.click("tb303_1.note_pause")
        // a new song's steps are rests: Note/Pause flips "rest" to 0
        #expect(h.take_log() == [
            [0, 0, 0, 7], [0, 0, 2, 1], [0, 0, 1, 1], [0, 0, 3, 1], [0, 0, 4, 1], [0, 0, 5, 0],
        ].map { dev(.tb303_1, 45, $0) })
        // Step moves the edit step (nothing is sent); pitch mode on goes back to step 1 and a
        // key there advances
        h.click("tb303_1.step")
        #expect(h.panel.display("tb303_1.edit_step") == 2)
        h.click_at(Harness.center("tb303_1.pitch_button"))
        #expect(h.panel.display("tb303_1.edit_step") == 1)
        h.click("tb303_1.key2")
        h.click("tb303_1.key4")
        #expect(h.take_log() == [[0, 0, 0, 2], [0, 1, 0, 4]].map { dev(.tb303_1, 45, $0) })
        h.calls(2)
        let pat = h.engine_patterns(0)
        // step 1: the flags set above, and the note 2 the pitch-mode key wrote over the 7
        #expect(Array(pat[2..<8]) == [2, 1, 1, 1, 1, 0])
        #expect(Array(pat[8..<14]) == [4, 0, 0, 0, 0, 1], "step 2 key 4")
        // The other 303 is untouched
        #expect(Array(h.engine_patterns(1)[2..<8]) == Array(h.link.patterns()[1][2..<8]))
        // Clear sends the whole pattern: sub 44 {pattern, 98 bytes}, steps note 0 and rest on
        h.click("tb303_1.clear")
        let log = h.take_log()
        #expect(log.count == 1)
        guard case .device(1, 44, let data)? = log.first else {
            Issue.record("\(log)")
            return
        }
        #expect(data.count == 1 + 98)
        #expect(data[0] == 0)
        for s in 0..<16 {
            #expect(Array(data[1 + 2 + 6 * s..<1 + 8 + 6 * s]) == [0, 0, 0, 0, 0, 1])
        }
        h.calls(2)
        let cleared = h.engine_patterns(0)
        #expect(Array(cleared[..<98]) == Array(data[1...]), "the engine has the cleared pattern")
    }

    @Test func the_808_step_buttons_edit_the_selected_instrument_live() {
        let h = Harness()
        let o = TR808_ORIGIN
        let strip = { (step: Int) in Pos2(o.0 + 16 + 16 * Float(step) + 8, o.1 + 91 + 8) }
        // BD is selected at start: instrument 1. Drag over steps 1..4 from an empty step lights
        // all.
        h.move_to(strip(0))
        h.down()
        h.move_to(strip(3))
        h.up()
        #expect(h.take_log() == (UInt8(0)..<4).map { dev(.tr808, 62, [0, $0, 1, 1]) })
        // select the snare from the legend row (x 10 + 22 i) and set step 5
        h.click_at(Pos2(o.0 + 10 + 22 * 2 + 11, o.1 + 78))
        h.click_at(strip(4))
        #expect(h.take_log() == [dev(.tr808, 62, [0, 4, 2, 1])])
        // a click on a lit step erases it
        h.click_at(strip(0))
        #expect(h.take_log() == [dev(.tr808, 62, [0, 0, 2, 1])])
        h.click_at(strip(4))
        #expect(h.take_log() == [dev(.tr808, 62, [0, 4, 2, 0])])
        h.calls(2)
        let pat = h.engine_patterns(2)
        // step s, instrument i at 2 + 12 s + i
        for s in 0..<4 {
            #expect(pat[2 + 12 * s + 1] == 1, "BD step \(s)")
        }
        #expect(pat[2 + 12 * 4 + 2] == 0)
        #expect(pat[2] == 0)
    }

    @Test func the_909_step_buttons_send_the_values_of_the_modifiers_and_clear_the_other_hihat() {
        let h = Harness()
        let o = TR909_ORIGIN
        let strip = { (step: Int) in Pos2(o.0 + 29 + 21 * Float(step) + 10, o.1 + 86 + 8) }
        func click_mods(_ p: Pos2, _ m: Mods) {
            h.move_to(p)
            h.down(m)
            h.up()
        }
        // BD (selected at start): off -> low -> high -> off
        h.click_at(strip(0))
        h.click_at(strip(0))
        h.click_at(strip(0))
        #expect(h.take_log() == [1, 2, 0].map { dev(.tr909, 79, [0, 0, 1, $0]) })
        // the original's Ctrl: 1, Alt: 2, both: flam 3
        click_mods(strip(1), Mods(ctrl: true))
        click_mods(strip(2), Mods(alt: true))
        click_mods(strip(3), Mods(ctrl: true, alt: true))
        #expect(h.take_log() == [(1, 1), (2, 2), (3, 3)].map { dev(.tr909, 79, [0, $0.0, 1, $0.1]) })
        // CH (instrument 8) on step 5, then OH (9) on the same step clears the CH: two messages
        h.click_at(Pos2(o.0 + 236 + 21 * 2 + 10, o.1 + 11))
        #expect(h.panel.inst909 == 8)
        h.click_at(strip(4))
        h.click_at(Pos2(o.0 + 236 + 21 * 3 + 10, o.1 + 11))
        #expect(h.panel.inst909 == 9)
        _ = h.take_log()
        h.click_at(strip(4))
        #expect(h.take_log() == [dev(.tr909, 79, [0, 4, 9, 1]), dev(.tr909, 79, [0, 4, 8, 0])])
        h.calls(2)
        let pat = h.engine_patterns(3)
        let at = { (s: Int, i: Int) in pat[2 + 12 * s + i] }
        #expect([at(1, 1), at(2, 1), at(3, 1)] == [1, 2, 3])
        #expect([at(4, 8), at(4, 9)] == [0, 1])
    }

    @Test func edits_are_heard_on_the_next_pass_of_the_pattern() {
        let h = Harness()
        // the empty song is silent
        h.click("transport.play")
        let silent = h.calls(40)
        #expect(silent.allSatisfy { $0 == 0 }, "an empty song is silent")
        // light BD steps 1, 5, 9, 13 of the 808 while it plays
        let o = TR808_ORIGIN
        for s in [0, 4, 8, 12] {
            h.click_at(Pos2(o.0 + 16 + 16 * Float(s) + 8, o.1 + 99))
        }
        // up to a pass of the pattern later (16 steps = one bar = 75 calls at 140 BPM)
        let heard = h.calls(80)
        #expect(heard.contains { $0 != 0 }, "the BD is heard")
        // the pattern lights follow playback: the running light is on a step
        var steps: [Int?] = []
        for _ in 0..<40 {
            h.calls(1)
            steps.append(h.panel.playing_step808)
        }
        #expect(steps.contains { $0 != nil })
        #expect(zip(steps, steps.dropFirst()).contains { $0 != $1 }, "it moves")
    }

    @Test func a_new_pattern_starts_at_the_bar_line_but_the_panel_shows_it_at_once() {
        let h = Harness()
        let o = TR808_ORIGIN
        // pattern 0: BD on step 1; pattern 1 stays empty
        h.click_at(Pos2(o.0 + 16 + 8, o.1 + 99))
        h.click("transport.play")
        h.calls(30)
        #expect(h.snap().pattern(2) == 0)
        h.click("pattern3.pattern2")
        #expect(h.panel.rows[2].pattern == 1)
        // the strip shows pattern 1 (empty) at once
        h.calls(1)
        #expect(!h.panel.steps808[1][0])
        // still the old pattern for part of the bar, the new one after the bar line
        var change: (Int, Int32)?
        for i in 0..<120 {
            h.calls(1)
            let s = h.snap()
            if s.pattern(2) == 1 {
                change = (i, s.tick)
                break
            }
        }
        guard let (i, tick) = change else {
            Issue.record("the pattern changes")
            return
        }
        #expect(i > 0, "not at once")
        #expect(Int(tick) % BAR < 24, "at the bar line: tick \(tick)")
        // and back to pattern 0: the strip shows its BD again
        h.click("pattern3.pattern1")
        h.calls(1)
        #expect(h.panel.steps808[1][0])
    }

    // ---- songs ------------------------------------------------------------------------------

    @Test func a_shipped_song_plays_in_song_mode_and_the_panel_follows() {
        let h = Harness(song: "shipped/Fast Forward.rbs")
        let s0 = h.snap()
        #expect(s0.songMode && !s0.playing)
        #expect(h.panel.transport.song_mode)
        h.click("transport.play")
        var out: [Int16] = []
        var max_bar = 0
        var patterns_seen = Set<[Int]>()
        var steps808 = Set<Int>()
        var meter: UInt8 = 0
        for _ in 0..<600 {
            out += h.calls(1)
            let s = h.snap()
            if s.frames <= h.link.adopts_after() {
                continue  // the call before the commands show (the panel keeps its own values)
            }
            // the panel shows the engine's position, bar and tempo
            #expect(h.panel.transport.position == Int(s.tick))
            #expect(h.panel.display("transport.bar") == Int(s.tick) / BAR + 1)
            #expect(h.panel.transport.tempo == Int(s.tempo))
            #expect(h.panel.transport.playing)
            max_bar = max(max_bar, Int(s.tick) / BAR)
            for r in 0..<4 {
                // the selected pattern of each section follows the song's live pattern
                let live = s.live(ROW_DEVICES[r])[1]
                #expect(h.panel.rows[r].pattern == live, "row \(r)")
                patterns_seen.insert([r, Int(live)])
            }
            steps808.insert(h.panel.playing_step808 ?? -1)
            meter = max(meter, h.panel.meters["master.meter_l"]!)
        }
        #expect(peak(out) > 1000, "the song is heard")
        #expect(max_bar >= 6, "bar \(max_bar)")
        #expect(patterns_seen.count > 4, "the pattern buttons moved")
        #expect(steps808.count > 8, "the 808 running light moves")
        #expect(meter > 0, "the master meter moves")
        #expect(h.snap().faultedCalls == 0)
        // Stop: the song stops
        h.click("transport.stop")
        h.calls(2)
        #expect(!h.snap().playing)
        #expect(!h.panel.transport.playing)
    }

    @Test func a_shipped_song_plays_in_pattern_mode_and_the_switch_follows() {
        let h = Harness(song: "shipped/Calm.rbs")
        // to pattern mode before playing: the selected patterns loop
        h.click("transport.mode")
        #expect(!h.panel.transport.song_mode)
        h.click("transport.play")
        let out = h.calls(200)
        let s = h.snap()
        #expect(s.playing && !s.songMode)
        #expect(peak(out) > 1000, "the patterns are heard")
        #expect(h.panel.display("transport.bar") == nil, "disabled in pattern mode")
        // a pattern chosen by hand plays after the bar line and stays
        let before = s.pattern(0)
        h.click("pattern1.pattern8")
        h.calls(100)
        #expect(h.snap().pattern(0) == 7)
        #expect(before != 7)
        h.calls(100)
        #expect(h.snap().pattern(0) == 7)
    }

    @Test func msg_35_widths_and_record_off_messages() {
        // ids 4, 8, 12, 16 carry a big-endian u32, the others one byte
        #expect(global(4, 141_000).encode() == [35, 4, 0, 2, 38, 200])
        #expect(global(8, 768).encode() == [35, 8, 0, 0, 3, 0])
        #expect(global(12, 768).encode() == [35, 12, 0, 0, 3, 0])
        #expect(global(16, 1536).encode() == [35, 16, 0, 0, 6, 0])
        #expect(global(1, 1).encode() == [35, 1, 1])
        #expect(global(20, 84).encode() == [35, 20, 84])
        // rewind, fast forward, bar down and Stop turn record off: `{2, 0}` before the move
        let h = Harness()
        h.click("transport.mode")
        for (id, then) in [
            ("transport.rewind", global(8, 0)),
            ("transport.ff", global(8, 10 * BAR32)),
            ("transport.bar_down", global(8, 9 * BAR32)),
        ] {
            h.click("transport.record")
            _ = h.take_log()
            h.click(id)
            #expect(h.take_log() == [global(2, 0), then], "\(id)")
        }
        h.click("transport.record")
        _ = h.take_log()
        h.click("transport.stop")
        #expect(h.take_log().first == global(2, 0))
        // bar up keeps record on
        h.click("transport.record")
        _ = h.take_log()
        h.click("transport.bar_up")
        #expect(h.take_log().count == 1)
    }

    @Test func the_panel_ignores_snapshots_older_than_its_commands() {
        let h = Harness()
        h.calls(3)
        let before = h.snap().frames
        h.click("delay.on")
        // the call that has started when the commands are pushed does not drain them: its
        // snapshot (before + one call) is not taken, the one after it is
        #expect(h.link.adopts_after() == before + UInt64(h.audio.callFrames))
        let on = h.panel.toggle_on("delay.on")
        h.calls(1)
        #expect(h.panel.toggle_on("delay.on") == on)
        h.calls(2)
        #expect(h.panel.toggle_on("delay.on") == on)
        #expect(h.snap().live(.delay)[0] == (on ? 1 : 0))
    }

    @Test func load_sends_the_events_the_panel_had_first() {
        let h = Harness()
        h.move_to(Harness.center("transport.loop"))
        h.down()
        // an event still in the panel when a song is loaded is sent, not dropped with the panel
        h.ctl.panel.events.append(.set(id: "transport.shuffle", value: 40))
        _ = h.take_log()
        try! h.link.load(load_song("shipped/Calm.rbs"), kit, &h.ctl.panel)
        #expect(h.take_log() == [global(20, 40)])
    }

    @Test func the_mode_switch_changes_mode_while_playing_and_space_plays_and_stops() {
        // Calm has no PCF: the PCF's step after a return to pattern mode while playing differs
        // from the original's (task-069), so a song with a PCF is not used for this switch.
        let h = Harness(song: "shipped/Calm.rbs")
        // Space, stopped: Play
        h.click("transport.play")
        #expect(h.take_log() == [global(1, 1)])
        let a = h.calls(50)
        #expect(h.snap().playing && h.snap().songMode)
        #expect(peak(a) > 0)
        h.click("transport.mode")
        h.calls(2)
        // pattern mode turns record off (`sub_42A058`, 0x42A4CC), whatever record was
        #expect(h.take_log() == [global(0, 0), global(2, 0)])
        let s = h.snap()
        #expect(s.playing && !s.songMode && !h.panel.transport.song_mode)
        #expect(peak(h.calls(50)) > 0, "the patterns play on")
        h.click("transport.mode")
        h.calls(50)
        #expect(h.snap().songMode && h.panel.transport.song_mode)
        #expect(h.snap().faultedCalls == 0)
        // Space, playing: Stop
        h.click("transport.stop")
        h.calls(2)
        #expect(!h.snap().playing)
    }

    /// task-090: a song loaded while another plays stops it and becomes current at once,
    /// stopped.
    @Test func a_song_loaded_while_another_plays_stops_it() {
        let h = Harness(song: "shipped/Calm.rbs")
        h.click("transport.play")
        h.calls(20)
        let g = h.snap().generation
        h.load("shipped/Fast Forward.rbs")
        h.calls(3)
        var s = h.snap()
        #expect(!s.pending && !s.playing && s.generation == g + 1)
        #expect(s.tick == 0)
        // the panel shows the new song; Play starts it
        let tempo = h.panel.transport.tempo
        h.click("transport.play")
        h.calls(3)
        s = h.snap()
        #expect(!s.pending && s.generation == g + 1 && s.playing)
        #expect(h.panel.transport.tempo == tempo)
        #expect(Int(s.tempo) == tempo)
    }

    @Test func the_knobs_follow_the_songs_automation() {
        // Fast Forward automates controllers: the panel's knobs move with the song
        let h = Harness(song: "shipped/Fast Forward.rbs")
        h.click("transport.play")
        var seen = Set<UInt8>()
        for _ in 0..<800 {
            h.calls(1)
            let live = h.snap().live(.tb303_1)[3]
            #expect(knob_send(h.panel.knob("tb303_1.cutoff")) == Int(live))
            seen.insert(live)
        }
        #expect(seen.count > 3, "the cutoff moved: \(seen)")
    }

    @Test func the_wind_bar_and_loop_arrows_send_nothing_in_pattern_mode() {
        // `sub_42A058` tests them inside the song-mode block (0x42A074); tempo and the loop
        // switch are outside it
        let h = Harness()
        for id in ["transport.rewind", "transport.ff", "transport.bar_up", "transport.bar_down",
                   "transport.loop_start_up", "transport.loop_start_down",
                   "transport.loop_length_up", "transport.loop_length_down"] {
            h.click(id)
        }
        #expect(h.take_log() == [])
        let t = h.panel.transport
        #expect(t.position == 0 && t.loop_start == 0 && t.loop_end == BAR)
        h.click("transport.tempo_up")
        h.click("transport.loop")
        #expect(h.take_log() == [global(4, 141_000), global(3, 1)])
        // song mode: they send their messages
        h.click("transport.mode")
        h.click("transport.ff")
        h.click("transport.loop_length_up")
        #expect(h.take_log() == [global(0, 1), global(8, 10 * BAR32), global(16, 2 * BAR32)])
    }

    @Test func a_double_click_sets_every_knob_to_its_value_in_a_new_song() {
        let h = Harness()
        let knobs = knob_ids()
        #expect(knobs.count == 77)
        for id in knobs {
            // the panel shows the new empty song: its value is the knob's default
            let new_song = h.panel.value(id)!
            #expect(h.link.knob_default(id) == new_song, "\(id)")
            let up = h.panel.knob(id) < 500
            h.drag(id, up ? 20 : -20)
            h.calls(2)
            #expect(engine_knob(h, id) != new_song, "\(id) was dragged away")
            _ = h.take_log()

            h.double_click_knob(id)
            #expect(h.panel.value(id) == new_song, "\(id)")
            #expect(h.take_log().count == 1, "\(id): one message, as a drag sends it")
            h.calls(2)
            #expect(engine_knob(h, id) == new_song, "\(id): the engine did not take \(new_song)")
            #expect(h.panel.value(id) == new_song, "\(id) stays")
        }
        // the mixer's pan knobs are centered and its delay sends closed in a new song
        #expect(h.link.knob_default("mixer1.pan") == 64)
        #expect(h.link.knob_default("mixer4.delay") == 0)
        #expect(h.link.knob_default("mixer1.level") == nil, "a fader has no reset")
    }

    @Test func a_double_click_on_a_knob_at_its_default_sends_nothing() {
        let h = Harness()
        let before = h.panel.value("tb303_1.cutoff")
        h.double_click_knob("tb303_1.cutoff")
        #expect(h.panel.value("tb303_1.cutoff") == before)
        #expect(h.take_log() == [])
    }

    @Test func two_slow_clicks_on_a_knob_are_not_a_double_click() {
        let h = Harness()
        h.drag("tb303_1.cutoff", 20)
        let dragged = h.panel.knob("tb303_1.cutoff")
        _ = h.take_log()
        h.click("tb303_1.cutoff")
        // 0.8 s: longer than a double click
        for _ in 0..<50 {
            h.frame()
        }
        h.click("tb303_1.cutoff")
        #expect(h.panel.knob("tb303_1.cutoff") == dragged)
        #expect(h.take_log() == [])
    }

    @Test func a_double_click_sets_the_new_songs_value_with_another_song_open() {
        let h = Harness(song: "shipped/Calm.rbs")
        // the knobs the song holds at another value than a new song
        let moved = knob_ids().map { ($0, h.link.knob_default($0)!) }
            .filter { h.panel.value($0.0) != $0.1 }
        #expect(moved.count > 10, "the song moved knobs: \(moved.count)")
        for (id, d) in moved {
            h.double_click_knob(id)
            h.calls(2)
            #expect(h.panel.value(id) == d, "\(id)")
        }
    }

    @Test func a_double_click_while_recording_is_recorded_as_a_drag_is() {
        let h = Harness()
        h.click("transport.mode")
        h.click("transport.record")
        h.click("transport.play")
        h.calls(20)
        #expect(h.panel.transport.recording)
        h.drag("tb303_1.cutoff", 20)
        let dragged = h.panel.value("tb303_1.cutoff")!
        h.calls(10)
        h.double_click_knob("tb303_1.cutoff")
        h.calls(10)
        h.click("transport.record")
        h.calls(2)
        #expect(!h.panel.transport.recording)

        let d = h.link.knob_default("tb303_1.cutoff")!
        // the cutoff (controller 3) of the first 303's track: the drag, then the reset, then
        // the event record off adds at its tick
        guard let tracks = h.link.recorded_tracks() else {
            Issue.record("the merge's tracks")
            return
        }
        let recorded = tracks[1].filter { $0.tick > 0 && $0.ctrl == 3 }.map(\.value)
        #expect(dragged != d)
        #expect(recorded.count == 3, "\(recorded)")
        #expect(Array(recorded.prefix(2)) == [dragged, d])
    }

    @Test func the_songs_automation_moves_a_knob_on_after_a_double_click() {
        // Fast Forward automates the first 303's cutoff (controller 3)
        let h = Harness(song: "shipped/Fast Forward.rbs")
        let d = h.link.knob_default("tb303_1.cutoff")!
        h.click("transport.play")
        var calls = 0
        while engine_knob(h, "tb303_1.cutoff") == d {
            h.calls(1)
            calls += 1
            if calls >= 800 {
                Issue.record("the automation never left \(d)")
                return
            }
        }
        _ = h.take_log()
        h.double_click_knob("tb303_1.cutoff")
        #expect(h.take_log() == [dev(.tb303_1, 40, [3, d])])
        // the panel keeps following the engine, and the song moves the cutoff again
        var seen = Set<UInt8>()
        for _ in 0..<800 {
            h.calls(1)
            let live = engine_knob(h, "tb303_1.cutoff")
            #expect(h.panel.value("tb303_1.cutoff") == live)
            seen.insert(live)
        }
        #expect(seen.count > 3, "the cutoff moved: \(seen)")
    }
}
