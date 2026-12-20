// follows crates/orb-ui/src/controller.rs, the one
// controller of the panel: all the input of the panel, run on the modern layout (`Layout`, in
// panel units), with the original's interaction (docs/ui_spec.md section 2): the hit tests and
// gestures of every control kind, knob and fader drags (Shift: fine), the fader's jump, the
// repeat and wind buttons, the drum machines' step strips and instrument selection, the rows'
// focus and the logo. Also app.rs's `View` (the panel fitted to a window).
//
// egui runs the Rust controller once per frame on the pointer's state (immediate mode). Here
// each pointer event (`pointerMoved`, `pointerDown`, `pointerUp`) and each `frame` is one such
// run, so a test that sends one event per frame drives it as the Rust tests drive egui. egui's
// widget that a press lands on is its hit test: the topmost area that holds the point, else the
// closest one within `interact_radius` (5 points); `touch_target_at` (Touch.swift) is that hit
// test, for both paths.
//
// Left out: the computer keyboard (`keyboard`, `act`, `key_held`: no computer key
// holds a button, `Aux.key_held` is false), the cursor shapes, the MIDI-held buttons' input,
// the plugin's hidden controls and pattern drag-out.

/// egui's `interact_radius`, points: a press this near an area, and on no other, takes it.
public let INTERACT_RADIUS: Float = 5.0

/// What the controller tells the link: the knob a double click resets, and the logo's sound.
public protocol ControllerLink: AnyObject {
    /// The value a double click resets the knob `id` to: its value in a new empty song.
    func knob_default(_ id: String) -> UInt8?
    /// The logo plays the mod's startup sound.
    func startup_sound()
}

/// app.rs's `View`: the panel's place on screen, in points.
public struct View: Equatable, Sendable {
    public var origin: Pos2
    /// Points per panel unit.
    public var scale: Float

    public init(origin: Pos2, scale: Float) {
        self.origin = origin
        self.scale = scale
    }

    /// The largest panel-shaped area centered in `avail` (x, y, w, h in points), snapped to
    /// whole pixels at `ppp` pixels per point. An empty `avail` gets a panel one point wide.
    /// (`View::fit`)
    public static func fit(_ avail: PanelRect, _ ppp: Float) -> View {
        let size = Vec2(PANEL_W, PANEL_H)
        let scale = max(min(avail.w / size.x, avail.h / size.y), 1.0 / size.x)
        let cx = avail.x + avail.w / 2 - size.x * scale / 2
        let cy = avail.y + avail.h / 2 - size.y * scale / 2
        // egui's `round_to_pixels`
        return View(origin: Pos2((cx * ppp).rounded() / ppp, (cy * ppp).rounded() / ppp),
                    scale: scale)
    }

    /// A rectangle of the panel on screen.
    public func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> PanelRect {
        PanelRect(origin.x + x * scale, origin.y + y * scale, w * scale, h * scale)
    }

    /// Screen point to panel units.
    public func to_panel(_ p: Pos2) -> Pos2 {
        Pos2((p.x - origin.x) / scale, (p.y - origin.y) / scale)
    }
}

/// Per-control gesture state of the pointer (Rust keeps one per control in egui's memory; one
/// pointer holds one control at a time, so one is kept here, for the control pressed).
struct Gesture {
    var p0 = 0
    var y0: Float = 0
    var fine = false
    var t0: Double = 0
    var taken: UInt32 = 0
    var new_value: UInt8 = 0
    var last_step = 0
}

/// The panel's controller: the panel model, its input by pointer and by touch, and what shows
/// pressed.
public final class Controller {
    /// The panel's state.
    public var panel: Panel
    public let layout: Layout
    /// The link to the player (the double click's reset, the logo's sound); none for a panel
    /// without a song.
    public weak var link: ControllerLink?
    /// Points per panel unit (the view's scale): the hit test's radius is
    /// `INTERACT_RADIUS / scale` panel units.
    public var scale: Float = 1.0

