// The RBS 4.2 song file format (see Docs/RBS42.txt): reader and writer. Follows
// crates/rbs/src/lib.rs (`Unknown`, `Song`, `is_cat`, `Song::empty`, `Song::parse`,
// `Song::write`).
//
// The field meanings follow Docs/song_load.md section 10 (the errata of RBS42.txt): a TRAK
// position is in 32nd notes (engine tick = position * 24), 303 step flag bit 4 set means rest,
// delay mode 0 is triplets, PCF ids are 1..4, comp id 1 is the master, USRI is 712 bytes.
//
// Bytes the model does not name (reserved bytes, the USRI tail, junk after a string's
// terminator, the version signature) are carried in each chunk's private raw copy and written
// back as read, so `Song.parse` followed by `write` reproduces the input exactly. A field is
// rewritten only when its value differs from what the raw bytes decode to. Unknown chunks
// directly under the `RB40` catalog are kept and written back at the same position.
//
// Round trip and leniency: the reader accepts RB40 items in any order (RBS42.txt line 78),
// non-minimal delta encodings, a TRAK with zero events or a first event after position 0, and
// bytes after the last event of a TRAK (kept in the model). The writer is canonical: the RB40
// order is HEAD, GLOB, USRI, DEVL, TRKL, deltas are minimal. So `write(parse(x)) == x` byte for
// byte for canonical files (all corpus songs are), and any other file is normalized: it
// re-parses to the same model but its bytes change. Unknown chunks inside DEVL or TRKL are an
// error (RBS42.txt fixes their order).

/// An unknown chunk directly under `RB40`, kept as read.
public struct Unknown: Equatable, Sendable {
    /// Index among the RB40 items at which it was found (and is written back).
    public var index: Int
    /// Four bytes.
    public var tag: [UInt8]
    public var body: [UInt8]

    public init(index: Int, tag: [UInt8], body: [UInt8]) {
        self.index = index
        self.tag = tag
        self.body = body
    }
}

public struct Song: Equatable, Sendable {
    public var head: Head
    public var glob: Glob
    public var usri: Usri
    public var mixer: Mixer
    public var delay: Params
    public var pcf: Params
    public var dist: Params
    public var comp: Params
    /// Exactly 2.
    public var tb303: [Tb303]
    public var tr808: Drums
    public var tr909: Drums
    /// By `trackNames`; exactly 9.
    public var tracks: [Track]
    public var unknown: [Unknown]
}

/// lib.rs `is_cat`
func isCat(_ c: RawChunk, _ kind: [UInt8]) -> Bool {
    c.tag == tag("CAT ") && c.body.count >= 4 && Array(c.body[0..<4]) == kind
}

extension Song {
    /// An empty 4.2 song for a writer to fill: every parameter 0, 32 empty patterns of 16 steps
    /// in each pattern device, no automation, the built-in sounds ("Standard ReBirth").
    /// (lib.rs `Song::empty`)
    public static func empty() -> Song {
        func params(_ n: Int) -> Params {
            Params(values: [UInt8](repeating: 0, count: n), raw: [])
        }
        func drums(_ kind: DrumKind) -> Drums {
            Drums(
                kind: kind,
                params: [UInt8](repeating: 0, count: kind.count),
                patterns: (0..<32).map { _ in
                    PatternDrum(
                        shuffle: 0,
                        length: 16,
                        steps: [[UInt8]](
                            repeating: [UInt8](repeating: 0, count: 12), count: 16)
                    )
                },
                raw: []
            )
        }
        func tb303() -> Tb303 {
            Tb303(
                params: [UInt8](repeating: 0, count: 9),
                patterns: (0..<32).map { _ in
                    Pattern303(
                        shuffle: 0,
                        length: 16,
                        steps: [Step303](
                            repeating: Step303(
                                note: 0, slide: 0, accent: 0, up: 0, down: 0, rest: 1,
                                flagsHi: 0),
                            count: 16)
                    )
                },
                raw: []
            )
        }
        let channel = MixChannel(enabled: 1, level: 0, pan: 64, delaySend: 0, dist: 0)
        return Song(
            head: Head(major: 4, minor: 2, revision: 0, copyright: "", raw: []),
            glob: Glob(
                songMode: 0,
                loopOn: 0,
                tempo: 140_000,
                loopStart: 0,
                loopEnd: 4 * 768,
                shuffle: 0,
                modName: "Standard ReBirth",
                modFtp: "",
                modWww: "",
                vintage: 0,
                raw: []
            ),
            usri: Usri(windowTitle: "", text: "", webPage: "", showOnOpen: 0, raw: []),
            mixer: Mixer(
                master: 0, compId: 0, pcfId: 0,
                channels: [MixChannel](repeating: channel, count: 4), raw: []),
            delay: params(delayParams.count),
            pcf: params(pcfParams.count),
            dist: params(distParams.count),
            comp: params(compParams.count),
            tb303: [tb303(), tb303()],
            tr808: drums(.tr808),
            tr909: drums(.tr909),
            tracks: [Track](repeating: Track(), count: 9),
            unknown: []
        )
    }

