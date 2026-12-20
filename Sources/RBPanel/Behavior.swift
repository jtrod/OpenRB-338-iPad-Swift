// follows crates/orb-ui/src/behavior.rs. The interaction math of
// the original's widgets (docs/ui_spec.md section 2), as pure functions, unit-tested without a
// window. The geometry (a knob's drag span, a fader's track and handle, the drum machines' step
// cells and instrument hit areas) is the layout table's, in panel units (`Ctl`).
//
// Left out: `step_mods`, which reads egui's keyboard modifiers (the computer keyboard is out of
// this change), and its test `the_909_step_modifiers_are_cmd_and_option_on_macos`.

/// Highest knob position (the knob keeps p in 0..=1000).
public let KNOB_MAX = 1000
/// Highest fader position (0..=999).
public let FADER_MAX = 999

/// A fader's geometry in panel units: the track's height and the handle's (the original's
/// mixer faders: 54 and 11).
public struct Fader: Equatable, Sendable {
    public var track: Int
    public var handle: Int

    public init(track: Int, handle: Int) {
        self.track = track
        self.handle = handle
    }

    /// The handle's travel: the track less the handle (43 for the original's 54 and 11).
    public func travel() -> Int {
        max(track - handle, 1)
    }

    /// The scale `k = 10000 / travel`, integer (`CBitmapFaderView`: 232 for a travel of 43).
    public func k() -> Int {
        10000 / travel()
    }
}

/// The knob position after a drag: grabbed at `p0` with the pointer at `y0`, now at `y`
/// (panel units, `span` the drag for the full range). Up increases; the span is 5 times
/// larger when `fine`.
public func knob_drag(_ p0: Int, _ y0: Float, _ y: Float, _ span: Float, _ fine: Bool) -> Int {
    let span = fine ? span * 5.0 : span
    let d = asI32(Float(KNOB_MAX) * (y0 - y) / span)
    return min(max(p0 + d, 0), KNOB_MAX)
}

/// The value 0..=127 sent for the position (`sub_467F1A`).
public func knob_send(_ p: Int) -> Int {
    (127 * p + 500) / 1000
}

/// The position for a value from the engine (`sub_4A637D`).
public func knob_from_engine(_ v: Int) -> Int {
    (1000 * v + 63) / 127
}

/// The pointer angle of a position in degrees: 0 = up, clockwise positive, -135 to +135.
public func knob_angle(_ p: Int) -> Float {
    -135.0 + 270.0 * Float(p) / Float(KNOB_MAX)
}

/// The value 0..=127 sent for a fader position (`sub_469614`).
public func fader_send(_ p: Int) -> Int {
    (127 * p + 500) / 1000
}

/// The handle's top edge, from the track's top (panel units).
public func fader_handle_top(_ p: Int, _ f: Fader) -> Float {
    (1.0 - Float(p) / Float(FADER_MAX)) * Float(f.travel())
}

/// Whether a point `y` (from the track's top) is on the handle at position `p`.
public func fader_on_handle(_ p: Int, _ y: Float, _ f: Fader) -> Bool {
    let top = fader_handle_top(p, f)
    return y >= top && y < top + Float(f.handle)
}

/// Mouse down on the track outside the handle: the handle's center jumps to the pointer
/// (`p = (bottom - y - handle/2 + 2) * k / 10`, integer, clamped).
public func fader_jump(_ y: Float, _ f: Fader) -> Int {
    let y = asI32(y.rounded(.down))
    return min(max((f.track - y - f.handle / 2 + 2) * f.k() / 10, 0), FADER_MAX)
}

/// The fader position after a drag of the handle (up increases, no fine mode).
public func fader_drag(_ p0: Int, _ y0: Float, _ y: Float, _ f: Fader) -> Int {
    min(max(p0 + asI32(Float(f.k()) * (y0 - y) / 10.0), 0), FADER_MAX)
}

/// The extra steps of a held repeat button after `t` ms (`sub_4A6C30`): one per 100 ms from
/// 400 ms, and from 2400 ms one more per 20 ms. The mouse down itself gives one step.
public func repeat_extra_steps(_ t_ms: UInt32) -> UInt32 {
    let a: UInt32 = t_ms >= 400 ? min(t_ms - 400, 2399) / 100 : 0
    let b: UInt32 = t_ms >= 2400 ? (t_ms - 2400) / 20 : 0
    return a + b
}

/// The pattern grid's button 1..=8 for a point in its 68 x 40 area (`sub_41A5B0`).
public func pattern_grid_button(_ dx: Float, _ dy: Float) -> UInt8 {
    let col = min(max(asI32(4.0 * dx / 68.0), 0), 3)
    let row = min(max(asI32(2.0 * dy / 40.0), 0), 1)
    return UInt8(4 * row + col + 1)
}

