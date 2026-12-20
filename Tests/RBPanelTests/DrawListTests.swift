// skin/svg.rs's test, under its name, and the draw
// list's own: every part it can name is in the app's asset catalog, and the catalog holds the
// parts the list draws plus the ones named below that the app does not draw.

import Testing
@testable import RBPanel

/// The catalog's parts that the draw list never names, and why.
private let notDrawn: Set<String> = {
    var s: Set<String> = [
        // the whole panel, the reference render (ArtTests)
        "panel",
        // the desktop app's icon and About box, and the desk behind the panel (drawn by the
        // app around the panel, not in the list)
        "app_icon", "about_plate", "desk_tile",
        // the plugin's transport background and logo
        "bg_transport_plugin", "plugin_logo_vst3",
        // the wordmark's startup animation (`logo_anim`), not ported: the logo is drawn whole
        "logo_open", "logo_rb338", "logo_sub",
        "logo_line_0", "logo_line_1", "logo_line_2", "logo_line_3",
        // the plugin's mode LED and labels (embed.rs), and the MIDI LED (no MIDI here)
        "led_mode_on", "led_transport_on",
        "mode_label_0_off", "mode_label_0_on", "mode_label_1_off", "mode_label_1_on",
        "mode_label_2_off", "mode_label_2_on",
        // the 909's voices lit in the plugin's note mode
        "led909_lit", "led909ac_lit",
    ]
    // the 808's voices lit in the plugin's note mode (`Lit`, always empty in the app)
    for n in ["AC", "BD", "SD", "LT", "MT", "HT", "RS", "CP", "CB", "CY", "OH", "CH",
              "LC", "MC", "HC", "CL", "MA"] {
        s.insert("lit808_\(n)")
        s.insert("litsel808_\(n)")
    }
    return s
}()

/// Panel states that between them show every state of every control.
private func states() -> [(Panel, [Bool])] {
    let n = MODERN_LAYOUT.controls.count
    var out: [(Panel, [Bool])] = []
    var bases = [Panel(), Panel.demo()]
    for pressed in [false, true] {
        for var p in bases {
            out.append((p, [Bool](repeating: pressed, count: n)))
            p.transport.playing.toggle()
            p.transport.recording.toggle()
            p.transport.song_mode.toggle()
            p.transport.looping.toggle()
            out.append((p, [Bool](repeating: pressed, count: n)))
        }
    }
    // every focus, instrument, switch, meter byte, gain byte, step value, bank and pattern
    var p = Panel()
    for v in 0...255 {
        p.focus = v % 4
        p.inst808 = v % 12
        p.inst909 = (v / 12) % 12
        for c in MODERN_LAYOUT.controls {
            switch c.kind {
            case "switch", "hswitch", "vswitch":
                p.adopt(c.id, (v / 12) % 2)
            case "meter":
                p.meters[c.id] = UInt8(v)
            case "toggle", "radio":
                p.adopt(c.id, v % 2)
            default:
                break
            }
        }
        p.gr_byte = UInt8(v)
        p.transport.tempo = (20 + v) * 1000
        if v % 3 == 0 {
            p.press("tr909.flam_button", 0.0)
        }
        p.steps909[p.inst909] = [UInt8](repeating: UInt8(v % 5), count: 16)
        p.steps808[p.inst808] = [Bool](repeating: v % 2 == 1, count: 16)
        p.playing_step808 = v % 17 == 16 ? nil : v % 17
        p.playing_step909 = p.playing_step808
        for r in 0..<4 {
            p.rows[r].bank = UInt8(v % 4)
            p.rows[r].pattern = UInt8(v % 32)
            p.rows[r].enabled = v % 2 == 0
        }
        p.pcf_id = UInt8(v % 6)
        p.comp_id = UInt8(v % 7)
        p.synth[v % 2].pitch_mode = v % 3 == 0
        p.synth[v % 2].patterns[0][0].note = UInt8(v % 13)
        p.synth[v % 2].patterns[0][0].rest = v % 2 == 0
        out.append((p, [Bool](repeating: v % 2 == 0, count: n)))
        p.events.removeAll()
    }
    bases.removeAll()
    return out
}

/// The part names of the items of every state.
private func namesOfAllStates() -> Set<String> {
    var names: Set<String> = []
    for (p, pressed) in states() {
        for item in DrawList.modern.items(DrawFrame(panel: p, pressed: pressed, now: 0.0)) {
            if case .part(let name, _, _) = item.content {
                names.insert(name)
            }
        }
    }
    return names
}

