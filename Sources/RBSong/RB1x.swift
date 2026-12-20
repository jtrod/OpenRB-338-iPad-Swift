// ReBirth 1.x songs: a Standard MIDI File (`MThd`) with the `.rbs` extension, read as
// Rebirth.exe 2.01 reads it (Docs/song_load.md section 12). Follows crates/rbs/src/rb1x.rs.
//
// The file is a format-1 MIDI file. Track 0 holds the text event `File version X.Y...`; one
// track holds a sysex `F0 00 00 66 ...` whose data, 7 bits per byte, decodes to the 16 KB
// `Block` (globals, mixer, effects, the 303 and 808 patterns, the song information); the other
// tracks hold controller changes (`Bn cc v`), one MIDI track per device group. This file reads
// the file into that raw form; RBEngine's `load1x` turns it into the engine's song the way the
// exe does.

/// The decoded size of the song sysex (`sub_4304C5`: `0x4000` is the intended value of its
/// copy-protected size formula). (rb1x.rs `BLOCK_LEN`)
public let blockLen1x = 0x4000

/// Whether `data` is a 1.x song (a MIDI file). (rb1x.rs `is_1x`)
public func isRb1x(_ data: [UInt8]) -> Bool {
    data.count >= 4 && data[0..<4].elementsEqual(Array("MThd".utf8))
}

/// One MIDI event; `time` is the absolute time in file units (the exe forces the division to 8:
/// engine tick = `24 * time`). (rb1x.rs `Event`)
public struct Event1x: Equatable, Sendable {
    public var time: UInt32
    public var kind: Kind

    public init(time: UInt32, kind: Kind) {
        self.time = time
        self.kind = kind
    }

    /// (rb1x.rs `Kind`)
    public enum Kind: Equatable, Sendable {
        /// A control change `Bn ctrl value`, any channel (the exe looks at `status & 0xF0` only).
        case cc(ctrl: UInt8, value: UInt8)
        /// A system exclusive `F0` (or `F7`) message: its data after the status byte.
        case sysex([UInt8])
        /// A meta event `FF type len data`.
        case meta(kind: UInt8, data: [UInt8])
        /// Any other channel message (the exe skips it).
        case other(status: UInt8, data: [UInt8])
    }
}

/// A parsed 1.x song: the MIDI header, the tracks and the file version. (rb1x.rs `Song1x`)
public struct Song1x: Equatable, Sendable {
    /// The MIDI format word (the exe accepts 1 only, 0x430CBC).
    public var format: UInt16
    public var division: UInt16
    public var tracks: [[Event1x]]
    /// From the first `File version %s` text event of track 0 (`sub_431341`); (2, 0) when there
    /// is none (`sub_47D768(2, 0)`).
    public var version: (UInt32, UInt32)

    public init(format: UInt16, division: UInt16, tracks: [[Event1x]], version: (UInt32, UInt32)) {
        self.format = format
        self.division = division
        self.tracks = tracks
        self.version = version
    }

    public static func == (a: Song1x, b: Song1x) -> Bool {
        a.format == b.format && a.division == b.division && a.tracks == b.tracks
            && a.version == b.version
    }
}

/// (rb1x.rs `vlq`)
func vlq(_ b: ArraySlice<UInt8>, _ p0: Int, _ base: Int) throws(SongError) -> (UInt32, Int) {
    var p = p0
    var v: UInt32 = 0
    while true {
        guard p < b.count else {
            throw err("MTrk", base + p, "truncated variable-length number")
        }
        let c = b[b.startIndex + p]
        p += 1
        v = (v << 7) | UInt32(c & 0x7F)
        if c & 0x80 == 0 {
            return (v, p)
        }
    }
}

/// (rb1x.rs `put_vlq`)
func putVlq(_ v0: UInt32, _ out: inout [UInt8]) {
    var groups: [UInt8] = [UInt8(v0 & 0x7F)]
    var v = v0 >> 7
    while v != 0 {
        groups.append(UInt8(v & 0x7F) | 0x80)
        v >>= 7
    }
    out.append(contentsOf: groups.reversed())
}

/// The data bytes of a channel message (`byte_4D2A60[4 * ((status & 0x7F) >> 4)]`).
/// (rb1x.rs `data_bytes`)
func dataBytes(_ status: UInt8) -> Int {
    switch status & 0xF0 {
    case 0xC0, 0xD0: return 1
    default: return 2
    }
}

