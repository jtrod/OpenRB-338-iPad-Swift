// follows crates/orb-ui/src/model.rs. The panel's state and what
// its controls do to it (docs/ui_spec.md sections 3-9, 11). The model is the UI side only:
// every change that the engine must hear is also pushed to `Panel.events`, which the link
// forwards to the player. Nothing here makes sound.
//
// Rust's `i32` is `Int` and its `f64` is `Double` (Geometry.swift). The model is a value type,
// as Rust's `Panel` is `Clone`.

import Foundation

/// Ticks per bar.
public let BAR = 768
/// The last bar start (bar 999) in ticks.
public let MAX_POS = 766_464
let MAX_END = 767_232

/// The TR-808's instrument selector knob (docs/ui_spec.md section 6): the classic skin's; the
/// modern skin shows the mod's window in its place (task-267).
public let SELECTOR_808 = "tr808.selector"

/// A change the engine must hear.
public enum Event: Equatable, Sendable {
    /// A control changed: the layout id and the value (knob and fader 0..=127, toggle and
    /// switch 0 or 1, display controls their number, the tempo in BPM * 1000, the
    /// positions in ticks).
    case set(id: String, value: Int)
    /// A trigger button went down.
    case press(id: String)
    /// A pattern button selected `pattern` (0..=31) in row `row` (0..=3).
    case pattern(row: Int, pattern: UInt8)
    case step808(instrument: Int, step: Int, on: Bool)
    case step909(instrument: Int, step: Int, value: UInt8)
    /// A 303 step field changed (field 0 note, 1 slide, 2 accent, 3 up, 4 down, 5 rest).
    case step303(synth: Int, pattern: UInt8, step: Int, field: UInt8, value: UInt8)
    /// The Clear button emptied a 303 pattern (sent whole, msg 41 sub 44).
    case clear303(synth: Int, pattern: UInt8)
}

/// The transport (ticks, 768 per bar).
public struct Transport: Equatable, Sendable {
    /// BPM * 1000.
    public var tempo = 140_000
    public var position = 0
    public var loop_start = 0
    public var loop_end = 4 * BAR
    public var song_mode = false
    public var playing = false
    public var recording = false
    public var looping = false

    public init() {}

    public mutating func tempo_step(_ d: Int) {
        tempo = clamp(tempo + d * 1000, 20_000, 500_000)
    }

    /// Moves the position by `d` ticks from the start of the current bar (`sub_429DF2`).
    public mutating func locate_by(_ d: Int) {
        position = clamp(d + BAR * (position / BAR), 0, MAX_POS)
    }

    /// Rewind and fast forward: 10 bars; they also turn record off.
    public mutating func wind(_ forward: Bool) {
        recording = false
        locate_by(forward ? 10 * BAR : -10 * BAR)
    }

    /// Bar up / down: one bar; down turns record off, up does not.
    public mutating func bar_step(_ up: Bool) {
        if !up {
            recording = false
        }
        locate_by(up ? BAR : -BAR)
    }

    /// Loop start up / down by `d` ticks (`sub_429E5B`); the length is kept.
    public mutating func loop_start_step(_ d: Int) {
        let len = loop_end - loop_start
        let start = BAR * (clamp(loop_start + d, 0, MAX_POS) / BAR)
        loop_start = start
        loop_end = clamp(len + start, start + BAR, MAX_POS)
    }

    /// Loop length up / down by `d` ticks (`sub_429F18`), at least one bar.
    public mutating func loop_length_step(_ d: Int) {
        let hi = max(MAX_END - loop_start, BAR)
        let len = BAR * (clamp(loop_end - loop_start + d, BAR, hi) / BAR)
        loop_end = loop_start + len
    }

    public mutating func play() {
        playing = true
    }

    /// Stop (`sub_429FE6`): record off; stops when playing; when stopped locates to the loop
    /// start, or to 0 when the position is at or before it.
    public mutating func stop() {
        recording = false
        if playing {
            playing = false
        } else if loop_start >= position {
            position = 0
        } else {
            position = loop_start
        }
    }

    public func tempo_display() -> Int {
        tempo / 1000
    }

    public func bar_display() -> Int {
        position / BAR + 1
    }

    public func loop_start_display() -> Int {
        loop_start / BAR + 1
    }

    public func loop_length_display() -> Int {
        (loop_end - loop_start) / BAR
    }
}

/// Rust's `v.clamp(lo, hi)` (which panics when lo > hi; here hi wins, as it never happens).
@inline(__always)
func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T {
    min(max(v, lo), hi)
}

/// One pattern section (a row of the rack).
public struct Row: Equatable, Sendable {
    public var enabled = true
    /// The selected pattern 0..=31.
    public var pattern: UInt8 = 0
    /// The shown bank 0..=3.
    public var bank: UInt8 = 0
    /// Per pattern: the length 1..=16 and the shuffle flag.
    public var len = [UInt8](repeating: 16, count: 32)
    public var shuffle = [Bool](repeating: false, count: 32)

    public init() {}

    /// The pattern button (0..=7) that is lit: only when the selected pattern is in the shown
    /// bank.
    public func lit_button() -> UInt8? {
        pattern / 8 == bank ? pattern & 7 : nil
    }
}

/// A step of a TB-303 pattern.
public struct Step303: Equatable, Sendable {
    public var note: UInt8 = 0
    public var slide = false
    public var accent = false
    public var up = false
    public var down = false
    public var rest = true

