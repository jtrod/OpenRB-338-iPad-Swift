// follows crates/orb-ui/src/skin/svg.rs (the modern
// skin's part choice and painting), the selection marks of crates/orb-ui/src/skin/mod.rs
// (`mark`), and the placing of crates/orb-ui/src/app.rs's `paint_part_in`.
//
// Rust paints with egui; here the painting becomes a list of items, plain data, which the app's
// view draws with layers. The list knows no part by name: every part is named by the table (a
// row's part, its parameters) or composed from a row's part by the naming rules of the part set
// (assets/ui/README.md):
// - a state part is the row's part's family (its name up to the last `_`) and the state:
//   `on`/`off`, `rest`/`pressed`, `lit`, a value `0`, `1`, ...; a row's `on=` and `off=` name
//   its parts outright (`-` for none); a held key shows `<family><on|off>_pressed` when the set
//   has it;
// - a meter's state 0..=10 is mapped through its `map=` to the part's number;
// - a knob is `<part>_body` and `<part>_pointer`, turned about the rectangle's center;
// - a fader is the row's part (the track) and `<family>handle`, the handle part's size;
// - a display's part is `<prefix>0..9,<blank>`: a digit is `<prefix><d>`, its cell the size of
//   `<prefix>0`.
//
// Left out: the wordmark's startup animation (`logo_anim`; the logo is drawn in its final
// state, `logo_t` None), the plugin's variants (`plugin=`, the hidden controls) and the
// classic skin.

import Foundation

// MARK: - embed.rs: the lit voices

/// The drum voices that light in the panel in the plugin's note mode (task-202). The app has no
/// note mode: its panel's `Lit` is always empty. Kept for `mark`, as Rust has it.
public struct Lit: Equatable, Sendable {
    /// Per device (808, 909): the sounds lit.
    public var mask: (UInt32, UInt32) = (0, 0)
    /// Per device: AC is lit.
    public var ac: (Bool, Bool) = (false, false)

    public init() {}

    public static func == (a: Lit, b: Lit) -> Bool {
        a.mask == b.mask && a.ac == b.ac
    }
}

// MARK: - skin/mod.rs: the selection marks

/// A drum machine's selection mark: whether its instrument is the selected one and whether its
/// voice is lit in the plugin's note mode.
public struct Mark: Equatable, Sendable {
    public var selected: Bool
    public var lit: Bool
}

/// The state of the selection mark `slot` of the drum machine `section` (`tr808`, `tr909`):
/// on the 808 the legend's chips (`upper` false, 0..=11) and the upper labels' (`upper`, the
/// slots 3..=7 as 0..=4); on the 909 its instruments 0..=11. The 808's selected instrument
/// shows on the upper label when its shared slot's switch is up.
public func mark(_ panel: Panel, _ lit: Lit, _ section: String, _ upper: Bool, _ slot: Int) -> Mark {
    if section == "tr808" {
        let i = min(panel.inst808, 11)
        let up = (3...7).contains(i) && panel.switch_position("tr808.slot\(i)_switch") == 0
        let selected = up == upper && (up ? i - 3 : i) == slot
        let l: Bool
        if upper {
            l = lit.mask.0 & (1 << UInt32(slot + 11)) != 0
        } else if slot == 0 {
            l = lit.ac.0
        } else {
            l = slot <= 11 && lit.mask.0 & (1 << UInt32(slot - 1)) != 0
        }
        return Mark(selected: selected, lit: l)
    } else {
        let selected = !upper && min(panel.inst909, 11) == slot
        let l: Bool
        if upper {
            l = false
        } else if slot == 0 {
            l = lit.ac.1
        } else {
            l = slot <= 11 && lit.mask.1 & (1 << UInt32(slot - 1)) != 0
        }
        return Mark(selected: selected, lit: l)
    }
}

// MARK: - skin/svg.rs: the part names

