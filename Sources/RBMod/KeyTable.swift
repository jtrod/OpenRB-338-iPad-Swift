// The key table and the descrambling. Follows crates/rbm/src/lib.rs (`DAT_HEADER`, `DAT_BODY`,
// `PAGE`, `TABLE_LEN`, `DAT_MAGIC`, `SUM_INIT`, `Rbm::key_sums` .. `Rbm::file_by_name`,
// `KeyTable`, `descramble`, `scramble`) and crates/rbm/src/embedded.rs.
//
// Every EMBF payload is scrambled from byte 1024 on with a 4096-byte key table: two 2048-byte
// pages of the user's `RB20FUL.DAT`, at offsets fixed by the mod's own bytes. A recrypted mod
// steers both pages to one window of 2,047 bytes that this package carries
// (Resources/rb20ful_window.bin), so it needs no key file. Any other mod needs the user's
// `RB20FUL.DAT`, of which only the header and the two pages are read (`KeyTable.read`).

import Foundation
import RBEngine

/// `RB20FUL.DAT`: a 256-byte header, then 2^27 bytes of key material. (lib.rs `DAT_HEADER`)
public let datHeader: UInt64 = 256
/// The size of the key material of `RB20FUL.DAT`. (lib.rs `DAT_BODY`)
public let datBody: UInt64 = 0x800_0000
/// The size of one key page. (lib.rs `PAGE`)
public let page = 2048
/// The size of the key table: two pages. (lib.rs `TABLE_LEN`)
public let tableLen = 2 * page
/// The magic at the start of `RB20FUL.DAT` (big-endian). (lib.rs `DAT_MAGIC`)
public let datMagic: UInt32 = 0x03E1_F11E
/// The initial key sums. (lib.rs `SUM_INIT`)
let sumInit: [UInt32] = [0x2000, 0x3000]

/// The key bytes this package carries. Follows crates/rbm/src/embedded.rs.
public enum EmbeddedKey {
    /// The offset in `RB20FUL.DAT` of the embedded bytes: the start of PBE2.rbm's page 0
    /// (docs/rbm.md 5.3), a page the original already reads for a shipped mod. (`WINDOW`)
    public static let window: UInt64 = 118_280_160
    /// The number of embedded bytes: the longest period of the descrambler. (`WINDOW_LEN`)
    public static let windowLen = 2047
    /// The SHA-256 of the `RB20FUL.DAT` the bytes were taken from (134,217,984 bytes).
    public static let datSHA256 = "62071e999697e7ac49936cf605eb2c888d1097c6c6b85ea10c30429a482f2797"
    /// The SHA-256 of `bytes()`. (`WINDOW_SHA256`)
    public static let windowSHA256 =
        "2c292d920763bc50b058feb019eccc839369528aa92ac4cab3935b8c744956bc"

    static let loaded: Result<[UInt8], RbmError> = {
        guard let url = Bundle.module.url(forResource: "rb20ful_window", withExtension: "bin"),
            let d = try? Data(contentsOf: url), d.count == windowLen
        else {
            return .failure(.resource("rb20ful_window.bin"))
        }
        return .success([UInt8](d))
    }()

    /// `RB20FUL.DAT[window ..< window + windowLen]`. (`WINDOW_BYTES`)
    public static func bytes() throws(RbmError) -> [UInt8] {
        try loaded.get()
    }
}

/// Where `KeyTable.read` takes the bytes of `RB20FUL.DAT` from. (Rust reads through
/// `Read + Seek`.)
public protocol KeySource {
    /// Up to `count` bytes at `offset`: fewer only at the end of the file. Throws on an I/O
    /// error.
    func read(at offset: UInt64, count: Int) throws -> [UInt8]
}

/// `RB20FUL.DAT` as a file.
public struct FileKeySource: KeySource {
    let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func read(at offset: UInt64, count: Int) throws -> [UInt8] {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        try h.seek(toOffset: offset)
        return [UInt8](try h.read(upToCount: count) ?? Data())
    }
}

/// The 4096-byte key table of one mod, or the part of it that is known: `known[j]` bytes from
/// the start of page `j` (2048 for a table read from `RB20FUL.DAT`). (lib.rs `KeyTable`)
public struct KeyTable: Equatable, Sendable {
    var bytes: [UInt8]
    /// The number of bytes known from the start of each page.
    public private(set) var known: [Int]

