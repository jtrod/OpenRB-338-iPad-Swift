// The import of a ReBirth 1.x song (a MIDI file), as Rebirth.exe 2.01 does it in `sub_430BA0`
// (Docs/song_load.md section 12): the song sysex gives msg 36 and the msg-41 blocks
// (`sub_431747`), the controller tracks give the msg-37 events through nine track buffers
// (`sub_4300E0`), with no validation. Follows crates/orb-engine/src/load/rb1x.rs, ported as
// Load.swift ports the RBS half: what the export uses, without the message stream
// (`TR909_OFF` is `Engine.load`'s `setParam(.tr909, 0, 0)` here).

import RBSong

/// The oldest file version the exe imports: `CVersion(3, 1)` at 0x4DAD60, compared with
/// `sub_47DA1C` (0x425E01: file >= 3.1). (rb1x.rs `MIN_VERSION`)
public let minVersion1x: (UInt32, UInt32) = (3, 1)

/// 0x431920 and 0x430EFF: the PCF's channel 0, 1, 2 (303 #1, 303 #2, 808) is PCF id 1, 2, 3; 3
/// is off; any other value leaves the id at 0 (the mixer struct's default, `sub_4233F1`).
/// (rb1x.rs `pcf_target`)
func pcfTarget(_ v: UInt8) -> UInt8 {
    switch v {
    case 0...2: v + 1
    default: 0
    }
}

/// `sub_43132C`: the 808 tom tunings of a 1.x song, `v/2 + 64`. (rb1x.rs `tom_tune`)
public func tomTune(_ v: UInt8) -> UInt8 {
    v / 2 + 64
}

/// `sub_43067F` (the device) and `sub_430847` (the controller) of control change `cc` on MIDI
/// track `track`; nil where the exe's switch gives -1. (rb1x.rs `map_cc`)
public func mapCc(_ track: Int, _ cc: UInt8) -> (Device, UInt8)? {
    let dev: Device
    switch track {
    case 2: dev = .tb303_1
    case 3: dev = .tb303_2
    case 4: dev = .tr808
    case 5:
        switch cc {
        case 16: return (.distortion, 1)
        case 18: return (.distortion, 0)
        case 19: return (.delay, 1)
        case 20: return (.delay, 3)
        case 21: return (.delay, 4)
        case 22: return (.delay, 0)
        case 23: return (.delay, 2)
        case 24...29: return (.pcf, cc - 23)
        case 30: return (.pcf, 0)
        default: return nil
        }
    default: return nil
    }
    let c = 6 * (UInt8(track) - 2)
    let last: UInt8 = dev == .tr808 ? 42 : 22
    switch cc {
    case 7: return (.mixer, c + 6)
    case 10: return (.mixer, c + 7)
    case 12: return (.mixer, c + 8)
    case 14: return (dev, 1)
    case 15: return (dev, 0)
    case 16... where cc <= last: return (dev, cc - 14)
    default: return nil
    }
}

/// The nine track buffers of `sub_430BA0` (`sub_43005E`): `sub_4300E0` appends an event and
/// sends the buffer as one msg 37 (`sub_430163`) when it holds 1284; the rest go out at the end
/// (`sub_43035E`, tracks 0..8). (rb1x.rs `Buffers`)
struct Buffers {
    var pending = [[TrackEvent]](repeating: [], count: 9)
    var batches = [[TrackBatch]](repeating: [], count: 9)
    var sent = [UInt32](repeating: 0, count: 9)
    var order: [(Int, Int)] = []

    mutating func add(_ track: Device, _ tick: UInt32, _ ctrl: UInt8, _ value: UInt8) {
        let t = Int(track.id)
        pending[t].append(TrackEvent(tick: tick, ctrl: ctrl, value: value))
        if pending[t].count == batchEvents {
            flush(t)
        }
    }

    mutating func flush(_ t: Int) {
        if pending[t].isEmpty {
            return
        }
        let events = pending[t]
        pending[t] = []
        let first = sent[t]
        sent[t] += UInt32(events.count)
        order.append((t, batches[t].count))
        batches[t].append(TrackBatch(track: UInt8(t), first: first, last: sent[t], events: events))
    }
}

/// The 16 pattern lengths bytes of a device record (`rec[7..23]`): pattern 2k is the high
/// nibble + 1 (`sub_466B80`), 2k + 1 the low nibble + 1 (`sub_466B93`). (rb1x.rs `lengths`)
func lengths(_ rec: ArraySlice<UInt8>) -> [UInt8] {
    (0..<32).map { p in
        let b = rec[rec.startIndex + 7 + p / 2]
        return (p % 2 == 0 ? b >> 4 : b & 15) &+ 1
    }
}