/// The part the modern skin draws for a control in its current state (`pressed`: a finger
/// holds it; `now` the time in seconds). Not for knobs, faders and displays, which are composed
/// (their row's part is returned). (`SvgSkin::part_name`)
public func part_name(_ panel: Panel, _ c: Ctl, _ pressed: Bool, _ now: Double,
                      _ parts: PartSet = .embedded) -> String {
    let fam = c.family()
    switch panel.look(c, now) {
    case .plain:
        return c.part
    case .onOff(let on):
        let key = on ? "on" : "off"
        if let p = c.param(key) {
            return p
        }
        let base = "\(fam)\(key)"
        // a routing key shows pressed while held, its lamp alone shows the state
        let held = "\(base)_pressed"
        return pressed && parts.part(held) != nil ? held : base
    case .push:
        return "\(fam)\(pressed ? "pressed" : "rest")"
    case .lit:
        return "\(fam)lit"
    case .value(let v):
        return "\(fam)\(v)"
    case .meter(let byte):
        let state = meter_state(byte)
        var v = state
        if let m = c.params.nums("map"), Int(state) < m.count {
            v = UInt8(clamp(m[Int(state)].rounded(.towardZero), 0, 255))
        }
        return "\(fam)\(v)"
    }
}

// MARK: - the draw list

/// The layers of the panel, bottom to top, as `SvgSkin::paint` draws them.
public enum DrawLayer: Int, Sendable, Comparable {
    /// The backgrounds and the wordmark: they never change.
    case under
    /// The rows' focus bars.
    case focus
    /// The controls, each in its state.
    case control
    /// The static art over the controls.
    case over
    /// The drum machines' step keys.
    case steps
    /// The drum machines' selection marks.
    case marks

    public static func < (a: DrawLayer, b: DrawLayer) -> Bool { a.rawValue < b.rawValue }
}

/// A rectangle in panel units.
public struct PanelRect: Equatable, Sendable {
    public var x: Float
    public var y: Float
    public var w: Float
    public var h: Float

    public init(_ x: Float, _ y: Float, _ w: Float, _ h: Float) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

/// What an item draws.
public enum DrawContent: Equatable, Sendable {
    /// The SVG part `name`, filling `DrawItem.rect` (the art's rectangle, its bleed included),
    /// turned by `angle` radians (clockwise) about `pivot` (fractions of the art's rectangle).
    case part(name: String, angle: Float, pivot: Vec2)
    /// The kit's splash picture, filling the rectangle (the 808's mod window).
    case splash
    /// The kit's name, centered in the rectangle, in Inter at `size` panel units, in `ink`
    /// (`0xRRGGBB`), clipped to the rectangle.
    case modName(size: Float, ink: UInt32)
}

/// One item of the draw list.
public struct DrawItem: Equatable, Sendable {
    /// Its layer.
    public var layer: DrawLayer
    /// What it is, stable from frame to frame: the row's id (with `@<row>`, its index in the
    /// table, when two rows share it: the 303's ACCENT knob and button), and a suffix for a row
    /// that draws several items (`#pointer`, `#digit1`, ...). The view keeps one layer per key.
    public var key: String
    /// Where, in panel units.
    public var rect: PanelRect
    public var content: DrawContent
}

/// The panel's state the list is made of, for one frame (Rust's `skin::Frame`).
public struct DrawFrame {
    public var panel: Panel
    /// Whether each control of the layout shows pressed (a finger holds it), by index in
    /// `Layout.controls`.
    public var pressed: [Bool]
    /// The time, seconds (the 303's lit notes).
    public var now: Double
    /// The voices lit (none in the app).
    public var lit = Lit()

    public init(panel: Panel, pressed: [Bool], now: Double) {
        self.panel = panel
        self.pressed = pressed
        self.now = now
    }
}

/// The modern skin's rows by drawing layer, and its part set. (`SvgSkin`)
public struct DrawList: Sendable {
    public let layout: Layout
    public let parts: PartSet
    /// The backgrounds and the wordmark, in the table's order.
    let under: [Ctl]
    /// The rows' focus bars.
    let focus: [Ctl]
    /// The static art over the controls.
    let over: [Ctl]
    /// The drum machines' selection marks.
    let marks: [Ctl]
    /// Each control's key (`DrawItem.key`), by index in `layout.controls`.
    let keys: [String]

