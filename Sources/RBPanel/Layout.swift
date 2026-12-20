// follows crates/orb-ui/src/skin/table.rs (a layout table's rows),
// the `Layout` of crates/orb-ui/src/skin/mod.rs (what the table gives the controller) and
// crates/orb-ui/src/layout.rs (the modern skin's table, `assets/ui/layout.tsv`, bundled as this
// library's resource).
//
// One skin here: the modern one. The skin layer's trait (`Skin`), the classic skin and its
// bitmaps are not ported; the modern skin's drawing is DrawList.swift.

import Foundation

// MARK: - skin/table.rs

/// The kinds of rows that are not controls: the skin's size, its art layers and the areas the
/// controller tests that are not one control's (docs/ui_spec.md section 22). `pick` is the
/// classic skin's picture of a group of controls.
public let GEOMETRY_KINDS: [String] = [
    "panel", "bg", "logo", "focus", "row", "fg", "strip", "select", "mark", "pick",
]

/// Whether a row of `kind` is a control (has an id the panel model knows, a state and maybe
/// input) rather than a piece of the skin's geometry.
public func is_control(_ kind: String) -> Bool {
    !GEOMETRY_KINDS.contains(kind)
}

/// The error of a malformed table or parameter list.
public struct TableError: Error, Equatable, CustomStringConvertible {
    public let description: String
}

/// A row's parameters: `key=value` pairs in the table's order.
public struct Params: Equatable, Sendable {
    public var pairs: [(String, String)] = []

    public init() {}

    public static func == (a: Params, b: Params) -> Bool {
        a.pairs.elementsEqual(b.pairs) { $0.0 == $1.0 && $0.1 == $1.1 }
    }

    /// Parses `key=value key=value`; a word without `=` is an error.
    public static func parse(_ s: String) throws(TableError) -> Params {
        var p = Params()
        for kv in s.split(whereSeparator: { $0.isWhitespace }) {
            guard let eq = kv.firstIndex(of: "=") else {
                throw TableError(description: "parameter \"\(kv)\" is not key=value")
            }
            p.pairs.append((String(kv[..<eq]), String(kv[kv.index(after: eq)...])))
        }
        return p
    }

    public func get(_ key: String) -> String? {
        pairs.first { $0.0 == key }?.1
    }

    /// A number parameter; nil when absent or not a number.
    public func num(_ key: String) -> Float? {
        get(key).flatMap { Float($0) }
    }

    /// A list of numbers separated by commas; nil when absent or malformed.
    public func nums(_ key: String) -> [Float]? {
        guard let v = get(key) else { return nil }
        var out: [Float] = []
        for s in v.split(separator: ",", omittingEmptySubsequences: false) {
            guard let f = Float(s) else { return nil }
            out.append(f)
        }
        return out
    }
}

/// One row of a layout table: a control (its id is shared by every skin, so the model and the
/// status line are too) or a piece of the skin's geometry (`GEOMETRY_KINDS`).
public struct Ctl: Equatable, Sendable {
    public var id: String = ""
    public var section: String = ""
    public var kind: String = ""
    public var part: String = ""
    public var x: Float = 0
    public var y: Float = 0
    public var w: Float = 0
    public var h: Float = 0
    public var params = Params()

    public init() {}

    /// The part's name without its state: `btn_play_lit` -> `btn_play_`. Not for knobs,
    /// faders and displays, whose parts are composed.
    public func family() -> String {
        guard let i = part.lastIndex(of: "_") else { return part }
        return String(part[...i])
    }

    /// The control's name within its section (`tb303_1.cutoff` -> `cutoff`).
    public func name() -> String {
        guard let i = id.firstIndex(of: ".") else { return id }
        return String(id[id.index(after: i)...])
    }

    public func param(_ key: String) -> String? {
        params.get(key)
    }

    /// Whether a point (panel units) is inside the rectangle, the right and bottom edges out.
    public func contains(_ p: Pos2) -> Bool {
        inRange(p.x, x, x + w) && inRange(p.y, y, y + h)
    }

    /// A knob's vertical drag for its full range, in panel units (`span`).
    public func knob_span() -> Float {
        params.num("span") ?? DEFAULT_KNOB_SPAN
    }

    /// A fader's geometry: its track is the rectangle's height, its handle `handle` high.
    public func fader() -> Fader {
        Fader(
            track: asI32(h.rounded()),
            handle: params.num("handle").map { asI32($0.rounded()) } ?? 11
        )
    }

    /// A step strip's cell width: the width over `cells` (16).
    public func cell() -> Float {
        w / max(params.num("cells") ?? 16.0, 1.0)
    }

    /// An instrument hit area's cells: `cells=x0:w:first,...` (panel units).
    public func segments() -> [Segment] {
        (param("cells") ?? "").split(separator: ",", omittingEmptySubsequences: false)
            .compactMap { s -> Segment? in
                let f = s.split(separator: ":", omittingEmptySubsequences: false)
                guard f.count >= 3, let x0 = Float(f[0]), let w = Float(f[1]),
                      let first = Int(f[2]) else { return nil }
                return Segment(x0: x0, w: w, first: first)
            }
    }