/// The position (0 or 1) a two-position switch draws for its controller value `v`, which a
/// song may hold out of 0..=1 (RB-AM.rbm's demo song has a 303 waveform of 127, task-156).
/// orb draws the position the engine plays: the PCF's mode is low-pass (1) only at 1, and
/// every other switch reads any value but 0 as its second position (docs/ui_spec.md
/// section 2).
public func switch_position(_ id: String, _ v: UInt8) -> UInt8 {
    if id == "pcf.mode" {
        return v == 1 ? 1 : 0
    } else {
        return v != 0 ? 1 : 0
    }
}

/// The modifier keys that matter for the TR-909's step buttons: the original's Ctrl (`ctrl`)
/// and Alt (`alt`). The touch path has none; the flam button gives the flam.
public struct Mods: Equatable, Sendable {
    public var ctrl: Bool
    public var alt: Bool

    public init(ctrl: Bool = false, alt: Bool = false) {
        self.ctrl = ctrl
        self.alt = alt
    }
}

/// The new value of a TR-909 step on mouse down, from its value `c` (`CTR909PatternView`):
/// accent: off <-> 2; Ctrl+Alt or the flam button: off <-> 3; Ctrl: off <-> 1; Alt: off <-> 2;
/// otherwise off -> 1 -> 2 -> off.
public func tr909_step_value(_ c: UInt8, _ accent_row: Bool, _ flam_on: Bool, _ m: Mods) -> UInt8 {
    let toggle = { (on_value: UInt8) -> UInt8 in c == on_value ? 0 : on_value }
    if accent_row {
        return c != 0 ? 0 : 2
    }
    if (m.ctrl && m.alt) || flam_on {
        return toggle(3)
    } else if m.ctrl {
        return toggle(1)
    } else if m.alt {
        return toggle(2)
    } else {
        return (c &+ 1) % 3
    }
}

/// A run of equal cells of an instrument hit area: from `x0`, `w` wide, numbered from `first`
/// (panel units; the run ends where the next one starts).
public struct Segment: Equatable, Sendable {
    public var x0: Float
    public var w: Float
    public var first: Int
}

/// An instrument hit area of a drum machine (a legend row, the 808's upper labels, the 909's
/// name row): its rectangle, its cells, the instruments' count, and whether a point left of
/// the first cell still counts as the first cell (the 909's rows: everything left of x 26 of
/// the section is AC).
public struct SelectArea: Equatable, Sendable {
    public var x: Float
    public var y: Float
    public var w: Float
    public var h: Float
    public var segments: [Segment]
    public var count: Int
    public var open_left: Bool
}

/// The instrument under a point (panel units), tested against a drum machine's hit areas in
/// order: the first area whose rows hold `y` (and whose columns hold `x`, unless it is open
/// to the left) answers (docs/ui_spec.md sections 6 and 7).
public func select_hit(_ areas: [SelectArea], _ x: Float, _ y: Float) -> Int? {
    for a in areas {
        if !inRange(y, a.y, a.y + a.h) {
            continue
        }
        let inside = inRange(x, a.x, a.x + a.w)
        if !inside && !(a.open_left && x < a.x) {
            continue
        }
        guard let first = a.segments.first else { return nil }
        let i: Int
        if let s = a.segments.last(where: { $0.x0 <= x }) {
            i = s.first + asI32(((x - s.x0) / s.w).rounded(.down))
        } else if a.open_left {
            i = first.first
        } else {
            return nil
        }
        return (0..<a.count).contains(i) ? i : nil
    }
    return nil
}

/// The step under `x` of a step strip starting at `x0` with cells `cell` wide (panel units):
/// 0..16 (the original's 808: 16 cells of 16 px from x 14 of the section; the 909: of 21 px
/// from x 26).
public func strip_step(_ x0: Float, _ cell: Float, _ x: Float) -> Int? {
    let i = ((x - x0) / cell).rounded(.down)
    return inRange(i, 0.0, 16.0) ? asUsize(i) : nil
}

/// The digits of a seven-segment display of `n` digits showing `value`, right-aligned with
/// blank (nil) leading zeros; nil is a disabled display (all blank).
public func digit_frames(_ value: Int?, _ n: Int) -> [UInt8?] {
    var frames = [UInt8?](repeating: nil, count: n)
    guard let value else {
        return frames
    }
    var p = 1
    for _ in 0..<n { p *= 10 }
    var v = min(max(value, 0), p - 1)
    for i in (0..<n).reversed() {
        frames[i] = UInt8(v % 10)
        v /= 10
        if v == 0 {
            break
        }
    }
    return frames
}
