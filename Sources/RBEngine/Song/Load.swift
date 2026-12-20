// Song load: from an RBS model (RBSong) to the engine's `Song`, as traced in
// Docs/song_load.md. Follows the RBS half of crates/orb-engine/src/load.rs: `convert` and `load`
// with their helpers. The ReBirth 1.x import (load/rb1x.rs, `load_1x`, `convert_1x`) is in
// RB1x.swift beside this file. Not ported: the message stream (`load_messages`,
// `Loaded::messages`, `song_msg`, `TrackBatch::payload`), which the export does not use.

import RBSong

/// A song the exe would refuse, or a model that no file can produce. (load.rs `LoadError`)
public enum LoadError: Error, Equatable, Sendable, CustomStringConvertible {
    /// HEAD major version other than 4 (the exe throws `XBadFormat`, 0x434F4E).
    case version(major: UInt8, minor: UInt8, revision: UInt8)
    /// A model edited into a shape a file cannot have (wrong pattern or parameter count).
    case model(String)
    /// A ReBirth 1.x song that the exe refuses, or one whose import has no defined result
    /// (Docs/song_load.md section 12; OB-15, OB-16).
    case rb1x(String)

    public var description: String {
        switch self {
        case .version(let major, let minor, let revision):
            "unsupported file version \(major).\(minor).\(revision)"
        case .model(let m): "malformed song model: \(m)"
        case .rb1x(let m): "ReBirth 1.x song: \(m)"
        }
    }
}

/// The file version as the exe compares it (CVersion, `sub_47D768`): the key
/// `major << 16 | minor << 8 | revision` (`sub_47D9ED`, HEAD bytes 5..7). (load.rs `Version`)
struct Version {
    var major: UInt8
    var minor: UInt8
    var revision: UInt8

    static func of(_ song: RBSong.Song) -> Version {
        Version(major: song.head.major, minor: song.head.minor, revision: song.head.revision)
    }

    var key: UInt32 {
        UInt32(major) << 16 | UInt32(minor) << 8 | UInt32(revision)
    }

    /// `sub_47DA82` against 0x4DB938: exactly 4.0.0.
    var is4_0: Bool { key == 0x04_00_00 }

    /// `sub_47DA82` against 0x4DB928: exactly 4.1.0.
    var is4_1: Bool { key == 0x04_01_00 }

    /// `sub_47DAB5` against 0x4DB918: key >= 4.2.0 and major <= 4.
    var atLeast4_2: Bool { key >= 0x04_02_00 && major <= 4 }
}

/// How a TRAK chunk is read (Docs/song_load.md section 2, version table). (load.rs `TrackReader`)
public enum TrackReader: Equatable, Sendable {
    /// `sub_436B6F`.
    case plain
    /// `sub_436F5A`, the 808 track before 4.2: controllers 10, 13, 16 get `v/2 + 32`.
    case old808
    /// `sub_437380`, the mixer track of a 4.0 file: the old controller numbering.
    case mixer40
}

/// One msg-37 packet: `[track, u32 first, u32 last]`, then the events; `first` and `last`
/// count the track's accepted events before and after it. (load.rs `TrackBatch`)
public struct TrackBatch: Equatable, Sendable {
    public var track: UInt8
    public var first: UInt32
    public var last: UInt32
    public var events: [TrackEvent]
}

/// File events per msg-37 batch (`sub_467E70(1284, left)` in `sub_436B6F`). (`BATCH_EVENTS`)
public let batchEvents = 1284

/// The value range of controller `ctrl` on track `track`, or nil when the controller is not
/// enabled for the track (`sub_42FCE5`, `sub_42FD00`; Docs/song_load.md section 5).
/// (load.rs `control_range`)
public func controlRange(_ track: UInt8, _ ctrl: UInt8) -> (UInt8, UInt8)? {
    let full: (UInt8, UInt8)? = (0, 127)
    switch (track, ctrl) {
    case (0, 1): return (0, 5)
    case (0, 2): return (0, 4)
    case (0, 6...27):
        switch (ctrl - 6) % 6 {
        case 0...2: return full
        case 3: return (0, 1)
        default: return nil
        }
    case (1...2, 0), (1...2, 8): return (0, 1)
    case (1...2, 1): return (0, 31)
    case (1...2, 2...7): return full
    case (3...4, 0): return (0, 1)
    case (3...4, 1): return (0, 31)
    case (3, 2...28), (4, 2...29): return full
    case (5, 0), (5, 2): return (0, 1)
    case (5, 1): return (1, 32)
    case (5, 3...4): return full
    case (6, 0), (8, 0): return (0, 1)
    case (6, 1...2), (8, 1...2): return full
    case (7, 0), (7, 6): return (0, 1)
    case (7, 1...5): return full
    default: return nil
    }
}

