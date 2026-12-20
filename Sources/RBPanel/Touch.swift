// follows crates/orb-ui/src/controller/touch.rs.
// Multi-touch on the panel: every finger is tracked on its own. A touch grabs the control under
// it at touch-down and feeds that control the same gesture math as the pointer (Behavior.swift),
// with its own position, so several controls can be held and dragged at once.
//
// The app sends each `UITouch` here (`touch`), with its identifier, its phase, its point in
// panel units and whether it started near the screen's edge; the pointer path stays idle.
//
// A cancelled touch (iPadOS took it for a system gesture) puts back what the touch changed on a
// knob, a fader or a step strip, and lets go of what it held. A button that acts at touch-down
// cannot be put back, so a touch that starts within `EDGE` points of the screen's edge, where
// the system's swipes start, holds a button's action until it lifts: a cancel then leaves the
// button as it was.
//
// A double tap does not reset a knob: Rust's touch path has no double tap, and neither has this
// one.

/// How many times the finger travels for the same change when fine: the desktop's Shift on a
/// knob (`knob_drag`), applied to faders too.
public let FINE_TRAVEL: Float = 5.0

/// Fine adjustment by touch, the touch's Shift drag: a knob's or fader's drag is fine while the
/// finger is more than this far left or right of the control's center (panel units; the 303's
/// knobs are 30 wide).
public let FINE_DISTANCE: Float = 48.0

/// How near the screen's edge (points) a touch starts for its button to act at touch-up
/// instead of touch-down.
public let EDGE: Float = 20.0

/// What a touch grabbed at touch-down: a layout control, a step strip or an instrument hit
/// area, by its place in the layout.
public enum Target: Equatable, Sendable {
    case control(Int)
    case strip(Int)
    case select(Int)
}

/// A touch's phase (egui's `TouchPhase`, UIKit's `UITouch.Phase`).
public enum TouchPhase: Sendable {
    case start
    case move
    case end
    case cancel
}

/// One touch on the panel.
struct Grab {
    /// The host's identifier of the finger.
    var id: UInt64
    var target: Target
    /// The latest position, in panel units.
    var pos: Pos2
    /// A knob or fader: the position at the start of the drag and where the finger was.
    var p0 = 0
    var y0: Float
    /// A knob or fader: its position before the touch (put back on cancel).
    var before = 0
    /// A knob or fader: whether its drag is fine now (`FINE_DISTANCE`).
    var fine = false
    /// A repeat or wind button: when it went down and the steps taken.
    var t0: Double
    var taken: UInt32 = 0
    /// A button whose touch started near the screen's edge: it acts when the touch ends, and
    /// not at all when the touch is cancelled.
    var deferred = false
    /// A step strip: the value the drag paints, the last step painted, the machine's steps
    /// before the touch (put back on cancel).
    var new_value: UInt8 = 0
    var last_step = 0
    var steps_before: [[UInt8]]?
}

/// The touches on the panel, in the order they went down.
struct Touches {
    var grabs: [Grab] = []
}

extension Controller {
    /// A touch's event: `id` the finger, `p` its point in panel units, `nearEdge` whether it is
    /// within `EDGE` points of the screen's edge, `time` in seconds. (`touch_input`'s loop)
    public func touch(_ id: UInt64, _ phase: TouchPhase, _ p: Pos2, nearEdge: Bool,
                      time now: Double) {
        time = now
        switch phase {
        case .start:
            // a finger that went down again without its end (a host that lost one) lets go of
            // the old grab first
            release_touch(id, false)
            touch_focus(p)
            if let target = touch_target_at(layout, p, INTERACT_RADIUS / scale) {
                let g = begin_touch(id, target, p, now, nearEdge)
                touches.grabs.append(g)
            }
        case .move:
            if let i = touches.grabs.firstIndex(where: { $0.id == id }) {
                var g = touches.grabs[i]
                g.pos = p
                fine_touch(&g)
                drag_touch(&g)
                touches.grabs[i] = g
            }
        case .end:
            release_touch(id, false)
        case .cancel:
            release_touch(id, true)
        }
        // held repeat and wind buttons step in the same frame, as in Rust
        touch_frame(anyTouches: true)
    }

