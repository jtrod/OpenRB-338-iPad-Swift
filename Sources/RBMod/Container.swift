// The mod container. Follows crates/rbm/src/lib.rs (`CLEAR`, `Chunk`, `Reader`, `period`,
// `key_need`, `Info`, `Want`, `Walk`, `Walked`, and the container half of `Rbm`).
//
// A mod is an IFF `CAT ` of type `PRBM`: `HEAD`, `EMBF` chunks (a NUL-terminated name, then one
// file) and `INFO`. Every EMBF payload is stored in the clear up to byte 1024 and scrambled from
// there on with a 4096-byte key table (KeyTable.swift). Nothing here traps on malformed input;
// every defect is an `RbmError`.

/// EMBF payload bytes `[0, clear)` are stored as they are; the rest is scrambled.
/// (lib.rs `CLEAR`)
public let clear = 1024

/// One chunk of the CAT. (lib.rs `Chunk`)
public struct Chunk: Equatable, Sendable {
    /// The index among all chunks of the CAT, `HEAD` = 0.
    public var ordinal: Int
    /// Four bytes.
    public var tag: [UInt8]
    /// The absolute file offset of the payload.
    public var offset: Int
    public var size: Int
    /// EMBF only: the embedded file's name.
    public var name: String?
    /// EMBF only: `strlen(name) + 1`, where the file starts in the payload.
    public var nameLen: Int

    /// The DLL's descrambling key, for the 46 slot samples: the low byte of the ordinal
    /// (`sub_41693C` sends the byte `Str[272]`, 0x416A9B).
    public var key: UInt8 {
        UInt8(truncatingIfNeeded: ordinal)  // `as u8`
    }

    /// The exe's descrambling key, for every file it reads itself: the whole u16 ordinal
    /// (`sub_41678A` -> `sub_4148DF`, `and eax, 0FFFFh` at 0x4148F1).
    public var exeKey: UInt16 {
        UInt16(truncatingIfNeeded: ordinal)  // `as u16`
    }

    var isEMBF: Bool { tag == Array("EMBF".utf8) }
}

/// Who reads (and descrambles) an embedded file. (lib.rs `Reader`)
public enum Reader: Equatable, Sendable {
    /// `ReBirth.dll` (`sub_1001A500`), keyed by the ordinal's low byte: the first EMBF of each
    /// of the 46 slot names.
    case dll
    /// `Rebirth.exe` (`sub_41678A`), keyed by the u16 ordinal: every other file.
    case exe

    /// The key this reader descrambles `ordinal` with.
    public func key(_ ordinal: Int) -> UInt16 {
        switch self {
        case .dll: UInt16(UInt8(truncatingIfNeeded: ordinal))
        case .exe: UInt16(truncatingIfNeeded: ordinal)
        }
    }
}

/// The descrambler's period for `key`: `(17 * key) % 0x785 + 123`, 123...2047
/// (DLL 0x100163EF..0x10016404, exe 0x4148EE..0x414905). (lib.rs `period`)
public func period(_ key: UInt16) -> Int {
    (17 * Int(key)) % 0x785 + 123
}

/// The table bytes a payload of `size` bytes needs under `key`: page `key & 1`, from its start,
/// this many bytes (0 for a payload that is not scrambled). (lib.rs `key_need`)
public func keyNeed(_ size: Int, _ key: UInt16) -> (page: Int, count: Int) {
    (Int(key & 1), min(max(size - clear, 0), period(key)))  // `saturating_sub`
}

/// The `INFO` chunk (docs/rbm.md section 2). (lib.rs `Info`)
public struct Info: Equatable, Sendable {
    /// The description shown for the mod.
    public var text: String
    public var ftp: String
    public var web: String
    /// The name in the Mods menu.
    public var name: String
    /// `(major, minor, revision)`; nil when the mod says "the app's version".
    public var version: [UInt8]?