/// The 808 tom tuning of files before 4.2 (`sub_432E1B`): `v/2 + 32`. (load.rs `old_tom_tune`)
public func oldTomTune(_ v: UInt8) -> UInt8 {
    v / 2 + 32
}

/// The tick check of `sub_42FD60`. (load.rs `tick_valid`)
func tickValid(_ tick: UInt32) -> Bool {
    tick < maxTick && tick % ticksPerPos == 0
}

/// The state of `sub_437380`'s flag conversion: the tick of the last compressor and PCF event
/// (`var_18`, `var_14`), compared signed. (load.rs `Mixer40`)
struct Mixer40 {
    var compLast: Int32 = 0
    var pcfLast: Int32 = 0

    /// Maps an old (4.0) mixer controller to the current numbering; `false` drops the event
    /// (`sub_437380`, switch at 0x43764E).
    mutating func convert(_ tick: UInt32, _ ctrl: UInt8, _ value: UInt8) -> (UInt8, UInt8, Bool) {
        let tick = Int32(bitPattern: tick)  // `as i32`
        func flag(_ last: inout Int32, _ newCtrl: UInt8, _ id: UInt8) -> (UInt8, UInt8, Bool) {
            if value != 0 {
                last = tick
                return (newCtrl, id, true)
            } else if tick > last {
                last = tick
                return (newCtrl, 0, true)
            } else {
                return (newCtrl, value, false)
            }
        }
        switch ctrl {
        case 1:
            return flag(&compLast, Mixer.ctrlCompId, 1)
        case 10, 18, 26, 34:
            return flag(&compLast, Mixer.ctrlCompId, (ctrl - 10) / 8 + 2)
        case 9, 17, 25, 33:
            return flag(&pcfLast, Mixer.ctrlPcfId, (ctrl - 9) / 8 + 1)
        case 4...8, 12...16, 20...24, 28...32:
            let (c, k) = ((ctrl - 4) / 8, (ctrl - 4) % 8)
            return (5 + 6 * c + k, value, true)
        default:
            return (ctrl, value, true)
        }
    }
}

/// The msg-37 batches of one TRAK chunk, with the exe's validation (Docs/song_load.md
/// section 5): the position is `abs += delta`, `tick = (abs * 192) >> 3` in u32 (= `abs * 24`);
/// an event with an invalid tick is dropped and does not advance `abs`; an event whose
/// controller is not enabled or whose value is out of range is dropped.
/// (load.rs `track_batches`)
public func trackBatches(_ track: UInt8, _ events: [RBSong.Event], _ reader: TrackReader) -> [TrackBatch] {
    var out: [TrackBatch] = []
    var abs: UInt32 = 0
    var prevPos: UInt32 = 0
    var accepted: UInt32 = 0
    var mixer40 = Mixer40()
    for start in stride(from: 0, to: events.count, by: batchEvents) {
        let chunk = events[start..<min(start + batchEvents, events.count)]
        let first = accepted
        var batch: [TrackEvent] = []
        for e in chunk {
            let delta = e.pos &- prevPos
            prevPos = e.pos
            let cand = abs &+ delta
            let tick = (cand &* 0xC0) >> 3
            var (ctrl, value, keep): (UInt8, UInt8, Bool)
            switch reader {
            case .mixer40: (ctrl, value, keep) = mixer40.convert(tick, e.ctrl, e.value)
            default: (ctrl, value, keep) = (e.ctrl, e.value, true)
            }
            if reader == .old808 && [10, 13, 16].contains(ctrl) {
                value = oldTomTune(value)
            }
            if !tickValid(tick) {
                continue
            }
            abs = cand
            if let (lo, hi) = controlRange(track, ctrl), (lo...hi).contains(value) {
            } else {
                keep = false
            }
            if keep {
                batch.append(TrackEvent(tick: tick, ctrl: ctrl, value: value))
                accepted += 1
            }
        }
        if accepted > first {
            out.append(TrackBatch(track: track, first: first, last: accepted, events: batch))
        }
    }
    return out
}