    /// The list maker of a table's rows drawn with `parts`. (`SvgSkin::new`)
    public init(rows: [Ctl], parts: PartSet) throws(TableError) {
        let of = { (kinds: [String]) in rows.filter { kinds.contains($0.kind) } }
        layout = try Layout.from_rows(rows)
        self.parts = parts
        under = of(["bg", "logo"])
        focus = of(["focus"])
        over = of(["fg"])
        marks = of(["mark"])
        var count: [String: Int] = [:]
        for c in layout.controls {
            count[c.id, default: 0] += 1
        }
        keys = layout.controls.enumerated().map { i, c in
            count[c.id]! > 1 ? "\(c.id)@\(i)" : c.id
        }
    }

    /// The modern skin: `layout.tsv` and the parts of the app's SVG fixtures. (`modern`)
    public static let modern: DrawList = {
        do {
            return try DrawList(rows: LAYOUT_ROWS, parts: .embedded)
        } catch {
            fatalError("the modern skin's layout.tsv: \(error)")
        }
    }()

    /// The items of a frame, bottom to top. (`SvgSkin::paint`)
    public func items(_ f: DrawFrame) -> [DrawItem] {
        var out: [DrawItem] = []
        out.reserveCapacity(600)
        for r in under {
            // the logo in its final state (`paint_logo_in` with `t` None)
            put_row(&out, .under, r.id, r.part, r)
        }
        for r in focus {
            let on = r.row() == f.panel.focus
            let name = on ? (r.param("on") ?? r.part) : r.part
            put_row(&out, .focus, r.id, name, r)
        }
        for (i, c) in layout.controls.enumerated() {
            let pressed = i < f.pressed.count ? f.pressed[i] : false
            put_control(&out, f, c, keys[i], pressed)
        }
        for r in over {
            put_row(&out, .over, r.id, r.part, r)
        }
        for c in layout.controls where c.kind == "steps" {
            let name = part_name(f.panel, c, false, 0.0, parts)
            put_row(&out, .steps, c.id, name, c)
        }
        for m in marks {
            put_mark(&out, f, m)
        }
        return out
    }

    /// The part `name` (`-`: none) at the control's rectangle `(x, y, w, h)` (panel units),
    /// grown by the part's bleed, turned by `rot` (radians, and the pivot in the control's
    /// rectangle). A name no part has draws nothing. (`paint_part`, `paint_part_in`)
    func put_part(
        _ out: inout [DrawItem], _ layer: DrawLayer, _ key: String, _ name: String,
        _ rect: (Float, Float, Float, Float), _ rot: (Float, Vec2)? = nil
    ) {
        guard name != "-", let part = parts.part(name) else { return }
        let (x, y, w, h) = rect
        // `rect` is the control's rectangle; the art reaches `bleed` panel units beyond it
        let k = w / max(part.w, Float.ulpOfOne)
        let b = part.bleed * k
        let art = PanelRect(x - b, y - b, w + 2 * b, h + 2 * b)
        var angle: Float = 0
        var pivot = Vec2(0.5, 0.5)
        if let (a, origin) = rot {
            // the pivot is given in the control's rectangle; the image is the art's
            let pb = part.bleed
            pivot = Vec2(
                (origin.x * part.w + pb) / (part.w + 2.0 * pb),
                (origin.y * part.h + pb) / (part.h + 2.0 * pb)
            )
            angle = a
        }
        out.append(DrawItem(layer: layer, key: key, rect: art,
                            content: .part(name: name, angle: angle, pivot: pivot)))
    }

    func put_row(_ out: inout [DrawItem], _ layer: DrawLayer, _ key: String, _ name: String,
                 _ c: Ctl) {
        put_part(&out, layer, key, name, (c.x, c.y, c.w, c.h))
    }

