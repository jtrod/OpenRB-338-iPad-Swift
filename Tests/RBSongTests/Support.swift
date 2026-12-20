// Test support: the corpus, the fixtures and the model as JSON. `toJSON` follows the Rust
// repo's crates/rbs/tests/corpus.rs (`to_json`), the shape of `tools/rbs.py json` in which the
// fixtures were exported (Fixtures/README.md); `items`, `assemble` and `withMixerTrack` follow
// the tests module of crates/rbs/src/lib.rs.

import Foundation
@testable import RBSong

/// The repository root, found from this file's path so the tests need nothing outside it.
let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

let songsDir = repoRoot.appendingPathComponent("Corpus/songs")
let fixturesDir = repoRoot.appendingPathComponent("Fixtures/song-models")

/// Every corpus song, as its path relative to `Corpus/songs` without `.rbs`, sorted.
let corpusSongs: [String] = {
    let fm = FileManager.default
    var out: [String] = []
    let base = songsDir.standardizedFileURL.path + "/"
    if let e = fm.enumerator(at: songsDir, includingPropertiesForKeys: nil) {
        for case let url as URL in e where url.pathExtension == "rbs" {
            let p = url.standardizedFileURL.path
            out.append(String(p.dropFirst(base.count).dropLast(4)))
        }
    }
    return out.sorted()
}()

func songBytes(_ name: String) throws -> [UInt8] {
    [UInt8](try Data(contentsOf: songsDir.appendingPathComponent(name + ".rbs")))
}

func fixture(_ name: String) throws -> NSDictionary {
    let data = try Data(contentsOf: fixturesDir.appendingPathComponent(name + ".json"))
    return try JSONSerialization.jsonObject(with: data) as! NSDictionary
}

let silentName = "shipped/Silent Default Song"

func silent() throws -> [UInt8] {
    try songBytes(silentName)
}

// ---------------------------------------------------------------- the model as JSON

func params(_ names: [String], _ values: [UInt8]) -> [String: Any] {
    var d: [String: Any] = [:]
    for (n, v) in zip(names, values) {
        d[n] = Int(v)
    }
    return d
}

func pattern303JSON(_ p: Pattern303) -> [String: Any] {
    [
        "shuffle": Int(p.shuffle), "length": Int(p.length),
        "steps": p.steps.map { st -> [String: Any] in
            [
                "note": Int(st.note), "slide": Int(st.slide), "accent": Int(st.accent),
                "up": Int(st.up), "down": Int(st.down), "rest": Int(st.rest),
                "flags_hi": Int(st.flagsHi),
            ]
        },
    ]
}

func drumsJSON(_ d: Drums, _ names: [String]) -> [String: Any] {
    [
        "params": params(names, d.params),
        "patterns": d.patterns.map { p -> [String: Any] in
            [
                "shuffle": Int(p.shuffle), "length": Int(p.length),
                "steps": p.steps.map { $0.map { Int($0) } },
            ]
        },
    ]
}

func plainJSON(_ p: Params, _ names: [String]) -> [String: Any] {
    ["values": params(names, p.values)]
}

/// The device part of the model: the mixer and the effects, the 303s, the 808, the 909.
func devicesJSON(_ s: Song) -> [String: Any] {
    [
        "mixer": [
            "master": Int(s.mixer.master), "comp_id": Int(s.mixer.compId),
            "pcf_id": Int(s.mixer.pcfId),
            "channels": s.mixer.channels.map { c -> [String: Any] in
                [
                    "enabled": Int(c.enabled), "level": Int(c.level), "pan": Int(c.pan),
                    "delay_send": Int(c.delaySend), "dist": Int(c.dist),
                ]
            },
        ] as [String: Any],
        "delay": plainJSON(s.delay, delayParams),
        "pcf": plainJSON(s.pcf, pcfParams),
        "dist": plainJSON(s.dist, distParams),
        "comp": plainJSON(s.comp, compParams),
        "tb303": s.tb303.map { t -> [String: Any] in
            ["params": params(tb303Params, t.params), "patterns": t.patterns.map(pattern303JSON)]
        },
        "tr808": drumsJSON(s.tr808, tr808Params),
        "tr909": drumsJSON(s.tr909, tr909Params),
    ]
}