    /// A cleared step: note 0 (low C), rest on, no flags (`Clear`).
    public init() {}
}

/// How long the lit note shows after a key in pitch mode, seconds [G].
let NOTE_FLASH: Double = 0.4

/// A TB-303's step editor.
public struct Synth303: Equatable, Sendable {
    /// The edit step 0..=15.
    public var edit: UInt8 = 0
    public var pitch_mode = false
    public var flash_until: Double = 0.0
    /// The steps of the 32 patterns.
    public var patterns = [[Step303]](
        repeating: [Step303](repeating: Step303(), count: 16), count: 32)

    public init() {}

    /// Step and Back move the edit step by +1 / -1 modulo 16, whatever the pattern length.
    public mutating func move_edit(_ d: Int) {
        edit = UInt8(rem_euclid(Int(edit) + d, 16))
    }

    /// The pitch mode button; switching it on first sets the edit step to step 1.
    public mutating func toggle_pitch() {
        pitch_mode = !pitch_mode
        if pitch_mode {
            edit = 0
        }
    }

    /// Whether the key LED of `note` is lit: the edit step's note, shown only briefly after a
    /// key press in pitch mode.
    public func note_lit(_ pattern: UInt8, _ note: UInt8, _ now: Double) -> Bool {
        patterns[Int(pattern)][Int(edit)].note == note && (!pitch_mode || now < flash_until)
    }

    public func step(_ pattern: UInt8) -> Step303 {
        patterns[Int(pattern)][Int(edit)]
    }
}

/// Rust's `a.rem_euclid(b)` for b > 0.
@inline(__always)
func rem_euclid(_ a: Int, _ b: Int) -> Int {
    let r = a % b
    return r < 0 ? r + b : r
}

/// The whole panel's state.
public struct Panel: Sendable {
    public var transport = Transport()
    public var rows = [Row](repeating: Row(), count: 4)
    /// The row with the focus 0..=3.
    public var focus = 0
    public var synth = [Synth303(), Synth303()]
    /// The selected instruments (0 = AC) of the two drum machines.
    public var inst808 = 1
    public var inst909 = 1
    public var steps808 = [[Bool]](repeating: [Bool](repeating: false, count: 16), count: 12)
    public var steps909 = [[UInt8]](repeating: [UInt8](repeating: 0, count: 16), count: 12)
    /// The playing step (the running light), from the engine; nil when stopped.
    public var playing_step808: Int?
    public var playing_step909: Int?
    /// The playing step of each 303 (live byte 9); nil when stopped.
    public var playing_step303: [Int?] = [nil, nil]
    /// The global PCF and Comp routing ids: 0 none, PCF `c + 1`, Comp `c + 2` (master 1).
    public var pcf_id: UInt8 = 0
    public var comp_id: UInt8 = 0
    /// The meter bytes 0..=127 by control id (mixer, master, effect input); engine-fed. The
    /// modern skin shows `meter_state`.
    public var meters: [String: UInt8] = [:]
    /// The compressor's gain byte (its live byte 3, `trunc(min(G*18, 127))`, 18 at unity
    /// gain, 0 while the compressor gets no audio); `gr_lit` gives the LEDs it lights.
    public var gr_byte: UInt8 = 0
    /// The song's sound model: the Options menu's "Vintage ReBirth Synth Sound" (GLOB byte 482,
    /// the engine's global byte 21). Changes go through `set_vintage`.
    public var vintage = false
    /// What the engine must hear, drained by the caller.
    public var events: [Event] = []
    /// The knob or fader being dragged (set by the window): the engine's value does not move it.
    public var held: String?
    /// The MIDI LED is lit while the time is before this (the panel's time in seconds).
    public var midi_until: Double = -.infinity
    /// The buttons a MIDI note holds pressed (task-189): shown pressed until the note-off.
    public var midi_held: [String] = []
    /// The controls a finger holds (the touch path, Touch.swift): as for `held`, the engine's
    /// value does not move them.
    public var touch_held: [String] = []
    var knobs: [String: Int] = [:]
    var faders: [String: Int] = [:]
    var toggles: [String: Bool] = [:]
    var switches: [String: UInt8] = [:]
    var numbers: [String: Int] = [:]
    var flam_button = false

    public init() {
        for c in controls() {
            switch c.kind {
            case "knob":
                let v: Int
                switch c.name() {
                case "shuffle", "delay": v = 0
                default: v = 500
                }
                knobs[c.id] = v
            case "fader":
                faders[c.id] = c.section.hasPrefix("mixer") || c.section == "master" ? 750 : 500
            case "toggle":
                // Pattern sections and mixer channels start on, the effects off. (Every
                // toggle has an entry, so that the engine's value is taken: the mixer
                // channel's distortion insert, the 303's and 909's flags.)
                let on = (c.name() == "on" || c.name() == "mute")
                    && (c.section.hasPrefix("pattern") || c.section.hasPrefix("mixer"))
                toggles[c.id] = on
            case "hswitch", "vswitch":
                switches[c.id] = c.section == "tr808" ? 1 : 0
            default:
                break
            }
        }
        numbers["delay.steps"] = 3
        numbers["pcf.pattern"] = 0
    }
}

