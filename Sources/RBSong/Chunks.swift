// The chunks of a song. Follows crates/rbs/src/lib.rs, section "chunks": `Head`, `Glob`,
// `Usri`, `MixChannel`, `Mixer`, `Params`, `Step303`, `Pattern303`, `Tb303`, `PatternDrum`,
// `DrumKind`, `Drums`, each with its `parse` and `build`.
//
// Each chunk keeps a raw copy of the bytes it was read from. `build` starts from that copy and
// writes the named fields over it, so bytes the model does not name are written back as read.
// Rust's fixed-size arrays (`[u8; 9]`, `[Step303; 16]`, ...) are Swift arrays here; `build`
// checks their lengths and throws where Rust's types make the check unnecessary.

public struct Head: Equatable, Sendable {
    public var major: UInt8
    public var minor: UInt8
    /// HEAD byte 7. Rebirth.exe compares the whole version (major, minor, revision): its "4.0"
    /// and "4.1" paths need exactly revision 0 (docs/song_load.md section 2).
    public var revision: UInt8
    public var copyright: String
    var raw: [UInt8]

    public static let size = 256

    public var version: String {
        "\(major).\(minor)"
    }

    static func parse(_ c: RawChunk) throws(SongError) -> Head {
        try checkSize("HEAD", c.start, c.body, size)
        let r = ByteReader(c.body, chunk: "HEAD", base: c.start)
        return Head(
            major: try r.u8(5),
            minor: try r.u8(6),
            revision: try r.u8(7),
            copyright: try r.z(9, 129),
            raw: c.body
        )
    }

    func build() throws(SongError) -> [UInt8] {
        var raw: [UInt8]
        if self.raw.isEmpty {
            raw = [0x5b, 0x54, 0x5b, 0x54, 0xbc, 4, 2, 0, 0]
            raw += [UInt8](repeating: 0, count: Head.size - raw.count)
        } else {
            raw = self.raw
        }
        raw[5] = major
        raw[6] = minor
        raw[7] = revision
        try putZ(&raw, 9, 129, copyright, "HEAD")
        return raw
    }
}

public struct Glob: Equatable, Sendable {
    /// 0 pattern mode, 1 song mode.
    public var songMode: UInt8
    public var loopOn: UInt8
    /// BPM * 1000.
    public var tempo: UInt32
    /// Bar * 768.
    public var loopStart: UInt32
    public var loopEnd: UInt32
    public var shuffle: UInt8
    public var modName: String
    public var modFtp: String
    public var modWww: String
    /// 0 ReBirth 2.0 sound, 1 vintage sound.
    public var vintage: UInt8
    var raw: [UInt8]

    public static let size = 512

    static func parse(_ c: RawChunk) throws(SongError) -> Glob {
        try checkSize("GLOB", c.start, c.body, size)
        let r = ByteReader(c.body, chunk: "GLOB", base: c.start)
        return Glob(
            songMode: try r.u8(0),
            loopOn: try r.u8(1),
            tempo: try r.u32(2),
            loopStart: try r.u32(6),
            loopEnd: try r.u32(10),
            shuffle: try r.u8(14),
            modName: try r.z(15, 65),
            modFtp: try r.z(80, 201),
            modWww: try r.z(281, 201),
            vintage: try r.u8(482),
            raw: c.body
        )
    }

    func build() throws(SongError) -> [UInt8] {
        var r = rawOr(raw, Glob.size)
        r[0] = songMode
        r[1] = loopOn
        r.replaceSubrange(2..<6, with: tempo.bigEndianBytes)
        r.replaceSubrange(6..<10, with: loopStart.bigEndianBytes)
        r.replaceSubrange(10..<14, with: loopEnd.bigEndianBytes)
        r[14] = shuffle
        try putZ(&r, 15, 65, modName, "GLOB")
        try putZ(&r, 80, 201, modFtp, "GLOB")
        try putZ(&r, 281, 201, modWww, "GLOB")
        r[482] = vintage
        return r
    }
}

public struct Usri: Equatable, Sendable {
    public var windowTitle: String
    /// 0x0d is a newline.
    public var text: String
    public var webPage: String
    public var showOnOpen: UInt8
    /// Real files hold 712 bytes (RBS42.txt says 512); bytes 544.. are junk the engine ignores.
    var raw: [UInt8]

    public static let size = 712

    static func parse(_ c: RawChunk) throws(SongError) -> Usri {
        try checkSize("USRI", c.start, c.body, size)
        let r = ByteReader(c.body, chunk: "USRI", base: c.start)
        return Usri(
            windowTitle: try r.z(0, 41),
            text: try r.z(41, 401),
            webPage: try r.z(442, 101),
            showOnOpen: try r.u8(543),
            raw: c.body
        )
    }

    func build() throws(SongError) -> [UInt8] {
        var r = rawOr(raw, Usri.size)
        try putZ(&r, 0, 41, windowTitle, "USRI")
        try putZ(&r, 41, 401, text, "USRI")
        try putZ(&r, 442, 101, webPage, "USRI")
        r[543] = showOnOpen
        return r
    }
}