/// `sub_4718F6`: the leading digits of the text before the first `.` and after it.
/// (rb1x.rs `parse_version`)
func parseVersion(_ text0: [UInt8]) -> (UInt32, UInt32)? {
    let prefix = Array("File version ".utf8)
    guard text0.count >= prefix.count, text0[0..<prefix.count].elementsEqual(prefix) else {
        return nil
    }
    let text = text0[prefix.count...]
    // Rust's u8::is_ascii_whitespace: space, \t, \n, \x0C, \r
    let word = Array(text.prefix(while: { ![0x20, 0x09, 0x0A, 0x0C, 0x0D].contains($0) }))
    guard let dot = word.firstIndex(of: UInt8(ascii: ".")) else { return nil }
    func num(_ s: ArraySlice<UInt8>) -> UInt32 {
        var a: UInt32 = 0
        for c in s {
            guard c >= UInt8(ascii: "0"), c <= UInt8(ascii: "9") else { break }
            // saturating_mul(10).saturating_add(c - '0')
            let (m, o1) = a.multipliedReportingOverflow(by: 10)
            let mm = o1 ? UInt32.max : m
            let (s2, o2) = mm.addingReportingOverflow(UInt32(c - UInt8(ascii: "0")))
            a = o2 ? UInt32.max : s2
        }
        return a
    }
    let major = num(word[..<dot])
    let minor = num(word[(dot + 1)...])
    return major < 100 && minor < 100 ? (major, minor) : nil
}

/// Rust's `{:?}` of `String::from_utf8_lossy(text)`, for the version error's message.
func debugLossy(_ text: ArraySlice<UInt8>) -> String {
    let s = String(decoding: text, as: UTF8.self)
    var out = "\""
    for u in s.unicodeScalars {
        switch u {
        case "\t": out += "\\t"
        case "\r": out += "\\r"
        case "\n": out += "\\n"
        case "\\": out += "\\\\"
        case "\"": out += "\\\""
        case "\0": out += "\\0"
        default:
            if u.value < 0x20 || u.value == 0x7F {
                out += "\\u{" + String(u.value, radix: 16) + "}"
            } else {
                out.unicodeScalars.append(u)
            }
        }
    }
    return out + "\""
}

extension Song1x {
    /// Reads a MIDI file. Errors are what makes the exe throw `XBadFormat`: not a MIDI file, a
    /// truncated track, a bad version text. (rb1x.rs `Song1x::parse`)
    public static func parse(_ data: [UInt8]) throws(SongError) -> Song1x {
        if !isRb1x(data) || data.count < 14 {
            throw err("MThd", 0, "not a MIDI file")
        }
        let hlen = Int(be32(data, 4))
        if hlen < 6 || 8 + hlen > data.count {
            throw err("MThd", 4, "bad header length")
        }
        let format = UInt16(data[8]) << 8 | UInt16(data[9])
        let ntracks = Int(UInt16(data[10]) << 8 | UInt16(data[11]))
        let division = UInt16(data[12]) << 8 | UInt16(data[13])
        var p = 8 + hlen
        var tracks: [[Event1x]] = []
        // the running status survives the track seek (sub_4A0CA3 does not reset it)
        var status: UInt8 = 0
        while p + 8 <= data.count && tracks.count < ntracks {
            let isTrk = data[p..<p + 4].elementsEqual(Array("MTrk".utf8))
            let len = Int(be32(data, p + 4))
            let base = p + 8
            // data.get(base..base.saturating_add(len))
            guard len <= data.count - base else {
                throw err("MTrk", p, "track past the end of the file")
            }
            let body = data[base..<base + len]
            p = base + len
            if !isTrk {
                continue
            }
            var evs: [Event1x] = []
            var q = 0
            var t: UInt32 = 0
            func at(_ i: Int) -> UInt8? {
                i < body.count ? body[body.startIndex + i] : nil
            }
            func take(_ q: Int, _ n: Int) throws(SongError) -> [UInt8] {
                guard q <= body.count, n <= body.count - q else {
                    throw err("MTrk", base + q, "truncated event")
                }
                return Array(body[(body.startIndex + q)..<(body.startIndex + q + n)])
            }
            while q < body.count {
                let (d, nq) = try vlq(body, q, base)
                q = nq
                t = t &+ d
                guard let b = at(q) else {
                    throw err("MTrk", base + q, "truncated event")
                }
                if b & 0x80 != 0 {
                    status = b
                    q += 1
                }
                switch status {
                case 0xFF:
                    guard let kind = at(q) else {
                        throw err("MTrk", base + q, "truncated meta event")
                    }
                    let (n, nq) = try vlq(body, q + 1, base)
                    let d = try take(nq, Int(n))
                    q = nq + Int(n)
                    evs.append(Event1x(time: t, kind: .meta(kind: kind, data: d)))
                    if kind == 0x2F {
                        break
                    }
                    continue
                case 0xF0, 0xF7:
                    let (n, nq) = try vlq(body, q, base)
                    let d = try take(nq, Int(n))
                    q = nq + Int(n)
                    evs.append(Event1x(time: t, kind: .sysex(d)))
                    continue
                case 0x80...0xEF:
                    let n = dataBytes(status)
                    let d = try take(q, n)
                    q += n
                    let kind: Event1x.Kind =
                        status & 0xF0 == 0xB0
                        ? .cc(ctrl: d[0], value: d[1])
                        : .other(status: status, data: d)
                    evs.append(Event1x(time: t, kind: kind))
                    continue
                default:
                    throw err("MTrk", base + q, "data byte without a status")
                }
                // the end-of-track meta event
                break
            }
            tracks.append(evs)
        }
        if tracks.count < ntracks {
            throw err("MThd", 10, "\(tracks.count) tracks of \(ntracks)")
        }
        var version: (UInt32, UInt32) = (2, 0)
        if let t0 = tracks.first {
            for e in t0 {
                if case .meta(kind: 2, let data) = e.kind {
                    let text = data[..<min(data.count, 200)]
                    guard let v = parseVersion(Array(text)) else {
                        throw err("MTrk", 0, "bad version text \(debugLossy(text))")
                    }
                    version = v
                    break
                }
                if case .meta(kind: 0x2F, _) = e.kind {
                    break
                }
            }
        }
        return Song1x(format: format, division: division, tracks: tracks, version: version)
    }