/// load.rs `globals`
func globals(_ song: RBSong.Song, _ v: Version) -> Globals {
    let g = song.glob
    return Globals(
        songMode: g.songMode, play: 0, byte2: 0, loopOn: g.loopOn, tempo: g.tempo, locate: 0,
        loopStart: g.loopStart, loopEnd: g.loopEnd, shuffle: g.shuffle,
        vintage: v.atLeast4_2 ? g.vintage : 0, byte22: 1)
}

/// load.rs `mixer`
func mixer(_ m: RBSong.Mixer, _ v: Version) throws(LoadError) -> Mixer {
    if m.channels.count != 4 {
        throw .model("MIXR: \(m.channels.count) channels")
    }
    if v.is4_0 {
        // 0x4352C0..0x43561B: 7-byte channels [?, level, pan, send, dist, PCF flag, comp flag].
        let raw: [UInt8]
        do {
            raw = try m.bytes()
        } catch {
            throw .model("MIXR: \(error)")
        }
        var out = Mixer(
            master: raw[0], compId: raw[1] != 0 ? 1 : 0, pcfId: 0,
            channels: [MixerChannel](repeating: MixerChannel(), count: 4))
        for c in 0..<4 {
            let ch = Array(raw[(16 + 12 * c)..<(16 + 12 * c + 7)])
            out.channels[c] = MixerChannel(
                enabled: 1, level: ch[1], pan: ch[2], delaySend: ch[3], dist: ch[4])
            if ch[5] != 0 {
                out.pcfId = UInt8(c) + 1
            }
            if ch[6] != 0 {
                out.compId = UInt8(c) + 2
            }
        }
        return out
    }
    func ch(_ c: RBSong.MixChannel) -> MixerChannel {
        // 0x435708: a 4.1.0 file gets every channel enabled.
        MixerChannel(
            enabled: v.is4_1 ? 1 : c.enabled, level: c.level, pan: c.pan,
            delaySend: c.delaySend, dist: c.dist)
    }
    return Mixer(
        master: m.master, compId: m.compId, pcfId: m.pcfId,
        channels: [ch(m.channels[0]), ch(m.channels[1]), ch(m.channels[2]), ch(m.channels[3])])
}

/// load.rs `params`: the values and the tail must make `n` bytes.
func params(_ name: String, _ values: [UInt8], _ tail: [UInt8], _ n: Int) throws(LoadError) -> [UInt8] {
    let v = values + tail
    if v.count != n {
        throw .model("\(name): \(v.count) parameter bytes")
    }
    return v
}

/// load.rs `thirty_two`
func thirtyTwo<T, S>(_ name: String, _ src: [S], _ f: (S) throws(LoadError) -> T) throws(LoadError) -> [T] {
    if src.count != 32 {
        throw .model("\(name): \(src.count) patterns")
    }
    var out: [T] = []
    out.reserveCapacity(32)
    for s in src {
        out.append(try f(s))
    }
    return out
}

/// load.rs `tb303`
func tb303(_ t: RBSong.Tb303) throws(LoadError) -> Tb303 {
    // sub_434309: each flag bit normalized to 0/1; the bits above 4 are dropped (RBSong reads
    // them so).
    let patterns = try thirtyTwo("303", t.patterns) { (p: RBSong.Pattern303) throws(LoadError) -> Pattern303 in
        if p.steps.count != 16 {
            throw .model("303: \(p.steps.count) steps")
        }
        return Pattern303(
            shuffle: p.shuffle, length: p.length,
            steps: p.steps.map {
                Step303(note: $0.note, slide: $0.slide, accent: $0.accent, up: $0.up, down: $0.down, rest: $0.rest)
            })
    }
    return Tb303(params: try params("303", t.params, [0, 0, 0], 12), patterns: patterns)
}

/// load.rs `drum_patterns`
func drumPatterns(_ name: String, _ d: RBSong.Drums, _ step: (UInt8) -> UInt8) throws(LoadError) -> [DrumPattern] {
    try thirtyTwo(name, d.patterns) { (p: RBSong.PatternDrum) throws(LoadError) -> DrumPattern in
        if p.steps.count != 16 || p.steps.contains(where: { $0.count != 12 }) {
            throw .model("\(name): a pattern is not 16 steps of 12")
        }
        return DrumPattern(shuffle: p.shuffle, length: p.length, steps: p.steps.map { $0.map(step) })
    }
}