public struct MixChannel: Equatable, Sendable {
    public var enabled: UInt8
    public var level: UInt8
    public var pan: UInt8
    public var delaySend: UInt8
    /// Distortion insert on/off.
    public var dist: UInt8

    public init(enabled: UInt8, level: UInt8, pan: UInt8, delaySend: UInt8, dist: UInt8) {
        self.enabled = enabled
        self.level = level
        self.pan = pan
        self.delaySend = delaySend
        self.dist = dist
    }
}

public struct Mixer: Equatable, Sendable {
    public var master: UInt8
    /// 0 off, 1 master, 2..5 = channel 0..3.
    public var compId: UInt8
    /// 0 off, 1..4 = channel 0..3.
    public var pcfId: UInt8
    /// Exactly 4.
    public var channels: [MixChannel]
    var raw: [UInt8]

    public static let size = 64

    static func parse(_ c: RawChunk) throws(SongError) -> Mixer {
        try checkSize("MIXR", c.start, c.body, size)
        let r = ByteReader(c.body, chunk: "MIXR", base: c.start)
        func ch(_ i: Int) throws(SongError) -> MixChannel {
            let o = 16 + 12 * i
            return MixChannel(
                enabled: try r.u8(o),
                level: try r.u8(o + 1),
                pan: try r.u8(o + 2),
                delaySend: try r.u8(o + 3),
                dist: try r.u8(o + 4)
            )
        }
        return Mixer(
            master: try r.u8(0),
            compId: try r.u8(1),
            pcfId: try r.u8(2),
            channels: [try ch(0), try ch(1), try ch(2), try ch(3)],
            raw: c.body
        )
    }

    /// The 64-byte MIXR body as it is written. A version 4.0 file stores 7-byte channels at the
    /// same offsets (16 + 12 * channel), whose bytes 5 and 6 (PCF and compressor flags) only
    /// this gives access to (docs/song_load.md section 4.1).
    public func bytes() throws(SongError) -> [UInt8] {
        try build()
    }

    func build() throws(SongError) -> [UInt8] {
        try checkCount("MIXR", "channels", channels.count, 4)
        var r = rawOr(raw, Mixer.size)
        r[0] = master
        r[1] = compId
        r[2] = pcfId
        for (i, c) in channels.enumerated() {
            let o = 16 + 12 * i
            r.replaceSubrange(
                o..<(o + 5), with: [c.enabled, c.level, c.pan, c.delaySend, c.dist])
        }
        return r
    }
}

/// A plain parameter chunk (DELY, PCF, DIST, COMP): one byte per parameter, in the order of the
/// matching `*Params` name table.
public struct Params: Equatable, Sendable {
    public var values: [UInt8]
    var raw: [UInt8]

    static func parse(_ name: String, _ c: RawChunk, _ size: Int, _ count: Int) throws(SongError)
        -> Params
    {
        try checkSize(name, c.start, c.body, size)
        let r = ByteReader(c.body, chunk: name, base: c.start)
        return Params(values: try r.bytes(0, count), raw: c.body)
    }

    func build(_ name: String, _ size: Int, _ count: Int) throws(SongError) -> [UInt8] {
        if values.count != count {
            throw err(name, 0, "\(values.count) values but \(count) expected")
        }
        var r = rawOr(raw, size)
        r.replaceSubrange(0..<count, with: values)
        return r
    }
}

public struct Step303: Equatable, Sendable {
    /// 0..12.
    public var note: UInt8
    /// Flags bit 0.
    public var slide: UInt8
    /// Bit 1.
    public var accent: UInt8
    /// Bit 2 (transpose up).
    public var up: UInt8
    /// Bit 3 (transpose down).
    public var down: UInt8
    /// Bit 4: SET = rest (docs/song_load.md 4.6).
    public var rest: UInt8
    /// Bits 5..7, unused by the original.
    public var flagsHi: UInt8

    public init(
        note: UInt8, slide: UInt8, accent: UInt8, up: UInt8, down: UInt8, rest: UInt8,
        flagsHi: UInt8
    ) {
        self.note = note
        self.slide = slide
        self.accent = accent
        self.up = up
        self.down = down
        self.rest = rest
        self.flagsHi = flagsHi
    }
}

public struct Pattern303: Equatable, Sendable {
    public var shuffle: UInt8
    public var length: UInt8
    /// Exactly 16.
    public var steps: [Step303]

    public init(shuffle: UInt8, length: UInt8, steps: [Step303]) {
        self.shuffle = shuffle
        self.length = length
        self.steps = steps
    }
}

public struct Tb303: Equatable, Sendable {
    /// Indexed as `tb303Params`; exactly 9.
    public var params: [UInt8]
    /// Exactly 32.
    public var patterns: [Pattern303]
    var raw: [UInt8]

    public static let size = 1097