/// The device record of device j (0 303 #1, 1 303 #2, 2 808): 32 bytes at `0x100 + 32j`.
/// (rb1x.rs `record`)
func record(_ b: [UInt8], _ j: Int) -> ArraySlice<UInt8> {
    b[(0x100 + 32 * j)..<(0x120 + 32 * j)]
}

/// The pattern area of device j: 4096 bytes at `352 + 4096j`. (rb1x.rs `area`)
func area(_ b: [UInt8], _ j: Int) -> ArraySlice<UInt8> {
    b[(352 + 4096 * j)..<(352 + 4096 * (j + 1))]
}

/// rb1x.rs `globals`
func globals(_ blk: Block1x) -> Globals {
    let b = blk.bytes
    let start = blk.u32At(10)
    let len = blk.u32At(14)
    return Globals(
        songMode: b[0x12] != 0 ? 1 : 0,
        play: 0,
        byte2: 0,
        loopOn: b[0x2E] != 0 ? 1 : 0,
        tempo: blk.u32At(0x2A),
        locate: 0,
        // imul ecx, 300h (0x431855, 0x431861)
        loopStart: start &* 768,
        loopEnd: (start &+ len) &* 768,
        // sub_420A81's default
        shuffle: 64,
        // mov [ebp+var_2B], 1 (0x43186A): the Vintage sound model
        vintage: 1,
        byte22: 1)
}

/// rb1x.rs `mixer`
func mixer(_ b: [UInt8]) -> Mixer {
    func ch(_ j: Int) -> MixerChannel {
        let r = record(b, j)
        let s = r.startIndex
        return MixerChannel(
            enabled: r[s + 0x17], level: r[s + 2], pan: r[s + 3], delaySend: r[s + 4],
            dist: Int(b[0x37]) == j ? 1 : 0)
    }
    return Mixer(
        master: b[9],
        compId: 0,
        pcfId: pcfTarget(b[0x40]),
        // channel 3 (the 909): sub_423560's defaults
        channels: [
            ch(0), ch(1), ch(2),
            MixerChannel(enabled: 1, level: 100, pan: 64, delaySend: 0, dist: 0),
        ])
}

/// rb1x.rs `tb303`
func tb303(_ b: [UInt8], _ j: Int) -> Tb303 {
    let rec = record(b, j)
    let p = Array(area(b, j))
    let r = rec.startIndex
    var params = [UInt8](repeating: 0, count: 12)
    params[0] = rec[r + 5] == 0 ? 1 : 0
    params[1] = rec[r + 1]
    params.replaceSubrange(2..<9, with: p[16..<23])
    let len = lengths(rec)
    let patterns = (0..<32).map { pat in
        Pattern303(
            shuffle: 0,
            length: len[pat],
            steps: (0..<16).map { s in
                let st = p[(30 + 68 * pat + 4 * s)..<(34 + 68 * pat + 4 * s)]
                let o = st.startIndex
                let fl = st[o + 2]
                var note = st[o]
                var up = fl >> 2 & 1
                if note > 12 {
                    up = 1
                    note -= 12
                }
                return Step303(
                    note: note, slide: fl & 1, accent: fl >> 1 & 1, up: up, down: fl >> 3 & 1,
                    rest: st[o + 3])
            })
    }
    return Tb303(params: params, patterns: patterns)
}

/// rb1x.rs `tr808`
func tr808(_ b: [UInt8]) -> Tr808 {
    let rec = record(b, 2)
    let p = Array(area(b, 2))
    let r = rec.startIndex
    var params = [UInt8](repeating: 0, count: 32)
    params[0] = rec[r + 5] == 0 ? 1 : 0
    params[1] = rec[r + 1]
    params.replaceSubrange(2..<29, with: p[16..<43])
    for i in [10, 13, 16] {
        params[i] = tomTune(p[i + 14])
    }
    let len = lengths(rec)
    let patterns = (0..<32).map { pat in
        // sub_43285C: four 2-bit values per byte, the high ones first
        let src = p[(48 + 64 * pat)..<(112 + 64 * pat)]
        let v: [UInt8] = src.flatMap { x in [x >> 6 & 3, x >> 4 & 3, x >> 2 & 3, x & 3] }
        return DrumPattern(
            shuffle: 0,
            length: len[pat],
            steps: (0..<16).map { s in (0..<12).map { i in v[s + 16 * i] } })
    }
    return Tr808(params: params, patterns: patterns)
}