@Suite struct DrawListTests {
    /// Every part the modern table names is in the set (skin/svg.rs).
    @Test func the_modern_table_names_only_parts_of_its_set() throws {
        let skin = DrawList.modern
        let rows = try parse(LAYOUT_TSV)
        let has = { (n: String) in n == "-" || skin.parts.part(n) != nil }
        for r in rows {
            switch r.kind {
            case "panel", "row", "strip", "select", "display":
                break
            case "knob":
                #expect(has("\(r.part)_body"), "\(r.id)")
                #expect(has("\(r.part)_pointer"), "\(r.id)")
            default:
                #expect(has(r.part), "\(r.id): \(r.part)")
            }
            for key in ["on", "off", "lit", "litsel", "plugin", "glass"] {
                if let p = r.param(key) {
                    #expect(has(p), "\(r.id) \(key)=\(p)")
                }
            }
        }
        #expect(hex_color("e8e2c2") == 0xE8E2C2)
        #expect(hex_color("e8e2c") == nil)
    }

    /// Every part name the list makes, over every control's states, is in the catalog; and the
    /// catalog is those parts and the ones the app does not draw.
    @Test func theCatalogIsWhatTheListDraws() {
        // an over-part is drawn with its part
        let catalog = Set(Fixtures.catalogNames())
            .subtracting(Speckle.split.map(Speckle.over_name))
        let drawn = namesOfAllStates()
        #expect(drawn.subtracting(catalog).sorted() == [])
        #expect(catalog.subtracting(drawn).subtracting(notDrawn).sorted() == [])
        #expect(notDrawn.subtracting(catalog).sorted() == [])
        #expect(drawn.intersection(notDrawn).sorted() == [])
    }

    /// The items of a frame: unique keys, in layer order, the background first.
    @Test func theItemsAreKeyedAndLayered() {
        let items = DrawList.modern.items(DrawFrame(
            panel: Panel.demo(), pressed: [Bool](repeating: false, count: 350), now: 0.0))
        #expect(Set(items.map(\.key)).count == items.count)
        #expect(zip(items, items.dropFirst()).allSatisfy { $0.layer <= $1.layer })
        #expect(items.first?.key == "wood_left.bg")
        // the backgrounds: their rectangles are the rows' (no bleed)
        let transport = items.first { $0.key == "transport.bg" }!
        #expect(transport.rect == PanelRect(16, 0, 592, 50))
    }

    /// A knob is its body and its pointer, turned by the knob's angle about the center.
    @Test func aKnobTurnsItsPointer() {
        var p = Panel()
        p.set_knob("tb303_1.cutoff", 1000)
        let items = DrawList.modern.items(DrawFrame(panel: p, pressed: [], now: 0.0))
        let body = items.first { $0.key == "tb303_1.cutoff" }!
        let pointer = items.first { $0.key == "tb303_1.cutoff#pointer" }!
        guard case .part(let b, 0, _) = body.content,
              case .part(let n, let angle, let pivot) = pointer.content else {
            Issue.record("not parts")
            return
        }
        #expect(b == "knob_303_body" && n == "knob_303_pointer")
        #expect(abs(angle - 135 * Float.pi / 180) < 1e-6)
        #expect(pivot == Vec2(0.5, 0.5))
    }

    /// A fader's handle sits at its position; a display draws its digits right-aligned.
    @Test func aFaderAndADisplay() {
        var p = Panel()
        p.set_fader("mixer1.level", FADER_MAX)
        let items = DrawList.modern.items(DrawFrame(panel: p, pressed: [], now: 0.0))
        let c = MODERN_LAYOUT.control("mixer1.level")!
        let handle = items.first { $0.key == "mixer1.level#handle" }!
        let part = PartSet.embedded.part("fader_handle")!
        #expect(abs(handle.rect.y + part.bleed - c.y) < 1e-4)
        let digits = items.filter { $0.key.hasPrefix("transport.tempo#digit") }.map { item in
            if case .part(let name, _, _) = item.content { return name }
            return ""
        }
        #expect(digits == ["seg_1", "seg_4", "seg_0"])
    }

    /// The 808's mod window: the splash, its glass, and the kit's name.
    @Test func theModWindow() {
        let items = DrawList.modern.items(DrawFrame(panel: Panel(), pressed: [], now: 0.0))
        let mv = MODERN_LAYOUT.controls.first { $0.kind == "modview" }!
        let splash = items.first { $0.key == "\(mv.id)#splash" }!
        #expect(splash.content == .splash)
        #expect(items.contains { $0.key == "\(mv.id)#glass" })
        let name = items.first { $0.key == "\(mv.id)#name" }!
        #expect(name.content == .modName(size: 6.6, ink: 0xE8E2C2))
    }
}