/// The main panel's meter state 0..=10 of a meter byte 0..=127: the original's 11-frame master
/// meter (`peak_meter_frame` over 11 frames, decision task-254), so the states step at the
/// bytes 2, 3, 5, 7, 12, 19, 30, 49, 81 and 127. The modern skin's header meters show it
/// through their `map` (four segments; `layout.tsv`, task-179).
public func meter_state(_ byte: UInt8) -> UInt8 {
    UInt8(peak_meter_frame(byte, 11))
}

/// The original's peak-meter level of a meter byte, the table `sub_424220` (docs/ui_spec.md
/// section 2, "Meters") [C]: `L(0) = 0`, `L(b) = __ftol(log(b) / log(127.0) * 127.0)`, in
/// double precision, so `L(1) = 0`, `L(2) = 18`, `L(127) = 127`. A byte above 127 (the engine
/// never writes one) counts as 127.
public func peak_meter_level(_ byte: UInt8) -> UInt8 {
    let b = min(byte, 127)
    if b == 0 {
        return 0
    }
    // Rust's `as u8`: truncation, saturating (the quotient is in 0..=127)
    return UInt8(clamp((log(Double(b)) / log(127.0) * 127.0).rounded(.towardZero), 0, 255))
}

/// The frame a peak meter of the original (`CPeakMeterView`) shows for its meter byte, with
/// `frames` frames in its strip: `trunc(L * (frames - 1) / 127)` of the level
/// `peak_meter_level` [C].
public func peak_meter_frame(_ byte: UInt8, _ frames: UInt16) -> UInt16 {
    // `fild; fimul; fidiv` then `__ftol`: the exact quotient of integers, truncated
    UInt16(UInt32(peak_meter_level(byte)) * (UInt32(max(frames, 1)) - 1) / 127)
}

/// How a control looks in its current state, for the draw list (`part_name` names the part of
/// each look; docs/ui_spec.md section 22).
public enum Look: Equatable, Sendable {
    /// The control's part as the table names it (no state: an area, the mod window).
    case plain
    /// On or off: toggles, radios, LEDs, the pattern grids, the gain-reduction LEDs, the 808's
    /// steps (the pressed look of a held key is the skin's).
    case onOff(Bool)
    /// A push button: at rest, or pressed while held.
    case push
    /// Lit: Play while playing, Record while recording.
    case lit
    /// A frame by value: a switch's position, a 909 step's 0..=3.
    case value(UInt8)
    /// A peak meter with its meter byte (the skin maps it to its frames).
    case meter(UInt8)
}

/// How many of the compressor's nine gain-reduction LEDs the original lights for its gain
/// byte, a bar from the left (docs/ui_spec.md section 2, "Gain-reduction meter") [C]:
/// `t = trunc((ln(b / 16) - ln(0.0625)) / (ln(7.9375) - ln(0.0625)) * 127)` (`t(0) = 0`),
/// and `trunc(t * 9 / 127)` LEDs. A byte above 127 counts as 127.
public func gr_lit(_ byte: UInt8) -> Int {
    let b = min(byte, 127)
    if b == 0 {
        return 0
    }
    // in double precision, in the original's operand order, then `__ftol` (truncation)
    let low = log(0.0625)
    let num = log(Double(b) / 16.0) - low
    let den = log(7.9375) - low
    let t = Int64((num / den * 127.0).rounded(.towardZero))
    return Int(t * 9 / 127)
}

/// Rust's `s.split_once('.')`.
func split_once(_ s: String) -> (String, String)? {
    guard let i = s.firstIndex(of: ".") else { return nil }
    return (String(s[..<i]), String(s[s.index(after: i)...]))
}

func index_of(_ section: String, _ prefix: String) -> Int? {
    guard section.hasPrefix(prefix), let n = Int(section.dropFirst(prefix.count)), n >= 1
    else { return nil }
    return n - 1
}

extension Panel {
    /// A lively state for screenshots: song mode, playing, some steps, levels and meters.
    public static func demo() -> Panel {
        var p = Panel()
        p.transport.song_mode = true
        p.transport.playing = true
        p.transport.position = 4 * BAR
        p.transport.loop_start = 2 * BAR
        p.transport.loop_end = 6 * BAR
        p.transport.looping = true
        p.rows[1].pattern = 2
        p.rows[2].pattern = 1
        p.rows[3].pattern = 5
        p.rows[3].bank = 0
        p.rows[0].len[0] = 16
        p.rows[1].len[2] = 12
        p.rows[1].shuffle[2] = true
        for i in 0..<16 {
            p.synth[0].patterns[0][i].note = [0, 3, 7, 10, 12, 7, 3, 0][i % 8]
            p.synth[0].patterns[0][i].rest = i % 5 == 4
            p.synth[0].patterns[0][i].accent = i % 4 == 0
        }
        p.synth[0].edit = 3
        for i in [0, 4, 8, 12] {
            p.steps808[1][i] = true
        }
        for i in [4, 12] {
            p.steps808[2][i] = true
        }
        for i in stride(from: 0, to: 16, by: 2) {
            p.steps808[11][i] = true
        }
        p.playing_step808 = 6
        p.playing_step909 = 6
        for (i, v) in ([1, 0, 0, 0, 2, 0, 0, 0, 1, 0, 3, 0, 2, 0, 0, 0] as [UInt8]).enumerated() {
            p.steps909[1][i] = v
        }
        p.pcf_id = 2
        p.toggles["pcf.on"] = true
        p.toggles["comp.on"] = true
        p.toggles["delay.on"] = true
        p.toggles["transport.record"] = false
        p.toggles["mixer1.dist"] = true
        p.set_knob("mixer2.delay", 300)
        p.set_knob("transport.shuffle", 300)
        p.set_knob("tb303_1.cutoff", 350)
        p.set_knob("tb303_1.reso", 620)
        p.set_knob("mixer1.pan", 250)
        p.set_knob("mixer4.pan", 800)
        p.set_fader("mixer1.level", 640)
        p.set_fader("mixer3.level", 880)
        // the meter bytes of the states 6, 5, 8, 3, 8, 7, 4, 3, 2 (`meter_state`)
        for (id, v) in [
            ("mixer1.meter", 19), ("mixer2.meter", 12), ("mixer3.meter", 49),
            ("mixer4.meter", 5), ("master.meter_l", 49), ("master.meter_r", 30),
            ("pcf.meter", 7), ("comp.meter", 5), ("delay.meter", 3),
        ] as [(String, UInt8)] {
            p.meters[id] = v
        }
        // the idle compressor at unity gain: LEDs 1 to 5
        p.gr_byte = 18
        p.events.removeAll()
        return p
    }