    /// Reads a song file. (lib.rs `Song::parse`)
    public static func parse(_ data: [UInt8]) throws(SongError) -> Song {
        // Swift only: a file too short for a chunk header is named here as the spec asks ("Not a
        // song file"); lib.rs gives "truncated chunk header".
        if data.count < 8 {
            let found = data.isEmpty ? "an empty file" : "header \"\(tagStr(data))\""
            throw err("file", 0, "not an RB40 song (\(found))")
        }
        let top = try readChunks(data, 0, data.count, "file")
        if top.count != 1 || !isCat(top[0], tag("RB40")) {
            // The error says what was found, as the format spec asks ("Not a song
            // file"); lib.rs says only "not an RB40 song".
            if top.count > 1 && isCat(top[0], tag("RB40")) {
                throw err("file", top[1].start - 8, "not an RB40 song (data after the RB40 catalog)")
            }
            throw err("file", 0, "not an RB40 song (header \(foundHeader(top)))")
        }
        let (start, size) = (top[0].start, top[0].body.count)
        let items = try readChunks(data, start + 4, start + size, "RB40")
        var head: Head?
        var glob: Glob?
        var usri: Usri?
        var devl: RawChunk?
        var trkl: RawChunk?
        var unknown: [Unknown] = []
        for (index, c) in items.enumerated() {
            let dup = err(tagStr(c.tag), c.start - 8, "duplicate chunk")
            if c.tag == tag("HEAD") {
                if head != nil { throw dup }
                head = try Head.parse(c)
            } else if c.tag == tag("GLOB") {
                if glob != nil { throw dup }
                glob = try Glob.parse(c)
            } else if c.tag == tag("USRI") {
                if usri != nil { throw dup }
                usri = try Usri.parse(c)
            } else if isCat(c, tag("DEVL")) {
                if devl != nil { throw dup }
                devl = c
            } else if isCat(c, tag("TRKL")) {
                if trkl != nil { throw dup }
                trkl = c
            } else {
                unknown.append(Unknown(index: index, tag: c.tag, body: c.body))
            }
        }
        func missing(_ n: String) -> SongError {
            SongError(chunk: n, offset: start - 8, msg: "missing chunk")
        }
        guard let head else { throw missing("HEAD") }
        guard let glob else { throw missing("GLOB") }
        guard let usri else { throw missing("USRI") }
        guard let devl else { throw missing("DEVL") }
        guard let trkl else { throw missing("TRKL") }

        let d = try readChunks(data, devl.start + 4, devl.start + devl.body.count, "DEVL")
        let want = ["MIXR", "DELY", "PCF ", "DIST", "COMP", "303 ", "303 ", "808 ", "909 "]
        if d.count != 9 || zip(d, want).contains(where: { $0.tag != Array($1.utf8) }) {
            throw err(
                "DEVL", devl.start - 8,
                "chunks are not MIXR DELY PCF DIST COMP 303 303 808 909 in order")
        }
        let t = try readChunks(data, trkl.start + 4, trkl.start + trkl.body.count, "TRKL")
        if t.count != 9 || t.contains(where: { $0.tag != tag("TRAK") }) {
            throw err("TRKL", trkl.start - 8, "must hold 9 TRAK chunks")
        }
        var tracks: [Track] = []
        for c in t {
            tracks.append(try Track.parse(c))
        }
        return Song(
            head: head,
            glob: glob,
            usri: usri,
            mixer: try Mixer.parse(d[0]),
            delay: try Params.parse("DELY", d[1], 8, delayParams.count),
            pcf: try Params.parse("PCF ", d[2], 12, pcfParams.count),
            dist: try Params.parse("DIST", d[3], 8, distParams.count),
            comp: try Params.parse("COMP", d[4], 8, compParams.count),
            tb303: [try Tb303.parse(d[5]), try Tb303.parse(d[6])],
            tr808: try Drums.parse(.tr808, d[7]),
            tr909: try Drums.parse(.tr909, d[8]),
            tracks: tracks,
            unknown: unknown
        )
    }

    /// Writes the song in the canonical layout. (lib.rs `Song::write`)
    public func write() throws(SongError) -> [UInt8] {
        try checkCount("DEVL", "TB-303s", tb303.count, 2)
        try checkCount("TRKL", "tracks", tracks.count, 9)
        let devl = cat(
            tag("DEVL"),
            [
                chunk(tag("MIXR"), try mixer.build()),
                chunk(tag("DELY"), try delay.build("DELY", 8, delayParams.count)),
                chunk(tag("PCF "), try pcf.build("PCF ", 12, pcfParams.count)),
                chunk(tag("DIST"), try dist.build("DIST", 8, distParams.count)),
                chunk(tag("COMP"), try comp.build("COMP", 8, compParams.count)),
                chunk(tag("303 "), try tb303[0].build()),
                chunk(tag("303 "), try tb303[1].build()),
                chunk(tag("808 "), try tr808.build()),
                chunk(tag("909 "), try tr909.build()),
            ]
        )
        var traks: [[UInt8]] = []
        for t in tracks {
            traks.append(chunk(tag("TRAK"), t.build()))
        }
        let trkl = cat(tag("TRKL"), traks)
        var items: [[UInt8]] = [
            chunk(tag("HEAD"), try head.build()),
            chunk(tag("GLOB"), try glob.build()),
            chunk(tag("USRI"), try usri.build()),
            devl,
            trkl,
        ]
        // Rust's `sort_by_key` is stable: equal indices keep their order.
        let unk = unknown.enumerated().sorted { a, b in
            (a.element.index, a.offset) < (b.element.index, b.offset)
        }
        for (_, u) in unk {
            if u.tag.count != 4 {
                throw err(tagStr(u.tag), 0, "tag of \(u.tag.count) bytes but 4 expected")
            }
            items.insert(chunk(u.tag, u.body), at: min(max(u.index, 0), items.count))
        }
        return cat(tag("RB40"), items)
    }
}

/// The header a file that is not a song begins with, for the error: the first chunk's tag, and
/// for a `CAT ` its kind.
func foundHeader(_ top: [RawChunk]) -> String {
    guard let first = top.first else { return "none" }
    if first.tag == tag("CAT ") && first.body.count >= 4 {
        return "\"CAT \(tagStr(Array(first.body[0..<4])))\""
    }
    return "\"\(tagStr(first.tag))\""
}