/// HEAD, GLOB and USRI.
func headerJSON(_ s: Song) -> [String: Any] {
    [
        "version": s.head.version,
        "head": ["copyright": s.head.copyright],
        "glob": [
            "song_mode": Int(s.glob.songMode), "loop": Int(s.glob.loopOn),
            "tempo": Int(s.glob.tempo), "loop_start": Int(s.glob.loopStart),
            "loop_end": Int(s.glob.loopEnd), "shuffle": Int(s.glob.shuffle),
            "mod_name": s.glob.modName, "mod_ftp": s.glob.modFtp, "mod_www": s.glob.modWww,
            "vintage": Int(s.glob.vintage),
        ] as [String: Any],
        "usri": [
            "window_title": s.usri.windowTitle, "text": s.usri.text,
            "web_page": s.usri.webPage, "show_on_open": Int(s.usri.showOnOpen),
        ] as [String: Any],
    ]
}

func tracksJSON(_ s: Song) -> [String: Any] {
    var tracks: [String: Any] = [:]
    for (i, n) in trackNames.enumerated() {
        tracks[n] = s.tracks[i].events.map { e -> [String: Any] in
            let ctrl: Any = controllerName(track: i, id: e.ctrl) ?? Int(e.ctrl)
            return ["pos": Int(e.pos), "ctrl": ctrl, "value": Int(e.value)]
        }
    }
    return ["tracks": tracks]
}

/// The whole model, as `tools/rbs.py json` gives it. (corpus.rs `to_json`)
func toJSON(_ s: Song) -> [String: Any] {
    headerJSON(s).merging(devicesJSON(s)) { a, _ in a }.merging(tracksJSON(s)) { a, _ in a }
}

/// The fixture's entries for the keys of `part`.
func subset(_ d: NSDictionary, keysOf part: [String: Any]) -> NSDictionary {
    let out = NSMutableDictionary()
    for k in part.keys {
        out[k] = d[k]
    }
    return out
}

/// The path of the first difference between two JSON values, or nil if they are equal.
func firstDifference(_ a: Any?, _ b: Any?, _ path: String = "") -> String? {
    switch (a, b) {
    case (let x as NSDictionary, let y as NSDictionary):
        let keys = Set(x.allKeys.map { "\($0)" }).union(y.allKeys.map { "\($0)" }).sorted()
        for k in keys {
            if let d = firstDifference(x[k], y[k], path + "." + k) { return d }
        }
        return nil
    case (let x as NSArray, let y as NSArray):
        if x.count != y.count { return "\(path): \(x.count) items vs \(y.count)" }
        for i in 0..<x.count {
            if let d = firstDifference(x[i], y[i], path + "[\(i)]") { return d }
        }
        return nil
    case (let x as NSObject, let y as NSObject):
        return x.isEqual(y) ? nil : "\(path): \(x) vs \(y)"
    default:
        return a == nil && b == nil ? nil : "\(path): \(String(describing: a)) vs \(String(describing: b))"
    }
}

// --------------------------------------------------------- building odd files

/// The RB40 items of a song as (tag, whole chunk bytes). (lib.rs tests `items`)
func items(_ data: [UInt8]) throws -> [([UInt8], [UInt8])] {
    let top = try readChunks(data, 0, data.count, "file")
    let (s, n) = (top[0].start, top[0].body.count)
    return try readChunks(data, s + 4, s + n, "RB40").map { ($0.tag, chunk($0.tag, $0.body)) }
}

/// lib.rs tests `assemble`
func assemble(_ items: [[UInt8]]) -> [UInt8] {
    cat(tag("RB40"), items)
}

/// Replaces the body of the TRAK at `index` (the mixer track by default) in a song file.
/// (lib.rs tests `with_mixer_track`)
func withTrack(_ data: [UInt8], _ body: [UInt8], index: Int = 0) throws -> [UInt8] {
    var it = try items(data)
    let i = it.firstIndex { Array($0.1[8..<12]) == tag("TRKL") }!
    let top = try readChunks(it[i].1, 0, it[i].1.count, "t")
    let traks = try readChunks(top[0].body, 4, top[0].body.count, "TRKL")
    var ch = traks.map { chunk(tag("TRAK"), $0.body) }
    ch[index] = chunk(tag("TRAK"), body)
    it[i].1 = cat(tag("TRKL"), ch)
    return assemble(it.map { $0.1 })
}