    mutating func emit(_ e: Event) {
        events.append(e)
    }

    mutating func set_event(_ id: String, _ value: Int) {
        emit(.set(id: id, value: value))
    }

    /// Turns the Vintage sound on or off and sends it (song msg 35 `{21, v}`).
    public mutating func set_vintage(_ on: Bool) {
        if vintage != on {
            vintage = on
            set_event("song.vintage", on ? 1 : 0)
        }
    }
    /// The value the engine holds for the control `id` (the one the panel would send, 0..=127;
    /// a toggle 0 or 1): what a saved song stores. nil for an id that is not a controller.
    public func value(_ id: String) -> UInt8? {
        if let p = knobs[id] {
            return UInt8(truncatingIfNeeded: knob_send(p))
        }
        if let p = faders[id] {
            return UInt8(truncatingIfNeeded: fader_send(p))
        }
        if let s = switches[id] {
            return s
        }
        if let n = numbers[id] {
            return UInt8(truncatingIfNeeded: n)
        }
        if toggles[id] != nil || (id.hasPrefix("pattern") && id.hasSuffix(".on")) {
            return toggle_on(id) ? 1 : 0
        }
        return nil
    }

    // ---- knobs, faders, switches --------------------------------------------------------

    public func knob(_ id: String) -> Int {
        if id == SELECTOR_808 {
            // the knob shows `(127 * i + 5) / 11` for the selected instrument i (`sub_441E79`)
            let v = (127 * min(inst808, 11) + 5) / 11
            return knob_from_engine(v)
        }
        return knobs[id] ?? 0
    }

    /// Sets a knob position and sends the value when it changed. The TR-808's instrument
    /// selector (`SELECTOR_808`) selects instrument `(11 * v + 63) / 127` of its value v and
    /// sends nothing (docs/ui_spec.md section 6).
    public mutating func set_knob(_ id: String, _ p: Int) {
        let p = clamp(p, 0, KNOB_MAX)
        if id == SELECTOR_808 {
            let v = knob_send(p)
            inst808 = clamp((11 * v + 63) / 127, 0, 11)
            return
        }
        let old = knobs.updateValue(p, forKey: id) ?? -1
        let changed = old < 0 || knob_send(old) != knob_send(p)
        if changed {
            set_event(id, knob_send(p))
        }
    }

    public func fader(_ id: String) -> Int {
        faders[id] ?? 0
    }

    public mutating func set_fader(_ id: String, _ p: Int) {
        let p = clamp(p, 0, FADER_MAX)
        let old = faders.updateValue(p, forKey: id) ?? -1
        if old < 0 || fader_send(old) != fader_send(p) {
            set_event(id, fader_send(p))
        }
    }

    public func switch_(_ id: String) -> UInt8 {
        if id == "transport.mode" {
            return transport.song_mode ? 1 : 0
        }
        return switches[id] ?? 0
    }

    /// The position (0 or 1) a switch draws and a click flips from: its value by
    /// `RBPanel.switch_position`. `switch_` keeps the value the song holds.
    public func switch_position(_ id: String) -> UInt8 {
        RBPanel.switch_position(id, switch_(id))
    }

    public mutating func set_switch(_ id: String, _ v: UInt8) {
        if id == "transport.mode" {
            transport.song_mode = v != 0
            set_event(id, Int(v))
            if !transport.song_mode {
                // pattern mode turns record off: `{2, 0}` after `{0, 0}`, whatever record was
                // (`sub_42A058`, 0x42A4B0..0x42A4CC)
                transport.recording = false
                set_event("transport.record", 0)
            }
            return
        } else if switches.updateValue(v, forKey: id) == v {
            return
        }
        set_event(id, Int(v))
    }

    /// Selects a TR-808 / TR-909 instrument from a legend click.
    public mutating func select_instrument(_ machine808: Bool, _ i: Int) {
        if machine808 {
            inst808 = i
        } else {
            inst909 = i
        }
    }

    // ---- the engine's values -------------------------------------------------------------