    /// The table of `rbm` from the bytes this package embeds: a page whose offset is
    /// `EmbeddedKey.window` is known for its first `EmbeddedKey.windowLen` bytes. nil when
    /// neither page is there. Whether it is enough is `Rbm.slotsCovered` / `Rbm.allCovered`.
    /// (lib.rs `KeyTable::embedded`)
    public static func embedded(_ rbm: Rbm) throws(RbmError) -> KeyTable? {
        var t = KeyTable(bytes: [UInt8](repeating: 0, count: tableLen), known: [0, 0])
        for (j, off) in rbm.keyPages().enumerated() where off == EmbeddedKey.window {
            let w = try EmbeddedKey.bytes()
            t.bytes.replaceSubrange((j * page)..<(j * page + EmbeddedKey.windowLen), with: w)
            t.known[j] = EmbeddedKey.windowLen
        }
        return t.known != [0, 0] ? t : nil
    }

    /// The table a recrypted mod is scrambled against: both pages are the embedded window.
    /// (lib.rs `KeyTable::window`)
    static func window() throws(RbmError) -> KeyTable {
        let w = try EmbeddedKey.bytes()
        var t = KeyTable(
            bytes: [UInt8](repeating: 0, count: tableLen), known: [EmbeddedKey.windowLen, EmbeddedKey.windowLen])
        for j in 0..<2 {
            t.bytes.replaceSubrange((j * page)..<(j * page + EmbeddedKey.windowLen), with: w)
        }
        return t
    }

    /// Whether the table holds the bytes a payload of `size` bytes needs under `key`.
    public func covers(_ size: Int, _ key: UInt16) -> Bool {
        let (p, n) = keyNeed(size, key)
        return n <= known[p]
    }

    /// Reads the mod's two pages from `RB20FUL.DAT` (only 256 + 2 * 2048 bytes are read) after
    /// checking the header magic. (lib.rs `KeyTable::read`)
    public static func read(_ rbm: Rbm, from dat: KeySource) throws(RbmError) -> KeyTable {
        let head = try readExact(dat, 0, Int(datHeader))
        if beU32(head, 0) != datMagic {
            throw .keyFile(
                "bad magic, not the ReBirth CD's RB20FUL.DAT (expected 0x03E1F11E)")
        }
        var t: [UInt8] = []
        t.reserveCapacity(tableLen)
        for off in rbm.keyPages() {
            t += try readExact(dat, off, page)
        }
        return KeyTable(bytes: t, known: [page, page])
    }

    /// A table from its 4096 bytes (tests and tools). (lib.rs `KeyTable::from_bytes`)
    public static func fromBytes(_ b: [UInt8]) throws(RbmError) -> KeyTable {
        if b.count != tableLen {
            throw .keyTable
        }
        return KeyTable(bytes: b, known: [page, page])
    }
}

/// `read_exact` with lib.rs `short`: a short read is "the file is too short".
func readExact(_ dat: KeySource, _ at: UInt64, _ n: Int) throws(RbmError) -> [UInt8] {
    let b: [UInt8]
    do {
        b = try dat.read(at: at, count: n)
    } catch {
        throw .io("\(error)")
    }
    if b.count < n {
        throw .keyFile("the file is too short")
    }
    return Array(b[0..<n])
}

/// Undoes the scrambling of one EMBF payload, in place (DLL `sub_100163D0`, exe `sub_4148DF`;
/// `key` is the reader's, `Reader.key`). (lib.rs `descramble`)
func descramble(_ p: inout [UInt8], _ key: UInt16, _ table: [UInt8]) {
    if p.count <= clear {
        return
    }
    let period = period(key)
    let base = Int(key & 1) << 11
    for n in 0..<(p.count - clear) {
        p[clear + n] = p[clear + n] &+ table[base + n % period]
    }
}

/// The inverse of the descrambling (what the mod packer did): the key is the reader's. Only the
/// bytes the payload needs must be known in `table` (else `keyNotCovered`). (lib.rs `scramble`)
public func scramble(_ p: inout [UInt8], _ key: UInt16, _ table: KeyTable) throws(RbmError) {
    if !table.covers(p.count, key) {
        throw .keyNotCovered("")
    }
    if p.count <= clear {
        return
    }
    let period = period(key)
    let base = Int(key & 1) << 11
    for n in 0..<(p.count - clear) {
        p[clear + n] = p[clear + n] &- table.bytes[base + n % period]
    }
}

extension Rbm {
    /// The two u32 sums that pick the key pages. (lib.rs `Rbm::key_sums`)
    public func keySums() -> [UInt32] {
        var acc = sumInit
        for c in embedded {
            let n = min(c.size, clear)
            var buf = [UInt8](repeating: 0x65, count: clear)
            buf.replaceSubrange(0..<n, with: data[c.offset..<(c.offset + n)])
            for j in 0..<2 {
                var s: UInt32 = 0
                for w in 0..<128 {
                    s = s &+ beU32(buf, j * 512 + w * 4)
                }
                acc[j] = acc[j] &+ s
            }
        }
        return acc
    }