    // the pointer (panel units)
    var pos = Pos2(0, 0)
    var button = false
    var origin = Pos2(0, 0)
    var shift = false
    var mods = Mods()
    var time: Double = 0
    /// What the press landed on, while the button is down.
    var target: Target?
    /// The press's gesture.
    var g = Gesture()
    /// The last click: what, when, where (the double click).
    var lastClick: (Target, Double, Pos2)?
    var pointerPressed: Int?

    // the touches (Touch.swift)
    var touches = Touches()
    var touchPressed: [Int] = []

    public init(panel: Panel = Panel(), layout: Layout = MODERN_LAYOUT) {
        self.panel = panel
        self.layout = layout
    }

    /// Per control of the layout, whether it shows pressed (the pointer or a finger holds a
    /// button).
    public var pressed: [Bool] {
        var p = [Bool](repeating: false, count: layout.controls.count)
        if let n = pointerPressed {
            p[n] = true
        }
        for n in touchPressed {
            p[n] = true
        }
        return p
    }

    // MARK: the pointer's events

    /// The pointer moved to `p` (panel units).
    public func pointerMoved(_ p: Pos2, time: Double? = nil) {
        pos = p
        run(time, pressedNow: false)
    }

    /// The primary button went down at the pointer, with Shift (`shift`: a fine drag) and the
    /// 909's modifiers (`mods`: the original's Ctrl and Alt).
    public func pointerDown(shift: Bool = false, mods: Mods = Mods(), time: Double? = nil) {
        button = true
        origin = pos
        self.shift = shift
        self.mods = mods
        target = touch_target_at(layout, pos, INTERACT_RADIUS / scale)
        run(time, pressedNow: true)
    }

    /// The primary button went up at the pointer.
    public func pointerUp(time: Double? = nil) {
        let was = target
        button = false
        target = nil
        run(time, pressedNow: false)
        // egui's click: a release on what was pressed, near the press; and its double click
        if let t = was {
            let d = (pos.x - origin.x) * (pos.x - origin.x) + (pos.y - origin.y) * (pos.y - origin.y)
            if d <= 36.0 / (scale * scale) {
                if let (lt, ltime, lpos) = lastClick, lt == t, self.time - ltime <= 0.3,
                   abs(lpos.x - pos.x) * scale <= 6, abs(lpos.y - pos.y) * scale <= 6 {
                    lastClick = nil
                    double_clicked(t)
                } else {
                    lastClick = (t, self.time, pos)
                }
            }
        }
    }

    /// A frame with no pointer event: held repeat buttons step on, the touches' too.
    public func frame(time: Double? = nil, anyTouches: Bool = true) {
        run(time, pressedNow: false)
        touch_frame(anyTouches: anyTouches)
    }

    // MARK: one run of the pointer path (`App::panel_input` and `focus_click`)

    func run(_ t: Double?, pressedNow: Bool) {
        if let t {
            time = t
        } else {
            time += 0.016
        }
        panel.held = nil
        if pressedNow {
            focus_click(origin)
        }
        pointerPressed = nil
        for (n, c) in layout.controls.enumerated() {
            if control(c, n, pressedNow) {
                pointerPressed = n
            }
        }
        drum_strips(pressedNow)
        instrument_selection()
    }

    /// Whether the pointer's button is down on `t` (egui's `is_pointer_button_down_on`).
    func down_on(_ t: Target) -> Bool {
        button && target == t
    }

    /// A press gives the row under it the focus (`sub_42ADBB`); a press on the logo plays the
    /// mod's startup sound. (`focus_click`)
    func focus_click(_ p: Pos2) {
        if let r = layout.row_at(p) {
            panel.focus = r
        }
        // the logo (`sub_42A799`) plays the mod's startup sound, whatever the preference
        if layout.on_logo(p) {
            link?.startup_sound()
        }
    }

    /// One control's input; whether it shows pressed. (`control_input`)
    func control(_ c: Ctl, _ n: Int, _ pressedNow: Bool) -> Bool {
        switch c.kind {
        // display only; the 808's mod window takes no input of its own
        case "area", "steps", "display", "led", "meter", "modview":
            return false
        case "knob":
            knob(c, n, pressedNow)
            return false
        case "fader":
            fader(c, n, pressedNow)
            return false
        default:
            let down = down_on(.control(n))
            let first = down && pressedNow
            switch c.kind {
            case "repeat", "wind":
                repeat_(c, down, first)
            case "switch", "toggle", "radio", "trigger", "grid":
                if first {
                    panel.press(c.id, time)
                }
            // A click anywhere on a two-position switch flips the position it shows.
            case "hswitch", "vswitch":
                if first {
                    let v = 1 - panel.switch_position(c.id)
                    panel.set_switch(c.id, v)
                }
            default:
                break
            }
            return down
        }
    }