    /// Takes the engine's value `v` for the control `id` without sending it back: a knob or
    /// fader moves only when the value it would send differs (so the position the user dragged
    /// to is kept), a toggle, switch or number takes it. A control being dragged keeps its
    /// position. Unknown ids are ignored.
    public mutating func adopt(_ id: String, _ v: Int) {
        if held == id || touch_held.contains(id) {
            return
        }
        // a pattern section's on/off switch is the row's state (the toggle map is not read)
        if id.hasSuffix(".on"), let r = index_of(String(id.dropLast(3)), "pattern"), r < 4 {
            rows[r].enabled = v != 0
        } else if let p = knobs[id] {
            if knob_send(p) != v {
                knobs[id] = knob_from_engine(v)
            }
        } else if let p = faders[id] {
            if fader_send(p) != v {
                faders[id] = min(knob_from_engine(v), FADER_MAX)
            }
        } else if toggles[id] != nil {
            toggles[id] = v != 0
        } else if switches[id] != nil {
            switches[id] = UInt8(truncatingIfNeeded: v)
        } else if numbers[id] != nil {
            numbers[id] = v
        } else if id == "mixer.pcf_id" {
            pcf_id = UInt8(truncatingIfNeeded: v)
        } else if id == "mixer.comp_id" {
            comp_id = UInt8(truncatingIfNeeded: v)
        }
    }

    /// Takes the pattern the engine selects in row `r`; the shown bank follows it.
    public mutating func adopt_pattern(_ r: Int, _ pattern: UInt8) {
        if rows[r].pattern != pattern {
            rows[r].pattern = pattern
            rows[r].bank = pattern / 8
        }
    }

    // ---- toggles and presses ------------------------------------------------------------

    /// The on/off state of a toggle-like control.
    public func toggle_on(_ id: String) -> Bool {
        let (sec, name) = split_once(id) ?? (id, "")
        switch (sec, name) {
        case ("transport", "loop"): return transport.looping
        case ("transport", "record"): return transport.recording
        case ("tr909", "flam_button"): return flam_button
        case (_, "shuffle") where sec.hasPrefix("pattern"):
            let r = min(index_of(sec, "pattern") ?? 0, 3)
            return rows[r].shuffle[Int(rows[r].pattern)]
        case (_, "on") where sec.hasPrefix("pattern"):
            return rows[min(index_of(sec, "pattern") ?? 0, 3)].enabled
        case (_, "pcf") where sec.hasPrefix("mixer"):
            return Int(pcf_id) == (index_of(sec, "mixer") ?? 0) + 1
        case (_, "comp") where sec.hasPrefix("mixer"):
            return Int(comp_id) == (index_of(sec, "mixer") ?? 0) + 2
        case ("master", "comp"): return comp_id == 1
        default: return toggles[id] ?? false
        }
    }

    /// The mouse-down action of a toggle, trigger, grid, radio or mode control.
    /// `now` is the time in seconds (for the 303 note flash).
    public mutating func press(_ id: String, _ now: Double) {
        guard let (sec, name) = split_once(id) else {
            return
        }
        if sec == "transport" {
            press_transport(name)
        } else if sec.hasPrefix("pattern") {
            let r = min(index_of(sec, "pattern") ?? 0, 3)
            press_pattern(r, name)
        } else if sec.hasPrefix("tb303_") {
            let k = min(index_of(sec, "tb303_") ?? 0, 1)
            press_303(k, name, now)
        } else if sec == "tr909" && name == "flam_button" {
            flam_button = !flam_button
        } else if sec.hasPrefix("mixer") {
            let c = min(index_of(sec, "mixer") ?? 0, 3)
            switch name {
            case "pcf":
                pcf_id = Int(pcf_id) == c + 1 ? 0 : UInt8(c) + 1
                set_event("mixer.pcf_id", Int(pcf_id))
            case "comp":
                comp_id = Int(comp_id) == c + 2 ? 0 : UInt8(c) + 2
                set_event("mixer.comp_id", Int(comp_id))
            default:
                flip(id)
            }
        } else if sec == "master" && name == "comp" {
            comp_id = comp_id == 1 ? 0 : 1
            set_event("mixer.comp_id", Int(comp_id))
        } else {
            if name == "on" {
                flip(id)
            }
        }
    }

    mutating func flip(_ id: String) {
        let v = !(toggles[id] ?? false)
        toggles[id] = v
        set_event(id, v ? 1 : 0)
    }

    mutating func press_transport(_ name: String) {
        switch name {
        case "play":
            transport.play()
            emit(.press(id: "transport.play"))
        case "stop":
            // Playing: stop `{1, 0}`; stopped: locate `{8, t}` (`sub_429FE6`).
            let was_playing = transport.playing
            let was_recording = transport.recording
            transport.stop()
            if was_recording {
                set_event("transport.record", 0)
            }
            if was_playing {
                emit(.press(id: "transport.stop"))
            } else {
                set_event("transport.position", transport.position)
            }
        // the button works in song mode only (its test at 0x42A1C7 is inside the song-mode
        // block of `sub_42A058`)
        case "record" where transport.song_mode:
            transport.recording = !transport.recording
            set_event("transport.record", transport.recording ? 1 : 0)
        case "loop":
            transport.looping = !transport.looping
            set_event("transport.loop", transport.looping ? 1 : 0)
        case "mode":
            set_switch("transport.mode", transport.song_mode ? 0 : 1)
        default:
            break
        }
    }