    /// The MIDI file again, without running status (used by tests to build songs).
    /// (rb1x.rs `Song1x::write`)
    public func write() -> [UInt8] {
        var out = Array("MThd".utf8)
        putBe32(6, &out)
        putBe16(format, &out)
        putBe16(UInt16(truncatingIfNeeded: tracks.count), &out)
        putBe16(division, &out)
        for t in tracks {
            var body: [UInt8] = []
            var last: UInt32 = 0
            for e in t {
                putVlq(e.time &- last, &body)
                last = e.time
                switch e.kind {
                case .cc(let ctrl, let value):
                    body += [0xB0, ctrl, value]
                case .sysex(let d):
                    body.append(0xF0)
                    putVlq(UInt32(truncatingIfNeeded: d.count), &body)
                    body += d
                case .meta(let kind, let data):
                    body += [0xFF, kind]
                    putVlq(UInt32(truncatingIfNeeded: data.count), &body)
                    body += data
                case .other(let status, let data):
                    body.append(status)
                    body += data
                }
            }
            out += Array("MTrk".utf8)
            putBe32(UInt32(truncatingIfNeeded: body.count), &out)
            out += body
        }
        return out
    }
}

private func be32(_ d: [UInt8], _ i: Int) -> UInt32 {
    UInt32(d[i]) << 24 | UInt32(d[i + 1]) << 16 | UInt32(d[i + 2]) << 8 | UInt32(d[i + 3])
}

private func putBe32(_ v: UInt32, _ out: inout [UInt8]) {
    out += [UInt8(v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8),
            UInt8(truncatingIfNeeded: v)]
}

private func putBe16(_ v: UInt16, _ out: inout [UInt8]) {
    out += [UInt8(v >> 8), UInt8(truncatingIfNeeded: v)]
}

/// The decoded song sysex (`sub_431747` reads it; offsets in Docs/song_load.md section 12).
/// (rb1x.rs `Block`)
public struct Block1x: Equatable, Sendable {
    /// `blockLen1x` bytes.
    public var bytes: [UInt8]

    public init(bytes: [UInt8]) {
        precondition(bytes.count == blockLen1x)
        self.bytes = bytes
    }