/// load.rs `tr808`
func tr808(_ d: RBSong.Drums, _ v: Version) throws(LoadError) -> Tr808 {
    var params = try params("808", d.params, [0, 0, 0], 32)
    if !v.atLeast4_2 {
        // sub_432C58 (0x432DA2): the tom tunings of older files.
        for i in [10, 13, 16] {
            params[i] = oldTomTune(params[i])
        }
    }
    // The 808 steps are `raw != 0`.
    return Tr808(params: params, patterns: try drumPatterns("808", d) { $0 != 0 ? 1 : 0 })
}

/// load.rs `tr909`
func tr909(_ d: RBSong.Drums) throws(LoadError) -> Tr909 {
    var params = try params("909", d.params, [0, 0, 0], 33)
    // 0x433558: the parse copies LowTomDecay (13) into MidTomDecay (16).
    params[16] = params[13]
    // The 909 steps pass unchanged (0..3).
    return Tr909(params: params, patterns: try drumPatterns("909", d) { $0 })
}

/// A converted song and its msg-37 batches per track. (load.rs `Loaded`)
public struct Loaded: Equatable, Sendable {
    public var song: Song
    /// Exactly 9.
    public var batches: [[TrackBatch]]
    /// The order the exe sends the batches in: `(track, index into batches[track])`, tracks
    /// 0..8 one after the other for an RBS file.
    public var order: [(Int, Int)]

    public static func == (a: Loaded, b: Loaded) -> Bool {
        a.song == b.song && a.batches == b.batches && a.order.elementsEqual(b.order, by: ==)
    }
}

/// The batch order of an RBS load: every batch of track 0, then of track 1, and so on.
/// (load.rs `track_order`)
func trackOrder(_ batches: [[TrackBatch]]) -> [(Int, Int)] {
    (0..<9).flatMap { t in (0..<batches[t].count).map { (t, $0) } }
}

/// `Song.batches`: each batch of `order` as its track and event count. (load.rs `send_plan`)
func sendPlan(_ batches: [[TrackBatch]], _ order: [(Int, Int)]) -> [Batch] {
    order.map { (t, i) in
        let b = batches[t][i]
        return Batch(track: b.track, len: b.last - b.first)
    }
}

/// Converts an RBS song as Rebirth.exe loads it. (load.rs `load`)
public func load(_ song: RBSong.Song) throws(LoadError) -> Loaded {
    let v = Version.of(song)
    if v.major != 4 {
        throw .version(major: v.major, minor: v.minor, revision: v.revision)
    }
    if song.tracks.count != 9 {
        throw .model("\(song.tracks.count) tracks")
    }
    if song.tb303.count != 2 {
        throw .model("\(song.tb303.count) TB-303s")
    }
    let batches: [[TrackBatch]] = (0..<9).map { t in
        let reader: TrackReader
        switch t {
        case 0 where v.is4_0: reader = .mixer40
        case 3 where !v.atLeast4_2: reader = .old808
        default: reader = .plain
        }
        return trackBatches(UInt8(t), song.tracks[t].events, reader)
    }
    let tracks = (0..<9).map { t in batches[t].flatMap(\.events) }
    let order = trackOrder(batches)
    let out = Song(
        form: .rbs,
        modName: song.glob.modName,
        globals: globals(song, v),
        mixer: try mixer(song.mixer, v),
        delay: Delay(params: try params("DELY", song.delay.values, [0], 6)),
        pcf: Pcf(params: try params("PCF", song.pcf.values, [0], 8)),
        dist: Distortion(params: try params("DIST", song.dist.values, [0], 4)),
        comp: Compressor(params: try params("COMP", song.comp.values, [127, 0], 5)),
        tb303: [try tb303(song.tb303[0]), try tb303(song.tb303[1])],
        tr808: try tr808(song.tr808, v),
        tr909: try tr909(song.tr909),
        tracks: tracks,
        batches: sendPlan(batches, order))
    return Loaded(song: out, batches: batches, order: order)
}

/// The engine-side model of an RBS song. (load.rs `convert`)
public func convert(_ song: RBSong.Song) throws(LoadError) -> Song {
    try load(song).song
}