    mutating func press_pattern(_ r: Int, _ name: String) {
        if name.hasPrefix("pattern") {
            let b = UInt8(name.dropFirst("pattern".count)) ?? 1
            rows[r].pattern = (b &- 1) &+ 8 &* rows[r].bank
            let pattern = rows[r].pattern
            focus = r
            emit(.pattern(row: r, pattern: pattern))
        } else if name.hasPrefix("bank") {
            rows[r].bank = name.utf8.dropFirst(4).first! &- UInt8(ascii: "A")
        } else if name == "shuffle" {
            let i = Int(rows[r].pattern)
            rows[r].shuffle[i] = !rows[r].shuffle[i]
            set_event("pattern\(r + 1).shuffle", rows[r].shuffle[i] ? 1 : 0)
        } else if name == "on" {
            rows[r].enabled = !rows[r].enabled
            set_event("pattern\(r + 1).on", rows[r].enabled ? 1 : 0)
        }
    }

    mutating func press_303(_ k: Int, _ name: String, _ now: Double) {
        let pattern = rows[k].pattern
        let p = Int(pattern)
        let edit = Int(synth[k].edit)
        var sent: (UInt8, UInt8)?
        if name.hasPrefix("key") {
            let note = UInt8(name.dropFirst(3)) ?? 0
            synth[k].patterns[p][edit].note = note
            synth[k].flash_until = now + NOTE_FLASH
            sent = (0, note)
            if synth[k].pitch_mode {
                synth[k].move_edit(1)
            }
        } else {
            switch name {
            case "slide":
                synth[k].patterns[p][edit].slide.toggle()
                sent = (1, synth[k].patterns[p][edit].slide ? 1 : 0)
            case "accent":
                synth[k].patterns[p][edit].accent.toggle()
                sent = (2, synth[k].patterns[p][edit].accent ? 1 : 0)
            case "up":
                synth[k].patterns[p][edit].up.toggle()
                sent = (3, synth[k].patterns[p][edit].up ? 1 : 0)
            case "down":
                synth[k].patterns[p][edit].down.toggle()
                sent = (4, synth[k].patterns[p][edit].down ? 1 : 0)
            case "note_pause":
                synth[k].patterns[p][edit].rest.toggle()
                sent = (5, synth[k].patterns[p][edit].rest ? 1 : 0)
            case "step": synth[k].move_edit(1)
            case "back": synth[k].move_edit(-1)
            case "pitch_button": synth[k].toggle_pitch()
            case "clear":
                synth[k].patterns[p] = [Step303](repeating: Step303(), count: 16)
                events.append(.clear303(synth: k, pattern: pattern))
            default: break
            }
        }
        if let (field, value) = sent {
            emit(.step303(synth: k, pattern: pattern, step: edit, field: field, value: value))
        }
    }

    // ---- the arrows next to the displays ------------------------------------------------

    /// One step of a repeat or wind button: `id` is the arrow's layout id (`..._up` or
    /// `..._down`).
    public mutating func arrow(_ id: String) {
        // Rewind, Fast forward, Bar, Loop start and Loop length are tested inside the
        // song-mode block of `sub_42A058`: in pattern mode they do nothing at all.
        if !transport.song_mode
            && (id == "transport.rewind" || id == "transport.ff"
                || id.hasPrefix("transport.bar_")
                || id.hasPrefix("transport.loop_start_")
                || id.hasPrefix("transport.loop_length_"))
        {
            return
        }
        if id == "transport.rewind" || id == "transport.ff" {
            // record goes off with the move: `{2, 0}` first
            if transport.recording {
                set_event("transport.record", 0)
            }
            transport.wind(id == "transport.ff")
            set_event("transport.position", transport.position)
            return
        }
        guard let (sec, name) = split_once(id) else {
            return
        }
        let stem: String
        let up: Bool
        if name.hasSuffix("_up") {
            (stem, up) = (String(name.dropLast(3)), true)
        } else if name.hasSuffix("_down") {
            (stem, up) = (String(name.dropLast(5)), false)
        } else {
            return
        }
        let d = up ? 1 : -1
        let disp: String
        let value: Int
        switch (sec, stem) {
        case ("transport", "tempo"):
            transport.tempo_step(d)
            (disp, value) = ("\(sec).\(stem)", transport.tempo)
        case ("transport", "bar"):
            if !up && transport.recording {
                set_event("transport.record", 0)
            }
            transport.bar_step(up)
            (disp, value) = ("\(sec).\(stem)", transport.position)
        case ("transport", "loop_start"):
            // Sends `{12, start}` then `{16, end}` (`sub_429E5B`).
            transport.loop_start_step(d * BAR)
            set_event("transport.loop_start", transport.loop_start)
            (disp, value) = ("transport.loop_end", transport.loop_end)
        case ("transport", "loop_length"):
            transport.loop_length_step(d * BAR)
            (disp, value) = ("transport.loop_end", transport.loop_end)
        case (_, "steps") where sec.hasPrefix("pattern"):
            let r = min(index_of(sec, "pattern") ?? 0, 3)
            let i = Int(rows[r].pattern)
            rows[r].len[i] = UInt8(clamp(Int(rows[r].len[i]) + d, 1, 16))
            (disp, value) = ("\(sec).\(stem)", Int(rows[r].len[i]))
        case ("delay", "steps"):
            let v = clamp(numbers["delay.steps"]! + d, 1, 32)
            numbers["delay.steps"] = v
            (disp, value) = ("delay.steps", v)
        case ("pcf", "pattern"):
            let v = clamp(numbers["pcf.pattern"]! + d, 0, 54)
            numbers["pcf.pattern"] = v
            (disp, value) = ("pcf.pattern", v)
        default:
            return
        }
        set_event(disp, value)
    }