    /// Repeat and wind buttons: one step at mouse down, then the held-button schedule.
    /// (`repeat`)
    func repeat_(_ c: Ctl, _ down: Bool, _ first: Bool) {
        if first {
            g.t0 = time
            g.taken = 0
        }
        if down {
            let t = UInt32(clamp(((time - g.t0) * 1000.0).rounded(.towardZero), 0, Double(UInt32.max)))
            let total = 1 + repeat_extra_steps(t)
            while g.taken < total {
                panel.arrow(c.id)
                g.taken += 1
            }
        }
    }

    /// A knob: a vertical drag over the layout's `span` for the full range (5 times with Shift
    /// held at mouse down), no jump. (`knob`; its double click is `double_clicked`)
    func knob(_ c: Ctl, _ n: Int, _ pressedNow: Bool) {
        guard down_on(.control(n)) else { return }
        panel.held = c.id
        if pressedNow {
            // Mouse down grabs the knob where it is (no jump); Shift now means fine.
            g.p0 = panel.knob(c.id)
            g.y0 = origin.y
            g.fine = shift
        }
        let v = knob_drag(g.p0, g.y0, pos.y, c.knob_span(), g.fine)
        panel.set_knob(c.id, v)
    }

    /// A double click sets a knob to its value in a new empty song (docs/ui_spec.md section 2);
    /// a panel without a link has no such song.
    func double_clicked(_ t: Target) {
        guard case .control(let n) = t else { return }
        let c = layout.controls[n]
        if c.kind == "knob", let v = link?.knob_default(c.id) {
            panel.set_knob(c.id, knob_from_engine(Int(v)))
        }
    }

    /// A fader: a press off the handle jumps the handle's center to the pointer, then the
    /// handle follows the drag. (`fader`)
    func fader(_ c: Ctl, _ n: Int, _ pressedNow: Bool) {
        guard down_on(.control(n)) else { return }
        let f = c.fader()
        panel.held = c.id
        if pressedNow {
            let y = origin.y - c.y
            let p = panel.fader(c.id)
            if !fader_on_handle(p, y, f) {
                panel.set_fader(c.id, fader_jump(y, f))
            }
            g.p0 = panel.fader(c.id)
            g.y0 = y + c.y
        }
        panel.set_fader(c.id, fader_drag(g.p0, g.y0, pos.y, f))
    }

    /// The step strips of the two drum machines: press sets the step to the opposite (808)
    /// or the cycled value (909) and a drag paints every crossed step with that value.
    /// (`drum_strips`)
    func drum_strips(_ pressedNow: Bool) {
        for (n, s) in layout.strips.enumerated() where down_on(.strip(n)) {
            let is808 = s.section == "tr808"
            let p = pressedNow ? origin : pos
            guard let step = strip_step(s.x, s.cell(), p.x) else { continue }
            if pressedNow {
                g.new_value = is808
                    ? (panel.steps808[panel.inst808][step] ? 0 : 1)
                    : panel.step909_new_value(step, mods)
                g.last_step = step
            }
            // Every step crossed since the last frame.
            for k in min(g.last_step, step)...max(g.last_step, step) {
                if is808 {
                    panel.set_step808(k, g.new_value != 0)
                } else {
                    panel.set_step909(k, g.new_value)
                }
            }
            g.last_step = step
        }
    }

    /// The drum machines' legends and name rows select the instrument; dragging keeps
    /// selecting, over all of the machine's hit areas. (`instrument_selection`)
    func instrument_selection() {
        for (n, a) in layout.selects.enumerated() where down_on(.select(n)) {
            if let i = layout.select_hit(a.section, pos) {
                panel.select_instrument(a.section == "tr808", i)
            }
        }
    }
}