/// The 909 the song ctor leaves (`Tr909Device`'s ctor): the defaults, every pattern 16 empty
/// steps. The import sends no 909 block. (rb1x.rs `tr909_ctor`)
func tr909Ctor() -> Tr909 {
    Tr909(
        params: Tr909Device.defaultParams,
        patterns: [DrumPattern](repeating: DrumPattern(shuffle: 0, length: 16), count: 32))
}

/// Imports a 1.x song as `sub_430BA0` does. (rb1x.rs `load_1x`)
public func load1x(_ song: Song1x) throws(LoadError) -> Loaded {
    if song.format != 1 {
        // 0x430CBC
        throw .rb1x("MIDI format \(song.format) (the exe imports format 1)")
    }
    if song.version < minVersion1x {
        throw .rb1x(
            "file version \(song.version.0).\(song.version.1) (the exe imports 3.1 and later)")
    }
    var buf = Buffers()
    // 0x430CFA: the 909 off at tick 0
    buf.add(.tr909, 0, 0, 0)
    var block: Block1x? = nil
    for (ti, track) in song.tracks.enumerated().dropFirst() {
        for e in track {
            // 0x430D72: the division is forced to 8, so tick = 192 / 8 * time (imul, u32)
            let tick = e.time &* 24
            switch e.kind {
            case .cc(ctrl: 17, let value) where ti == 5:
                // 0x430E47: the distortion's channel
                buf.add(.mixer, tick, 9, value == 0 ? 1 : 0)
                buf.add(.mixer, tick, 15, value == 1 ? 1 : 0)
                buf.add(.mixer, tick, 21, value == 2 ? 1 : 0)
                buf.add(.mixer, tick, 27, 0)
            case .cc(ctrl: 31, let value) where ti == 5:
                // 0x430ED2: the PCF's channel
                buf.add(.mixer, tick, 2, pcfTarget(value))
            case .cc(let ctrl, let value):
                guard let (dev, c) = mapCc(ti, ctrl) else {
                    // 0x430FEF reads var_3C[255]: no defined behavior
                    throw .rb1x(
                        "MIDI track \(ti): controller \(ctrl) has no mapping (the exe would "
                            + "index its track buffers with -1)")
                }
                let v = dev == .tr808 && [10, 13, 16].contains(c) ? tomTune(value) : value
                buf.add(dev, tick, c, v)
            case .sysex(let data):
                // a sysex that is not the song's makes the exe skip its length again
                // (0x4304C5's else branch), which this model does not follow
                let b: Block1x
                do {
                    b = try Block1x.decode(data)
                } catch {
                    throw .rb1x(error.description)
                }
                if block != nil {
                    throw .rb1x("a second song sysex")
                }
                block = b
            // other events are skipped (sub_4A0D77); FF 2F ends the track
            default:
                break
            }
        }
    }
    guard let block else {
        throw .rb1x("no song sysex")
    }
    for t in 0..<9 {
        buf.flush(t)
    }
    let b = block.bytes
    let tracks = (0..<9).map { t in buf.batches[t].flatMap(\.events) }
    let out = Song(
        form: .rb1x,
        // 0x425E17: the built-in mod
        modName: "Standard ReBirth",
        globals: globals(block),
        mixer: mixer(b),
        delay: Delay(params: [b[0x35], b[0x2F] & 0x7F, b[0x2F] & 0x80 != 0 ? 1 : 0, b[0x33], b[0x34], 0]),
        pcf: Pcf(params: [b[0x3F], b[0x39], b[0x3A], b[0x3B], b[0x3C], b[0x3D], b[0x3E], 0]),
        dist: Distortion(params: [b[0x38], b[0x36], 0, 0]),
        // no compressor block: the ctor's (= the exe's defaults, Docs/song_load.md 4.9)
        comp: Compressor(params: CompDevice.defaults),
        tb303: [tb303(b, 0), tb303(b, 1)],
        tr808: tr808(b),
        tr909: tr909Ctor(),
        tracks: tracks,
        batches: sendPlan(buf.batches, buf.order))
    return Loaded(song: out, batches: buf.batches, order: buf.order)
}

/// The engine-side model of a 1.x song. (rb1x.rs `convert_1x`)
public func convert1x(_ song: Song1x) throws(LoadError) -> Song {
    try load1x(song).song
}