    /// The touches' frame: grabs left while no finger is down lost their end and are let go;
    /// held repeat and wind buttons keep stepping. (`touch_input` after its loop)
    func touch_frame(anyTouches: Bool) {
        if !anyTouches {
            for id in touches.grabs.map(\.id) {
                release_touch(id, false)
            }
        }
        for i in touches.grabs.indices {
            guard case .control(let n) = touches.grabs[i].target, !touches.grabs[i].deferred
            else { continue }
            let c = layout.controls[n]
            if c.kind == "repeat" || c.kind == "wind" {
                let ms = clamp(((time - touches.grabs[i].t0) * 1000.0).rounded(.towardZero),
                               0, Double(UInt32.max))
                let total = 1 + repeat_extra_steps(UInt32(ms))
                while touches.grabs[i].taken < total {
                    panel.arrow(c.id)
                    touches.grabs[i].taken += 1
                }
            }
        }
        publish_touches()
    }

    /// The controls a finger holds: the model's `touch_held`, and the buttons shown pressed.
    func publish_touches() {
        panel.touch_held = touches.grabs.compactMap { g in
            if case .control(let n) = g.target { return layout.controls[n].id }
            return nil
        }
        touchPressed = touches.grabs.compactMap { g in
            if case .control(let n) = g.target,
               layout.controls[n].kind != "knob" && layout.controls[n].kind != "fader" {
                return n
            }
            return nil
        }
    }

    /// The fingers on the panel.
    public var touchCount: Int { touches.grabs.count }

    /// Whether the knob's or fader's drag of `g` is fine at its new position: while the finger
    /// is more than `FINE_DISTANCE` left or right of the control's center. A drag that turns
    /// fine or coarse goes on from where the control is and where the finger is, so it does not
    /// jump.
    func fine_touch(_ g: inout Grab) {
        guard case .control(let n) = g.target else {
            return
        }
        let c = layout.controls[n]
        let knob = c.kind == "knob"
        if !knob && c.kind != "fader" {
            return
        }
        let fine = abs(g.pos.x - (c.x + c.w / 2.0)) > FINE_DISTANCE
        if fine != g.fine {
            g.fine = fine
            g.p0 = knob ? panel.knob(c.id) : panel.fader(c.id)
            g.y0 = g.pos.y
        }
    }

    /// A touch-down gives the row under it the focus and plays the startup sound on the logo,
    /// as a pointer press does (`focus_click`).
    func touch_focus(_ p: Pos2) {
        if let r = layout.row_at(p) {
            panel.focus = r
        }
        if layout.on_logo(p) {
            link?.startup_sound()
        }
    }

    /// Touch-down on `target` at `p`: what a pointer press there does; a button touched
    /// `near_edge` waits for the touch's end.
    func begin_touch(_ id: UInt64, _ target: Target, _ p: Pos2, _ now: Double,
                     _ near_edge: Bool) -> Grab {
        var g = Grab(id: id, target: target, pos: p, y0: p.y, t0: now)
        switch target {
        case .control(let n):
            let c = layout.controls[n]
            switch c.kind {
            // grabbed where it is: no jump
            case "knob":
                g.p0 = panel.knob(c.id)
                g.before = g.p0
            // off the handle the handle's center jumps to the finger, as for the pointer
            case "fader":
                let f = c.fader()
                let y = p.y - c.y
                g.before = panel.fader(c.id)
                if !fader_on_handle(g.before, y, f) {
                    panel.set_fader(c.id, fader_jump(y, f))
                }
                g.p0 = panel.fader(c.id)
            case let kind where acts_at_press(kind) && near_edge:
                g.deferred = true
            case "switch", "toggle", "radio", "trigger", "grid", "hswitch", "vswitch":
                press_button(&panel, c.kind, c.id, now)
            // repeat and wind step in the frame loop; the rest only shows pressed
            default:
                break
            }
        case .strip(let n):
            let s = layout.strips[n]
            let is808 = s.section == "tr808"
            g.steps_before = is808
                ? panel.steps808.map { $0.map { $0 ? 1 : 0 } }
                : panel.steps909
            if let step = strip_step(s.x, s.cell(), p.x) {
                g.new_value = is808
                    ? (panel.steps808[panel.inst808][step] ? 0 : 1)
                    : panel.step909_new_value(step, Mods())
                g.last_step = step
            }
            drag_touch(&g)
        case .select:
            drag_touch(&g)
        }
        return g
    }