    // ---- the drum machines --------------------------------------------------------------

    /// Sets a TR-808 step of the selected instrument.
    public mutating func set_step808(_ step: Int, _ on: Bool) {
        put_step808(inst808, step, on)
    }

    mutating func put_step808(_ i: Int, _ step: Int, _ on: Bool) {
        if steps808[i][step] != on {
            steps808[i][step] = on
            emit(.step808(instrument: i, step: step, on: on))
        }
    }

    /// Sets a TR-909 step of the selected instrument; a hi-hat step clears the other hi-hat.
    public mutating func set_step909(_ step: Int, _ value: UInt8) {
        put_step909(inst909, step, value)
    }

    mutating func put_step909(_ i: Int, _ step: Int, _ value: UInt8) {
        if steps909[i][step] == value {
            return
        }
        steps909[i][step] = value
        emit(.step909(instrument: i, step: step, value: value))
        if value != 0 && (i == 8 || i == 9) {
            let other = 17 - i
            if steps909[other][step] != 0 {
                steps909[other][step] = 0
                emit(.step909(instrument: other, step: step, value: 0))
            }
        }
    }

    /// Puts every step of a drum machine back to `before` (all its instruments: 0 off, else
    /// the 808's on or the 909's value), sending what changes. Off steps go first, so that a
    /// 909 hi-hat step put back on does not clear the other hi-hat's restored step.
    public mutating func restore_steps(_ machine808: Bool, _ before: [[UInt8]]) {
        for on_pass in [false, true] {
            for (i, row) in before.enumerated() {
                for (step, v) in row.enumerated() {
                    if (v != 0) != on_pass {
                        continue
                    }
                    if machine808 {
                        put_step808(i, step, v != 0)
                    } else {
                        put_step909(i, step, v)
                    }
                }
            }
        }
    }

    /// The new value a mouse down on a 909 step gives, from the current step and modifiers.
    public func step909_new_value(_ step: Int, _ m: Mods) -> UInt8 {
        tr909_step_value(steps909[inst909][step], inst909 == 0, flam_button, m)
    }

    // ---- MIDI's Program Synth (docs/standard_midi_mapping.md section 7, task-189) ---------

    /// A MIDI note presses (`pressed`) or releases the button `id`: a press acts as a mouse
    /// down unless the button is already held, and holds it shown pressed; a release lets it
    /// go and does nothing else. (No MIDI in the app yet; kept for the model's tests.)
    public mutating func midi_button(_ id: String, _ pressed: Bool, _ now: Double) {
        let held = midi_held.firstIndex(of: id)
        switch (pressed, held) {
        case (true, nil):
            midi_held.append(id)
            press(id, now)
        case (false, let i?):
            midi_held.remove(at: i)
        default:
            break
        }
    }

    /// A MIDI note toggles step `step` of the selected instrument of the 808 (`is808`) or the
    /// 909: off becomes 1 and any other value 0 (`sub_4435D9` / `sub_447680`). The 909's other
    /// hi-hat is not cleared.
    public mutating func toggle_drum_step(_ is808: Bool, _ step: Int) {
        let step = min(step, 15)
        if is808 {
            let on = !steps808[inst808][step]
            put_step808(inst808, step, on)
        } else {
            let i = inst909
            let value: UInt8 = steps909[i][step] == 0 ? 1 : 0
            steps909[i][step] = value
            emit(.step909(instrument: i, step: step, value: value))
        }
    }
    // ---- the computer keyboard's own actions (docs/ui_spec.md section 10) -----------------
    // (The keyboard is not ported; these are the model's, and its tests use them.)

    /// Numpad 1 / 2: locates to the loop start / the loop end (clamped to the last bar start)
    /// [C] (task-081). It works in pattern mode too.
    public mutating func locate_loop(_ end: Bool) {
        transport.position = clamp(end ? transport.loop_end : transport.loop_start, 0, MAX_POS)
        set_event("transport.position", transport.position)
    }

    /// Tab / Shift+Tab on the focused 303: the step that is playing becomes a note
    /// (`rest` false) or a rest (`rest` true), in the pattern it plays. Nothing when the 303
    /// does not play.
    public mutating func tap_303(_ k: Int, _ rest: Bool) {
        guard let step = playing_step303[k] else {
            return
        }
        let pattern = rows[k].pattern
        if synth[k].patterns[Int(pattern)][step].rest != rest {
            synth[k].patterns[Int(pattern)][step].rest = rest
            emit(.step303(synth: k, pattern: pattern, step: step, field: 5, value: rest ? 1 : 0))
        }
    }

    /// A drum tap key: instrument `i` (0 = AC) of the 808 (`is808`) or the 909 is set on the
    /// step that is playing (the 909 with value 1, the AC row with 2), whatever the selected
    /// instrument is. Nothing when the machine does not play.
    public mutating func tap_drum(_ is808: Bool, _ i: Int) {
        if is808 {
            if let step = playing_step808 {
                put_step808(i, step, true)
            }
        } else if let step = playing_step909 {
            put_step909(i, step, i == 0 ? 2 : 1)
        }
    }

    // ---- what the displays show ---------------------------------------------------------