    /// The fields of an `INFO` chunk's body (`infoSize` bytes; nil for another size).
    /// (lib.rs `Info::from_body`)
    public init?(body b: [UInt8]) {
        if b.count != infoSize {
            return nil
        }
        version = b[1073] == 0xBC ? [b[1074], b[1075], b[1076]] : nil
        text = cstrLatin1(b[0..<600])
        ftp = cstrLatin1(b[601..<801])
        web = cstrLatin1(b[802..<1002])
        name = cstrLatin1(b[1003..<1067])
    }
}

/// The size of the `INFO` chunk's body that `Rbm.parse` reads (another size is ignored).
/// (lib.rs `INFO_SIZE`)
public let infoSize = 1280

/// lib.rs `cstr_latin1`
func cstrLatin1(_ b: ArraySlice<UInt8>) -> String {
    let end = b.firstIndex(of: 0) ?? b.endIndex
    var s = String.UnicodeScalarView()
    for c in b[b.startIndex..<end] {
        s.append(Unicode.Scalar(c))
    }
    return String(s)
}

/// lib.rs `be32` (named apart from RBEngine's `be32` of aiff.rs, which tests see too);
/// `at + 4 <= b.count` is the caller's check.
func beU32(_ b: [UInt8], _ at: Int) -> UInt32 {
    UInt32(b[at]) << 24 | UInt32(b[at + 1]) << 16 | UInt32(b[at + 2]) << 8 | UInt32(b[at + 3])
}

/// The bytes a `Walk` needs next. (lib.rs `Want`)
public enum Want: Equatable, Sendable {
    /// `len` bytes at the file offset `at` (all of them: the walk asks only within the file).
    case bytes(at: Int, len: Int)
    /// The walk is over: `Walk.finish` gives its result.
    case done
}

/// How many bytes of an `EMBF` body a `Walk` asks for at a time while it looks for the end of
/// the embedded file's name. (lib.rs `NAME_STEP`)
let nameStep = 256

/// lib.rs `Step`
enum Step {
    case head
    case chunk
    /// An `EMBF` body from `from` on, looking for the NUL that ends the name (`got` so far).
    case name(at: Int, from: Int, end: Int, got: [UInt8], chunk: Chunk)
    /// A 1280-byte `INFO` body.
    case info(end: Int, chunk: Chunk)
    case failed
}

/// What a finished `Walk` found. (lib.rs `Walked`)
public struct Walked: Equatable, Sendable {
    public var chunks: [Chunk]
    public var info: Info?
    public var warnings: [String]
}

/// The checks and the chunk list of `Rbm.parse` for a file of `size` bytes, as a machine that
/// asks for the bytes it needs (`want`) and is given them (`feed`): the CAT header, every chunk
/// header (an overrun fails), the name of every `EMBF` (its NUL-terminated start), every
/// 1280-byte `INFO` body, and no trailing bytes. `Rbm.parse` runs it over the whole file; an app
/// can run it over slices of a file, so a folder of mods is checked without reading the
/// samples. (lib.rs `Walk`)
public struct Walk {
    let size: Int
    var pos: Int
    var step: Step
    var chunks: [Chunk]
    var info: Info?
    var warnings: [String]

    public init(size: Int) {
        self.size = size
        pos = 12
        step = .head
        chunks = []
        info = nil
        warnings = []
    }

    /// The bytes to give `feed` next.
    public func want() -> Want {
        switch step {
        case .head:
            return .bytes(at: 0, len: min(size, 12))
        case .chunk where pos + 8 <= size:
            return .bytes(at: pos, len: 8)
        case .chunk, .failed:
            return .done
        case .name(_, let from, let end, _, _):
            return .bytes(at: from, len: min(end - from, nameStep))
        case .info(let end, _):
            return .bytes(at: end - infoSize, len: infoSize)
        }
    }

    /// Takes the bytes `want` asked for; an error ends the walk.
    public mutating func feed(_ b: [UInt8]) throws(RbmError) {
        let want: Int
        switch self.want() {
        case .bytes(_, let len): want = len
        case .done: throw fmtErr("the walk is over")
        }
        if b.count != want {
            throw fmtErr("\(b.count) bytes given for \(want)")
        }
        let step = self.step
        self.step = .failed
        self.step = try next(step, b)
    }