    /// A control (not a step key): its parts in its state. (`paint_control`)
    func put_control(_ out: inout [DrawItem], _ f: DrawFrame, _ c: Ctl, _ key: String,
                     _ pressed: Bool) {
        switch c.kind {
        case "area", "steps":
            break
        case "modview":
            put_row(&out, .control, key, c.part, c)
            put_mod_view(&out, c, key)
        case "knob":
            let p = f.panel.knob(c.id)
            put_row(&out, .control, key, "\(c.part)_body", c)
            let angle = knob_angle(p) * Float.pi / 180
            put_part(&out, .control, "\(key)#pointer", "\(c.part)_pointer",
                     (c.x, c.y, c.w, c.h), (angle, Vec2(0.5, 0.5)))
        case "fader":
            put_row(&out, .control, key, c.part, c)
            let handle = "\(c.family())handle"
            let top = fader_handle_top(f.panel.fader(c.id), c.fader())
            if let h = parts.part(handle) {
                put_part(&out, .control, "\(key)#handle", handle, (c.x, c.y + top, h.w, h.h))
            }
        case "display":
            put_display(&out, c, key, f.panel.display(c.id))
        default:
            let name = part_name(f.panel, c, pressed, f.now, parts)
            put_row(&out, .control, key, name, c)
        }
    }

    /// A seven-segment display: `n` cells, the width over a digit part's, centered.
    /// (`paint_display`)
    func put_display(_ out: inout [DrawItem], _ c: Ctl, _ key: String, _ value: Int?) {
        let spec = c.part.split(separator: ",", omittingEmptySubsequences: false)
        var prefix = spec.first.map(String.init) ?? ""
        if prefix.hasSuffix("0..9") {
            prefix = String(prefix.dropLast(4))
        }
        let blank = spec.count > 1 ? String(spec[1]) : "-"
        guard let cell = parts.part("\(prefix)0") else {
            return
        }
        let n = asUsize(c.w / cell.w)
        let x0 = c.x + (c.w - cell.w * Float(n)) / 2.0
        for (i, d) in digit_frames(value, n).enumerated() {
            let name = d.map { "\(prefix)\($0)" } ?? blank
            let x = x0 + cell.w * Float(i)
            put_part(&out, .control, "\(key)#digit\(i)", name, (x, c.y, cell.w, cell.h))
        }
    }

    /// The 808's mod window: the kit's splash picture in `picture` (x y w h in the window)
    /// under the `glass` part, the kit's name in `name` in the `font` size and `ink` color.
    /// (`paint_mod_view`)
    func put_mod_view(_ out: inout [DrawItem], _ c: Ctl, _ key: String) {
        if let r = c.params.nums("picture"), r.count == 4 {
            let (px, py, pw, ph) = (r[0], r[1], r[2], r[3])
            out.append(DrawItem(layer: .control, key: "\(key)#splash",
                                rect: PanelRect(c.x + px, c.y + py, pw, ph), content: .splash))
            if let glass = c.param("glass") {
                put_part(&out, .control, "\(key)#glass", glass, (c.x + px, c.y + py, pw, ph))
            }
        }
        if let r = c.params.nums("name"), r.count == 4 {
            let (nx, ny, nw, nh) = (r[0], r[1], r[2], r[3])
            let size = c.params.num("font") ?? nh / 3.0
            let ink = c.param("ink").flatMap(hex_color) ?? 0xFFFFFF
            out.append(DrawItem(layer: .control, key: "\(key)#name",
                                rect: PanelRect(c.x + nx, c.y + ny, nw, nh),
                                content: .modName(size: size, ink: ink)))
        }
    }

    /// A selection mark in its state: its part when its instrument is selected, `lit=` when
    /// its voice is lit, `litsel=` when both (`-` or none: nothing). (`paint_mark`)
    func put_mark(_ out: inout [DrawItem], _ f: DrawFrame, _ c: Ctl) {
        let slot = asUsize(c.params.num("slot") ?? 0.0)
        let upper = c.param("upper") == "1"
        let m = mark(f.panel, f.lit, c.section, upper, slot)
        let name: String?
        switch (m.selected, m.lit) {
        case (true, false): name = c.part
        case (false, true): name = c.param("lit")
        case (true, true): name = c.param("litsel")
        case (false, false): name = nil
        }
        if let name {
            put_row(&out, .marks, c.id, name, c)
        }
    }
}

/// A color `rrggbb` (an optional `#`), as `0xRRGGBB`.
func hex_color(_ s: String) -> UInt32? {
    let s = s.hasPrefix("#") ? String(s.drop { $0 == "#" }) : s
    guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
    return v
}
