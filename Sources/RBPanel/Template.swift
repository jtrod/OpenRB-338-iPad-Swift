// The template of a new song (crates/orb-ui/src/template.rs, task-288): four sample patterns in
// A1, the lead in the first 303, the bass in the second, and one each in the 808 and the 909.
// Every other pattern stays empty, and knobs and settings stay as a new song has them. The app
// starts on it, as OpenRB-338 does (a design decision).
//
// The patterns are the Rust repo's `assets/patterns/*.json`, copied verbatim below, in the Edit >
// Copy Pattern format. Only what these files use is read here, after `crates/rbs/src/json.rs`
// (`parse_step`, `read_lane` of a string lane); the clipboard (Edit > Copy and Paste Pattern) is
// not in the iPad app, and the bytes are pinned by the Rust test's sha256s (TemplateTests).

import Foundation
import RBEngine

/// The four files, by row: the first 303, the second 303, the 808, the 909. (`FILES`)
public let TEMPLATE_FILES: [String] = [
#"""
{
  "$schema": "https://pingw33n.github.io/OpenRB-338/schema/pattern-v1.json",
  "device": "303",
  "length": 16,
  "shuffle": false,
  "steps": [".", ".", "E^!", ".", "E^~", "G^", ".", "A^!",
            ".", "D^", "E^~", "C'^!", ".", "A", "C^~", "D^!"]
}
"""#,
#"""
{
  "$schema": "https://pingw33n.github.io/OpenRB-338/schema/pattern-v1.json",
  "device": "303",
  "length": 16,
  "shuffle": false,
  "steps": ["Av!", "Av", "A", "Av", ".", "Av~", "C", "Av",
            "Av!", ".", "Gv", "Av", "A!", ".", "Ev~", "Gv"]
}
"""#,
#"""
{
  "$schema": "https://pingw33n.github.io/OpenRB-338/schema/pattern-v1.json",
  "device": "808",
  "length": 16,
  "shuffle": false,
  "lanes": {
    "ac": "...x .... ...x ....",
    "bd": ".... .... .... ....",
    "sd": ".... .... .... ....",
    "lt": ".... .... .... ...x",
    "mt": ".... .... .... .x..",
    "ht": ".... .... ..x. ....",
    "rs": ".x.. .... .x.. ....",
    "cp": ".... .... .... ....",
    "cb": "...x ..x. ...x ..x.",
    "cy": ".... .... .... ....",
    "oh": ".... .... .... ....",
    "ch": ".... .... .... ...."
  }
}
"""#,
#"""
{
  "$schema": "https://pingw33n.github.io/OpenRB-338/schema/pattern-v1.json",
  "device": "909",
  "length": 16,
  "shuffle": false,
  "lanes": {
    "ac": "X... X... X... X...",
    "bd": "X... X... X... X...",
    "sd": ".... ...x .... ...x",
    "lt": ".... .... .... ....",
    "mt": ".... .... .... ....",
    "ht": ".... .... .... ....",
    "rs": ".... .... .... ....",
    "cp": ".... X... .... X...",
    "ch": "Xx.x Xx.x Xx.x Xx.x",
    "oh": "..X. ..X. ..X. ..X.",
    "cc": ".... .... .... ....",
    "rc": ".... .... .... ...."
  }
}
"""#,
]

/// The note names of a 303 step, 0...12. (`NOTES`)
let NOTES: [String] = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B", "C'"]
/// The 808 lanes in the pattern's byte order. (`LANES_808`)
let LANES_808 = ["ac", "bd", "sd", "lt", "mt", "ht", "rs", "cp", "cb", "cy", "oh", "ch"]
/// The 909 lanes in the pattern's byte order. (`LANES_909`)
let LANES_909 = ["ac", "bd", "sd", "lt", "mt", "ht", "rs", "cp", "ch", "oh", "cc", "rc"]
/// The 808 lane characters for the bytes 0 and 1. (`ON_808`)
let ON_808: [Character] = [".", "x"]
/// The 909 drum lane characters for the bytes 0...5. (`LEVELS_909`)
let LEVELS_909: [Character] = [".", "x", "X", "f", "F", "g"]
/// The 909 AC lane characters for the bytes 0...2. (`AC_909`)
let AC_909: [Character] = [".", "x", "X"]

/// The six bytes of a 303 step token: note, slide, accent, up, down, rest. (`parse_step`)
func parse_step(_ t: String) -> [UInt8]? {
    var body = Substring(t)
    var rest: UInt8 = 0
    if body.hasPrefix(".") {
        rest = 1
        body = body.dropFirst()
    }
    var s: [UInt8] = [0, 0, 0, 0, 0, rest]
    if body.isEmpty {
        return rest == 1 ? s : nil
    }
    let n = body.firstIndex(where: { "^v!~".contains($0) }) ?? body.endIndex
    guard let note = NOTES.firstIndex(of: String(body[..<n])) else { return nil }
    s[0] = UInt8(note)
    for c in body[n...] {
        let f: Int
        switch c {
        case "^": f = 3
        case "v": f = 4
        case "!": f = 2
        case "~": f = 1
        default: return nil
        }
        if s[f] == 1 { return nil }
        s[f] = 1
    }
    return s
}

/// A drum lane's 16 bytes from its string. (`read_lane`, a string lane)
func read_lane(_ text: String, _ alphabet: [Character]) -> [UInt8]? {
    var out: [UInt8] = []
    for c in text where c != " " {
        guard let b = alphabet.firstIndex(of: c) else { return nil }
        out.append(UInt8(b))
    }
    return out.count == 16 ? out : nil
}

/// The pattern bytes of a template file of row `row`: 98 for a 303, 194 for a drum machine
/// (`bytes_of` of `pattern_json::parse`).
func template_bytes(_ text: String, _ row: Int) -> [UInt8]? {
    guard let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
          let device = o["device"] as? String, device == ["303", "303", "808", "909"][row],
          let length = o["length"] as? Int, let shuffle = o["shuffle"] as? Bool
    else { return nil }
    var b: [UInt8] = [shuffle ? 1 : 0, UInt8(length)]
    if row < 2 {
        guard let steps = o["steps"] as? [String], steps.count == 16 else { return nil }
        for t in steps {
            guard let s = parse_step(t) else { return nil }
            b += s
        }
    } else {
        guard let lanes = o["lanes"] as? [String: String] else { return nil }
        var steps = [[UInt8]](repeating: [UInt8](repeating: 0, count: 12), count: 16)
        let names = row == 2 ? LANES_808 : LANES_909
        for (i, name) in names.enumerated() {
            guard let lane = lanes[name] else { continue }
            let alphabet = row == 2 ? ON_808 : (i == 0 ? AC_909 : LEVELS_909)
            guard let bytes = read_lane(lane, alphabet) else { return nil }
            for (s, x) in bytes.enumerated() { steps[s][i] = x }
        }
        b += steps.flatMap { $0 }
    }
    return b
}

/// The bytes of A1 of each row, as the engine holds a pattern. (`a1`)
public func template_a1() -> [[UInt8]] {
    (0..<4).map { r in
        guard let b = template_bytes(TEMPLATE_FILES[r], r) else {
            preconditionFailure("the template's row \(r) parses")
        }
        return b
    }
}

/// Puts the template into A1 of each row of `e`, an engine of a new empty song. (`apply`)
public func template_apply(_ e: Engine) {
    for (d, bytes) in zip(ROW_DEVICES, template_a1()) {
        e.pattern(d, 0, bytes)
    }
}