    /// `sub_4304C5`: the sysex data (after `F0`) must start `00 00 66` (`sub_4A14AD`), with
    /// byte 5 non-zero, byte 6 equal to 1 and byte 7 zero (counting `F0` as byte 0); then
    /// 8-byte groups give 7 bytes each, the 8th holding their high bits (0x40 for the first,
    /// `sub_4663F0`), until 0x4000 bytes (`sub_4665CD`; missing input reads as zero). The
    /// decoded block must carry `TinY` at 5 (`sub_431747`). (rb1x.rs `Block::decode`)
    public static func decode(_ sysex: [UInt8]) throws(SongError) -> Block1x {
        let v: [UInt8] = [0xF0] + sysex
        if v.count < 8 || !v[1..<4].elementsEqual([0, 0, 0x66]) || v[5] == 0 || v[6] != 1
            || v[7] != 0
        {
            throw err("sysex", 0, "not a ReBirth song sysex")
        }
        let src = v[8...]
        var out = [UInt8](repeating: 0, count: blockLen1x)
        var n = 0
        var p = 0
        while n < blockLen1x {
            var g = [UInt8](repeating: 0, count: 8)
            for k in 0..<8 where p + k < src.count {
                g[k] = src[src.startIndex + p + k]
            }
            for k in 0..<7 where n < blockLen1x {
                out[n] = g[k] | (g[7] & (0x40 >> UInt8(k)) != 0 ? 0x80 : 0)
                n += 1
            }
            p += 8
        }
        if !out[5..<9].elementsEqual(Array("TinY".utf8)) {
            throw err("sysex", 5, "no TinY tag in the decoded block")
        }
        return Block1x(bytes: out)
    }

    /// The sysex data (after `F0`) that decodes to this block: the inverse of `decode` with
    /// header bytes `00 00 66 00 15 01 00` as in the collection's files, ending in `F7`.
    /// (rb1x.rs `Block::encode`)
    public func encode() -> [UInt8] {
        var out: [UInt8] = [0, 0, 0x66, 0, 0x15, 1, 0]
        var i = 0
        while i < bytes.count {
            let g = bytes[i..<min(i + 7, bytes.count)]
            var hi: UInt8 = 0
            for (k, b) in g.enumerated() {
                out.append(b & 0x7F)
                if b & 0x80 != 0 {
                    hi |= 0x40 >> UInt8(k)
                }
            }
            out += [UInt8](repeating: 0, count: 7 - g.count)
            out.append(hi)
            i += 7
        }
        out.append(0xF7)
        return out
    }

    /// The big-endian u32 at `off` (`sub_465FCA`). (rb1x.rs `Block::u32_at`)
    public func u32At(_ off: Int) -> UInt32 {
        be32(bytes, off)
    }
}

// ---- the song information ----------------------------------
// Follows crates/orb-cli/src/info.rs (`RB1X_INFO`, `usri_copy`, `Usri1x`).

/// Where the song information starts in the decoded 1.x sysex (`sub_42FFEC`): the title (40
/// characters), the text (200, at +41) and the web page (100, at +242). (info.rs `RB1X_INFO`)
let rb1xInfo = 0x3160

/// The song information string of a 1.x song's block the way the original copies it
/// (`sub_465D8D`, called by `sub_42FFEC`): the bytes of `raw` from `off` up to the first zero or
/// until `max` bytes are copied, each 0x0d followed by a 0x0a that counts too and is dropped when
/// `max` is already reached. Latin-1. (info.rs `usri_copy`)
func usri_copy(_ raw: [UInt8], _ off: Int, _ max: Int) -> String {
    var out = String.UnicodeScalarView()
    var n = 0
    var i = off
    while n < max {
        let c: UInt8 = i < raw.count ? raw[i] : 0
        if c == 0 {
            break
        }
        out.append(Unicode.Scalar(c))
        n += 1
        if c == 0x0d && n < max {
            out.append("\n")
            n += 1
        }
        i += 1
    }
    return String(out)
}

/// The song information of a ReBirth 1.x song as the original's import stores it in the
/// document's USRI fields (`sub_42FFEC`, `sub_430BA0` 0x431039..0x431078). (info.rs `Usri1x`)
public struct Usri1x: Equatable, Sendable {
    /// At most 40 characters.
    public var title: String
    /// At most 200 characters; each 0x0d is followed by a 0x0a.
    public var text: String
    /// At most 100 characters.
    public var web_page: String
    /// 0 or 1.
    public var show_on_open: UInt8

    /// Reads the information of a parsed 1.x song (it has its sysex block). (info.rs
    /// `Usri1x::of`)
    public static func of(_ song: Song1x) -> Usri1x {
        var found: Block1x?
        search: for t in song.tracks {
            for e in t {
                if case .sysex(let d) = e.kind, let b = try? Block1x.decode(d) {
                    found = b
                    break search
                }
            }
        }
        guard let block = found else {
            preconditionFailure("a parsed 1.x song has its sysex block")
        }
        let b = block.bytes
        return Usri1x(
            title: usri_copy(b, rb1xInfo, 0x28),
            text: usri_copy(b, rb1xInfo + 0x29, 0xC8),
            web_page: usri_copy(b, rb1xInfo + 0xF2, 0x64),
            show_on_open: b[rb1xInfo + 0x157] != 0 ? 1 : 0
        )
    }
}