    /// The offsets in `RB20FUL.DAT` of the two key pages. (lib.rs `Rbm::key_pages`)
    public func keyPages() -> [UInt64] {
        keySums().map { datHeader + UInt64($0) % (datBody - UInt64(page)) }
    }

    /// Who reads the EMBF `chunk`: the DLL for the first file of each slot name (the lookup of
    /// `sub_416710` takes the first match), the exe for every other file. (lib.rs `Rbm::reader`)
    public func reader(_ chunk: Chunk) -> Reader {
        if let n = chunk.name, isSlotName(n), find(n)?.ordinal == chunk.ordinal {
            return .dll
        }
        return .exe
    }

    /// The key `chunk` is descrambled with, by its reader. (lib.rs `Rbm::chunk_key`)
    public func chunkKey(_ chunk: Chunk) -> UInt16 {
        reader(chunk).key(chunk.ordinal)
    }

    /// The raw (stored) payload of a chunk of this mod. (lib.rs `Rbm::raw_payload`)
    public func rawPayload(_ chunk: Chunk) throws(RbmError) -> [UInt8] {
        guard chunks.indices.contains(chunk.ordinal), chunks[chunk.ordinal] == chunk else {
            throw fmtErr("not a chunk of this mod")
        }
        return Array(data[chunk.offset..<(chunk.offset + chunk.size)])
    }

    /// The descrambled payload of the EMBF `chunk`, its name included. (lib.rs `Rbm::payload`)
    public func payload(_ chunk: Chunk, _ table: KeyTable) throws(RbmError) -> [UInt8] {
        if !chunk.isEMBF || !chunks.indices.contains(chunk.ordinal)
            || chunks[chunk.ordinal] != chunk
        {
            throw fmtErr("not a chunk of this mod")
        }
        let key = chunkKey(chunk)
        if !table.covers(chunk.size, key) {
            throw .keyNotCovered(chunk.name ?? "")
        }
        var p = try rawPayload(chunk)
        descramble(&p, key, table.bytes)
        return p
    }

    /// The descrambled embedded file of `chunk` (without its name). (lib.rs `Rbm::file`)
    public func file(_ chunk: Chunk, _ table: KeyTable) throws(RbmError) -> [UInt8] {
        Array(try payload(chunk, table)[chunk.nameLen...])
    }

    /// Whether `table` holds every byte the 46 slot samples of the mod need.
    /// (lib.rs `Rbm::slots_covered`)
    public func slotsCovered(_ table: KeyTable) -> Bool {
        (firstSampleID...lastSampleID).compactMap { slotName($0).flatMap(find) }
            .allSatisfy { table.covers($0.size, chunkKey($0)) }
    }

    /// Whether `table` holds every byte that every embedded file of the mod needs.
    /// (lib.rs `Rbm::all_covered`)
    public func allCovered(_ table: KeyTable) -> Bool {
        embedded.allSatisfy { table.covers($0.size, chunkKey($0)) }
    }

    /// The descrambled embedded file called `name` (ASCII case-insensitive, first match).
    /// (lib.rs `Rbm::file_by_name`)
    public func fileByName(_ name: String, _ table: KeyTable) throws(RbmError) -> [UInt8] {
        guard let c = find(name) else {
            throw .noSuchFile(name)
        }
        return try file(c, table)
    }

    /// The key table to read this mod with (Swift only): the
    /// embedded table when it covers every file (a recrypted mod, or one with no scrambled
    /// bytes at all); else the pages of `dat` (the user's `RB20FUL.DAT`); else the embedded
    /// table when it covers the 46 slots, as the Rust app accepts a mod (orb-ui session.rs
    /// `mod_file`: its other files then throw `keyNotCovered` when read); else
    /// `keyNotCovered` with the first file the embedded bytes lack.
    public func keyTable(from dat: KeySource?) throws(RbmError) -> KeyTable {
        let t = try KeyTable.embedded(self)
            ?? KeyTable(bytes: [UInt8](repeating: 0, count: tableLen), known: [0, 0])
        if allCovered(t) {
            return t
        }
        if let dat {
            return try KeyTable.read(self, from: dat)
        }
        if t.known != [0, 0] && slotsCovered(t) {
            return t
        }
        let first = embedded.first { !t.covers($0.size, chunkKey($0)) }
        throw .keyNotCovered(first?.name ?? "")
    }
}

/// The URL of a resource of this package (for the tests' checks of the copied files).
func resourceURL(_ name: String, _ ext: String) -> URL? {
    Bundle.module.url(forResource: name, withExtension: ext)
}