    /// The number a display shows; nil is a disabled display. `id` is the display's layout id.
    public func display(_ id: String) -> Int? {
        guard let (sec, name) = split_once(id) else { return nil }
        let t = transport
        switch (sec, name) {
        case ("transport", "tempo"): return t.tempo_display()
        case ("transport", "bar"): return t.song_mode ? t.bar_display() : nil
        case ("transport", "loop_start"): return t.song_mode ? t.loop_start_display() : nil
        case ("transport", "loop_length"): return t.song_mode ? t.loop_length_display() : nil
        case (_, "steps") where sec.hasPrefix("pattern"):
            guard let i = index_of(sec, "pattern") else { return nil }
            let r = rows[min(i, 3)]
            return Int(r.len[Int(r.pattern)])
        case (_, "edit_step") where sec.hasPrefix("tb303_"):
            guard let i = index_of(sec, "tb303_") else { return nil }
            return Int(synth[min(i, 1)].edit) + 1
        default:
            return numbers[id]
        }
    }

    /// How the control `c` looks in its current state at `now` (seconds); the draw list draws
    /// it (docs/ui_spec.md section 22). Knobs, faders and displays are drawn from their values.
    public func look(_ c: Ctl, _ now: Double) -> Look {
        let (sec, name) = (c.section, c.name())
        switch c.kind {
        case "toggle" where c.id == "transport.record":
            return transport.recording ? .lit : .push
        case "toggle" where c.id == "tr909.flam_button":
            return .onOff(flam_button)
        case "toggle", "radio":
            return .onOff(toggle_on(c.id))
        case "switch", "hswitch", "vswitch":
            return .value(switch_position(c.id))
        case "trigger" where c.id == "transport.play":
            return transport.playing ? .lit : .push
        case "trigger", "wind", "repeat":
            return .push
        case "led":
            return .onOff(led_lit(c.id, now))
        case "grid":
            let r = min(index_of(sec, "pattern") ?? 0, 3)
            if name.hasPrefix("pattern") {
                let n = UInt8(name.dropFirst("pattern".count)) ?? 1
                return .onOff(rows[r].lit_button() == max(n, 1) - 1)
            } else {
                let rest = name.hasPrefix("bank") ? name.dropFirst(4) : "A"
                let letter = rest.utf8.first! &- UInt8(ascii: "A")
                return .onOff(rows[r].bank == letter)
            }
        case "steps":
            return step_look(c)
        // the gain-reduction LEDs: a bar from the left
        case "meter" where name.hasPrefix("gr"):
            let i = clamp(Int(name.dropFirst(2)) ?? 1, 1, 9)
            return .onOff(i <= gr_lit(gr_byte))
        case "meter":
            return .meter(meters[c.id] ?? 0)
        default:
            return .plain
        }
    }

    /// The part the modern skin draws for a control in its current state (`pressed`: a finger
    /// holds it; `now` the time in seconds): `RBPanel.part_name` of `look`.
    public func part_name(_ c: Ctl, _ pressed: Bool, _ now: Double) -> String {
        RBPanel.part_name(self, c, pressed, now)
    }

    /// The next time after `now` the panel's look changes by itself, not by input or the engine
    /// (task-153): the end of a 303's lit-note flash in pitch mode. nil: nothing is timed.
    public func next_change(_ now: Double) -> Double? {
        var times = synth.filter { $0.pitch_mode && now < $0.flash_until }.map { $0.flash_until }
        if now < midi_until {
            times.append(midi_until)
        }
        return times.min()
    }

    /// Whether the 303 LED `id` (`tb303_1.key0_led`, `tb303_2.pitch_led`, ...) or the MIDI LED
    /// (`transport.midi_led`) is lit at `now`.
    public func led_lit(_ id: String, _ now: Double) -> Bool {
        if id == "transport.midi_led" {
            return now < midi_until
        }
        let (section, name) = split_once(id) ?? (id, "")
        guard let k0 = index_of(section, "tb303_") else {
            return false
        }
        let k = min(k0, 1)
        let s = synth[k]
        let pattern = rows[k].pattern
        let step = s.step(pattern)
        switch name {
        case "pitch_led": return s.pitch_mode
        case "down_led": return step.down
        case "up_led": return step.up
        case "accent_led": return step.accent
        case "slide_led": return step.slide
        case "note_led": return !step.rest
        case "rest_led": return step.rest
        default:
            guard name.hasPrefix("key"), name.hasSuffix("_led"),
                  let note = UInt8(name.dropFirst(3).dropLast(4)) else { return false }
            return s.note_lit(pattern, note, now)
        }
    }

    func step_look(_ c: Ctl) -> Look {
        let n = c.name()
        let step = clamp((n.hasPrefix("step") ? Int(n.dropFirst(4)) : nil) ?? 1, 1, 16) - 1
        if c.section == "tr808" {
            let lit = steps808[inst808][step]
            return .onOff(lit != (playing_step808 == step))
        } else {
            var v = steps909[inst909][step]
            if playing_step909 == step {
                v = v == 0 ? 2 : 0
            }
            // A song's step byte may be above 3. The original draws every value above 2 as the
            // flam frame (docs/ui_spec.md section 7), and that is what the engine plays: the
            // flam pass retriggers every value above 2, so 4 is an accent with a flam and
            // 5..=255 the flam hit alone.
            return .value(min(v, 3))
        }
    }
}