    static func parse(_ c: RawChunk) throws(SongError) -> Tb303 {
        try checkSize("303 ", c.start, c.body, size)
        let r = ByteReader(c.body, chunk: "303 ", base: c.start)
        var patterns: [Pattern303] = []
        for p in 0..<32 {
            let o = 9 + 34 * p
            var steps: [Step303] = []
            for s in 0..<16 {
                let note = try r.u8(o + 2 + 2 * s)
                let fl = try r.u8(o + 3 + 2 * s)
                steps.append(
                    Step303(
                        note: note,
                        slide: fl & 1,
                        accent: (fl >> 1) & 1,
                        up: (fl >> 2) & 1,
                        down: (fl >> 3) & 1,
                        rest: (fl >> 4) & 1,
                        flagsHi: fl >> 5
                    ))
            }
            patterns.append(
                Pattern303(shuffle: try r.u8(o), length: try r.u8(o + 1), steps: steps))
        }
        return Tb303(params: try r.bytes(0, 9), patterns: patterns, raw: c.body)
    }

    func build() throws(SongError) -> [UInt8] {
        if patterns.count != 32 {
            throw err("303 ", 0, "must hold exactly 32 patterns")
        }
        try checkCount("303 ", "parameters", params.count, 9)
        var r = rawOr(raw, Tb303.size)
        r.replaceSubrange(0..<9, with: params)
        for (p, pat) in patterns.enumerated() {
            let o = 9 + 34 * p
            r[o] = pat.shuffle
            r[o + 1] = pat.length
            try checkCount("303 ", "steps", pat.steps.count, 16)
            for (s, st) in pat.steps.enumerated() {
                if st.flagsHi > 7 {
                    throw err("303 ", 0, "flags_hi above 7")
                }
                r[o + 2 + 2 * s] = st.note
                r[o + 3 + 2 * s] =
                    st.slide
                    | st.accent << 1
                    | st.up << 2
                    | st.down << 3
                    | st.rest << 4
                    | st.flagsHi << 5
            }
        }
        return r
    }
}

public struct PatternDrum: Equatable, Sendable {
    public var shuffle: UInt8
    public var length: UInt8
    /// `steps[s][i]`, i over `tr808Columns` / `tr909Columns`; exactly 16 rows of 12.
    public var steps: [[UInt8]]

    public init(shuffle: UInt8, length: UInt8, steps: [[UInt8]]) {
        self.shuffle = shuffle
        self.length = length
        self.steps = steps
    }
}

public enum DrumKind: Equatable, Sendable {
    case tr808
    case tr909

    public var size: Int {
        switch self {
        case .tr808: 6238
        case .tr909: 6239
        }
    }
    var base: Int {
        switch self {
        case .tr808: 30
        case .tr909: 31
        }
    }
    var count: Int {
        switch self {
        case .tr808: tr808Params.count
        case .tr909: tr909Params.count
        }
    }
    var name: String {
        switch self {
        case .tr808: "808 "
        case .tr909: "909 "
        }
    }
}

/// TR-808 (6238 bytes) or TR-909 (6239 bytes).
public struct Drums: Equatable, Sendable {
    /// Fixed when read: the raw copy has this kind's size, so a changed kind would write
    /// past it. (lib.rs has it `pub`; a `let` here keeps `build` from trapping.)
    public let kind: DrumKind
    /// Indexed as `tr808Params` / `tr909Params`.
    public var params: [UInt8]
    /// Exactly 32.
    public var patterns: [PatternDrum]
    var raw: [UInt8]

    static func parse(_ kind: DrumKind, _ c: RawChunk) throws(SongError) -> Drums {
        try checkSize(kind.name, c.start, c.body, kind.size)
        let r = ByteReader(c.body, chunk: kind.name, base: c.start)
        var patterns: [PatternDrum] = []
        for p in 0..<32 {
            let o = kind.base + 194 * p
            var steps: [[UInt8]] = []
            for s in 0..<16 {
                steps.append(try r.bytes(o + 2 + 12 * s, 12))
            }
            patterns.append(
                PatternDrum(shuffle: try r.u8(o), length: try r.u8(o + 1), steps: steps))
        }
        return Drums(
            kind: kind, params: try r.bytes(0, kind.count), patterns: patterns, raw: c.body)
    }

    func build() throws(SongError) -> [UInt8] {
        let name = kind.name
        if patterns.count != 32 {
            throw err(name, 0, "must hold exactly 32 patterns")
        }
        if params.count != kind.count {
            throw err(name, 0, "wrong parameter count")
        }
        var r = rawOr(raw, kind.size)
        r.replaceSubrange(0..<params.count, with: params)
        for (p, pat) in patterns.enumerated() {
            let o = kind.base + 194 * p
            r[o] = pat.shuffle
            r[o + 1] = pat.length
            try checkCount(name, "steps", pat.steps.count, 16)
            for (s, st) in pat.steps.enumerated() {
                try checkCount(name, "columns", st.count, 12)
                r.replaceSubrange((o + 2 + 12 * s)..<(o + 14 + 12 * s), with: st)
            }
        }
        return r
    }
}