    mutating func next(_ step: Step, _ b: [UInt8]) throws(RbmError) -> Step {
        switch step {
        case .head:
            if b.count < 12 || Array(b[0..<4]) != Array("CAT ".utf8) {
                throw fmtErr("not an IFF CAT")
            }
            let size = Int(beU32(b, 4))
            if size + 8 != self.size {
                throw fmtErr("CAT size \(size) does not match the file (\(self.size) bytes)")
            }
            if Array(b[8..<12]) != Array("PRBM".utf8) {
                let found = String(decoding: b[8..<12], as: UTF8.self)  // from_utf8_lossy
                warnings.append("CAT type \(found.debugDescription) is not PRBM")
            }
            return .chunk
        case .chunk:
            let pos = self.pos
            let tag = Array(b[0..<4])
            let csize = Int(beU32(b, 4))
            let body = pos + 8
            let end = body + csize
            if end > size {
                throw fmtErr("chunk at \(pos) overruns the file")
            }
            let chunk = Chunk(
                ordinal: chunks.count, tag: tag, offset: body, size: csize, name: nil, nameLen: 0)
            if tag == Array("EMBF".utf8) {
                if csize == 0 {
                    throw fmtErr("EMBF at \(pos) has no file name")
                }
                return .name(at: pos, from: body, end: end, got: [], chunk: chunk)
            }
            if tag == Array("INFO".utf8) && csize == infoSize {
                return .info(end: end, chunk: chunk)
            }
            return done(chunk)
        case .name(let at, let from, let end, var got, var chunk):
            if let nul = b.firstIndex(of: 0) {
                got += b[0..<nul]
                chunk.nameLen = got.count + 1
                chunk.name = cstrLatin1(got[...])
                return done(chunk)
            } else if from + b.count >= end {
                throw fmtErr("EMBF at \(at) has no file name")
            } else {
                got += b
                return .name(at: at, from: from + b.count, end: end, got: got, chunk: chunk)
            }
        case .info(_, let chunk):
            info = Info(body: b)
            return done(chunk)
        case .failed:
            throw fmtErr("the walk failed")
        }
    }

    /// Notes `chunk` and goes on after it (an odd size is padded to an even offset).
    mutating func done(_ chunk: Chunk) -> Step {
        pos = chunk.offset + chunk.size + (chunk.size & 1)
        chunks.append(chunk)
        return .chunk
    }

    /// The result once `want` is `.done`: the trailing bytes check.
    public func finish() throws(RbmError) -> Walked {
        switch step {
        case .chunk where pos == size:
            return Walked(chunks: chunks, info: info, warnings: warnings)
        case .chunk:
            throw fmtErr("trailing bytes at \(pos)")
        default:
            throw fmtErr("the walk is not over")
        }
    }

    /// Runs the walk over `data`, the whole file.
    public static func run(_ data: [UInt8]) throws(RbmError) -> Walked {
        var w = Walk(size: data.count)
        while case .bytes(let at, let len) = w.want() {
            try w.feed(Array(data[at..<(at + len)]))
        }
        return try w.finish()
    }
}

/// A parsed mod. The file bytes are kept; embedded files are descrambled on request.
/// (lib.rs `Rbm`)
public struct Rbm: Sendable {
    let data: [UInt8]
    public let chunks: [Chunk]
    /// The INFO chunk, when the mod has a 1280-byte one.
    public let info: Info?
    /// Problems that did not stop the parse (a CAT type other than `PRBM`).
    public let warnings: [String]

    /// Parses the container (`Walk`). A CAT type other than `PRBM` is accepted, as the
    /// original does, with a warning in `warnings`.
    public static func parse(_ data: [UInt8]) throws(RbmError) -> Rbm {
        let w = try Walk.run(data)
        return Rbm(data: data, chunks: w.chunks, info: w.info, warnings: w.warnings)
    }

    /// The EMBF chunks, in file order.
    public var embedded: [Chunk] {
        chunks.filter(\.isEMBF)
    }

    /// The first EMBF whose name equals `name` ignoring ASCII case (the original's lookup).
    public func find(_ name: String) -> Chunk? {
        embedded.first { c in c.name.map { asciiEqualFold($0, name) } ?? false }
    }
}