    /// The row index (0..=3) of a focus bar or a row's click area (`row`).
    public func row() -> Int? {
        params.num("row").map { asUsize($0) }
    }

    /// The instrument hit area of a `select` row.
    public func select_area() -> SelectArea {
        SelectArea(
            x: x, y: y, w: w, h: h,
            segments: segments(),
            count: params.num("count").map { asI32($0) } ?? 12,
            open_left: param("open") == "1"
        )
    }
}

/// The drag span of a knob without a `span` parameter (the original's, outside the
/// instruments).
public let DEFAULT_KNOB_SPAN: Float = 64.0

/// Parses a layout table.
public func parse(_ text: String) throws(TableError) -> [Ctl] {
    var rows: [Ctl] = []
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    for (i, line) in lines.enumerated().dropFirst() {
        if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        if f.count < 8 {
            throw TableError(description: "line \(i + 1): \(f.count) fields, not 8 or 9")
        }
        func n(_ k: Int) throws(TableError) -> Float {
            guard let v = Float(f[k]) else {
                throw TableError(description: "line \(i + 1): \"\(f[k])\" is not a number")
            }
            return v
        }
        var c = Ctl()
        c.id = f[0]
        c.section = f[1]
        c.kind = f[2]
        c.part = f[3]
        c.x = try n(4)
        c.y = try n(5)
        c.w = try n(6)
        c.h = try n(7)
        do {
            c.params = try Params.parse(f.count > 8 ? f[8] : "")
        } catch {
            throw TableError(description: "line \(i + 1): \(error)")
        }
        rows.append(c)
    }
    return rows
}

// MARK: - skin/mod.rs: Layout

/// What the skin gives the controller: everything in panel units.
public struct Layout: Sendable {
    /// The panel's size (624:510).
    public var size = Vec2(0, 0)
    /// The controls, in the order they take input and are drawn.
    public var controls: [Ctl] = []
    /// The drum machines' step strips (`strip`; the section names the machine).
    public var strips: [Ctl] = []
    /// The drum machines' instrument hit areas (`select`), in the order they are tested.
    public var selects: [Ctl] = []
    /// The rows' focus click areas (`row`).
    public var rows: [Ctl] = []
    /// The logo's click area (`logo`): it plays the mod's startup sound.
    public var logo: Ctl?

    public init() {}

    /// The layout of a table's rows: the `panel` row's size (required), the controls and the
    /// controller's areas.
    public static func from_rows(_ rows: [Ctl]) throws(TableError) -> Layout {
        guard let panel = rows.first(where: { $0.kind == "panel" }) else {
            throw TableError(description: "the table has no panel row (the skin's size)")
        }
        let of = { (kind: String) in rows.filter { $0.kind == kind } }
        var l = Layout()
        l.size = Vec2(panel.w, panel.h)
        l.controls = rows.filter { is_control($0.kind) }
        l.strips = of("strip")
        l.selects = of("select")
        l.rows = of("row")
        l.logo = rows.first { $0.kind == "logo" }
        return l
    }

    /// The row (0..=3) whose focus area holds `p`.
    public func row_at(_ p: Pos2) -> Int? {
        rows.first { $0.contains(p) }?.row()
    }

    /// Whether `p` is on the logo.
    public func on_logo(_ p: Pos2) -> Bool {
        logo?.contains(p) ?? false
    }

    /// The instrument of the drum machine `section` (`tr808`, `tr909`) under `p`.
    public func select_hit(_ section: String, _ p: Pos2) -> Int? {
        let areas = selects.filter { $0.section == section }.map { $0.select_area() }
        return RBPanel.select_hit(areas, p.x, p.y)
    }

    /// The first control `id`.
    public func control(_ id: String) -> Ctl? {
        controls.first { $0.id == id }
    }
}

// MARK: - layout.rs

/// The original panel's size: the modern skin's units.
public let PANEL_W: Float = 624.0
public let PANEL_H: Float = 510.0

/// The modern skin's layout table (`assets/ui/layout.tsv`, this library's resource).
public let LAYOUT_TSV: String = {
    let url = Bundle.module.url(forResource: "layout", withExtension: "tsv")!
    return try! String(contentsOf: url, encoding: .utf8)
}()

/// The modern skin's rows, parsed once.
public let LAYOUT_ROWS: [Ctl] = {
    do {
        return try parse(LAYOUT_TSV)
    } catch {
        fatalError("layout.tsv parses: \(error)")
    }
}()

/// The modern skin's layout (`skin::svg::modern().layout()`).
public let MODERN_LAYOUT: Layout = {
    do {
        return try Layout.from_rows(LAYOUT_ROWS)
    } catch {
        fatalError("layout.tsv has a panel row: \(error)")
    }
}()

/// The modern skin's controls (the table's rows that are controls, in its order): the ids the
/// panel model knows.
public func controls() -> [Ctl] {
    LAYOUT_ROWS.filter { is_control($0.kind) }
}

/// The origins of the drum machine sections in the modern skin (panel units), for the tests'
/// pointer math (the table's `tr808.bg` and `tr909.bg`).
public let TR808_ORIGIN: (Float, Float) = (90.0, 280.0)
public let TR909_ORIGIN: (Float, Float) = (90.0, 395.0)
