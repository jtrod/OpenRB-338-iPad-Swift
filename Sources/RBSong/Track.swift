// Tracks and their events. Follows crates/rbs/src/lib.rs, section "chunks": `Event`,
// `encode_delta`, `decode_delta`, `Track`.

public struct Event: Equatable, Sendable {
    /// Absolute, in 32nd notes (32 per bar); engine tick = pos * 24.
    public var pos: UInt32
    public var ctrl: UInt8
    public var value: UInt8

    public init(pos: UInt32, ctrl: UInt8, value: UInt8) {
        self.pos = pos
        self.ctrl = ctrl
        self.value = value
    }
}

/// Encodes a delta in the fewest 7-bit groups: up to 4 bytes as RBS42.txt, 5 for a delta of
/// 2^28 or more (which only a file with such a delta gives, see `decodeDelta`).
/// (lib.rs `encode_delta`)
func encodeDelta(_ v: UInt32, _ out: inout [UInt8]) {
    var groups: [UInt8] = [UInt8(truncatingIfNeeded: v & 0x7f)]
    var v = v >> 7
    while v != 0 {
        groups.append(0x80 | UInt8(truncatingIfNeeded: v & 0x7f))
        v >>= 7
    }
    out += groups.reversed()
}

/// Decodes a delta; returns the value and the next index. RBS42.txt's ReadDeltaPos allows 4
/// bytes, but the exe's reader `sub_4A09D1` has no limit: it reads while bit 7 is set and keeps
/// `v = (v << 7) | (c & 0x7f)` in 32 bits (`shl eax, 7` at 0x4A0A1D), so the bits shifted out
/// are lost (docs/song_load.md section 5). (lib.rs `decode_delta`)
func decodeDelta(_ body: [UInt8], _ p: Int, _ base: Int) throws(SongError) -> (UInt32, Int) {
    func at(_ p: Int) throws(SongError) -> UInt8 {
        guard p >= 0, p < body.count else {
            throw err("TRAK", base + p, "truncated event")
        }
        return body[p]
    }
    var p = p
    var c = try at(p)
    p += 1
    var v = UInt32(c)
    if c & 0x80 != 0 {
        v &= 0x7f
        while true {
            c = try at(p)
            p += 1
            v = (v &<< 7) | UInt32(c & 0x7f)  // u32 shift: the top bits are lost
            if c & 0x80 == 0 {
                break
            }
        }
    }
    return (v, p)
}

public struct Track: Equatable, Sendable {
    public var events: [Event]
    /// Bytes after the last event, if any.
    var trailer: [UInt8]

    public init(events: [Event] = []) {
        self.events = events
        self.trailer = []
    }

    static func parse(_ c: RawChunk) throws(SongError) -> Track {
        let body = c.body
        if body.count < 4 {
            throw err("TRAK", c.start - 8, "chunk shorter than its event count")
        }
        let r = ByteReader(body, chunk: "TRAK", base: c.start)
        let n = Int(try r.u32(0))
        var pos: UInt32 = 0
        var p = 4
        var events: [Event] = []
        events.reserveCapacity(min(n, body.count))
        for _ in 0..<n {
            let (d, q) = try decodeDelta(body, p, c.start)
            // u32, as the exe's `abs + delta` (0x436CE5); the engine takes the deltas back with
            // a wrapping subtraction (orb_engine::load::track_batches)
            pos = pos &+ d
            if q + 2 > body.count {
                throw err("TRAK", c.start + q, "truncated event")
            }
            events.append(Event(pos: pos, ctrl: body[q], value: body[q + 1]))
            p = q + 2
        }
        return Track(events: events, trailer: Array(body[p...]))
    }

    init(events: [Event], trailer: [UInt8]) {
        self.events = events
        self.trailer = trailer
    }

    /// The TRAK body. Each delta is `pos - prev` modulo 2^32, the inverse of the reader's u32
    /// add, so every parsed track writes back its own deltas, one whose positions wrap past
    /// 2^32 (a file's huge deltas) included. A position below the previous one is written as
    /// such a wrap, not refused: the callers that build tracks from a model check that their
    /// lists are sorted.
    func build() -> [UInt8] {
        var out = UInt32(truncatingIfNeeded: events.count).bigEndianBytes  // `len() as u32`
        var prev: UInt32 = 0
        for e in events {
            encodeDelta(e.pos &- prev, &out)
            out += [e.ctrl, e.value]
            prev = e.pos
        }
        out += trailer
        return out
    }
}