    /// The touch `g` at its new position: the control it grabbed follows it.
    func drag_touch(_ g: inout Grab) {
        switch g.target {
        case .control(let n):
            let c = layout.controls[n]
            switch c.kind {
            case "knob":
                let v = knob_drag(g.p0, g.y0, g.pos.y, c.knob_span(), g.fine)
                panel.set_knob(c.id, v)
            case "fader":
                // fine: 5 times the travel, as for a knob (the desktop's faders have no fine
                // mode; a design decision)
                let y = g.fine ? g.y0 + (g.pos.y - g.y0) / FINE_TRAVEL : g.pos.y
                let v = fader_drag(g.p0, g.y0, y, c.fader())
                panel.set_fader(c.id, v)
            default:
                break
            }
        case .strip(let n):
            let s = layout.strips[n]
            guard let step = strip_step(s.x, s.cell(), g.pos.x) else {
                return
            }
            // every step crossed since the last position
            for k in min(g.last_step, step)...max(g.last_step, step) {
                if s.section == "tr808" {
                    panel.set_step808(k, g.new_value != 0)
                } else {
                    panel.set_step909(k, g.new_value)
                }
            }
            g.last_step = step
        case .select(let n):
            let a = layout.selects[n]
            if let i = layout.select_hit(a.section, g.pos) {
                panel.select_instrument(a.section == "tr808", i)
            }
        }
    }

    /// Lets go of the touch `id`; a cancelled touch first puts back what it changed on a
    /// knob, a fader or a step strip.
    func release_touch(_ id: UInt64, _ cancel: Bool) {
        guard let i = touches.grabs.firstIndex(where: { $0.id == id }) else {
            return
        }
        let g = touches.grabs.remove(at: i)
        if !cancel {
            // a button touched near the edge acts now, once
            if g.deferred, case .control(let n) = g.target {
                let c = layout.controls[n]
                switch c.kind {
                case "repeat", "wind": panel.arrow(c.id)
                default: press_button(&panel, c.kind, c.id, g.t0)
                }
            }
            return
        }
        switch g.target {
        case .control(let n):
            let c = layout.controls[n]
            switch c.kind {
            case "knob": panel.set_knob(c.id, g.before)
            case "fader": panel.set_fader(c.id, g.before)
            default: break
            }
        case .strip(let n):
            if let before = g.steps_before {
                panel.restore_steps(layout.strips[n].section == "tr808", before)
            }
        case .select:
            break
        }
    }
}

/// What a touch (or a pointer press) at `p` (panel units) grabs: egui's hit test, so a finger
/// takes what a mouse press there takes. The areas are tried in the order the pointer path adds
/// them (the controls, the step strips, the instrument areas; the last added is on top): the
/// topmost area that holds `p`, else the closest one within `radius` (panel units), the topmost
/// on a tie.
public func touch_target_at(_ layout: Layout, _ p: Pos2, _ radius: Float) -> Target? {
    var all: [(Target, Ctl)] = []
    for (n, c) in layout.controls.enumerated() where takes_input(c.kind) {
        all.append((.control(n), c))
    }
    for (n, c) in layout.strips.enumerated() {
        all.append((.strip(n), c))
    }
    for (n, c) in layout.selects.enumerated() {
        all.append((.select(n), c))
    }
    var best: (Float, Target)?
    for (t, c) in all {
        // egui's `Rect::distance_sq_to_pos` (its edges count as inside)
        let dx = max(c.x - p.x, p.x - (c.x + c.w), 0.0)
        let dy = max(c.y - p.y, p.y - (c.y + c.h), 0.0)
        let d = dx * dx + dy * dy
        if d <= radius * radius && (best == nil || d <= best!.0) {
            best = (d, t)
        }
    }
    return best?.1
}

/// Whether a control kind acts at touch-down (a press or a first step) rather than by a drag.
func acts_at_press(_ kind: String) -> Bool {
    ["switch", "toggle", "radio", "trigger", "grid", "hswitch", "vswitch", "repeat", "wind"]
        .contains(kind)
}

/// What a press does to the button `id` of `kind`, as the pointer path's first press.
func press_button(_ panel: inout Panel, _ kind: String, _ id: String, _ now: Double) {
    switch kind {
    case "switch", "toggle", "radio", "trigger", "grid":
        panel.press(id, now)
    case "hswitch", "vswitch":
        let v = 1 - panel.switch_position(id)
        panel.set_switch(id, v)
    default:
        break
    }
}

/// Whether a control kind takes a press (the display kinds of `control` do not).
func takes_input(_ kind: String) -> Bool {
    !["area", "steps", "display", "led", "meter", "modview"].contains(kind)
}
