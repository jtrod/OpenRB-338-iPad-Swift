// Test support. The synthetic mods and the virtual key file follow crates/rbm/tests/rbm.rs and
// walk.rs (`VirtualDat`, `aiff`, `chunk`, `embf`, `cat`, `info_chunk`, `synthetic_mod`,
// `noise`, `noise_aiff`); the fixture is Fixtures/mod-models/Standard.json (Fixtures/README.md).

import CryptoKit
import Foundation
@testable import RBEngine
@testable import RBMod

let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func sha256(_ b: [UInt8]) -> String {
    SHA256.hash(data: b).map { String(format: "%02x", $0) }.joined()
}

/// The SHA-256 of a sample's audio (frames only) as little-endian 16-bit integers, as the
/// fixture has it.
func audioSHA(_ s: Sample) -> String {
    var b: [UInt8] = []
    b.reserveCapacity(2 * s.frames)
    for v in s.audio {
        let u = UInt16(bitPattern: v)
        b.append(UInt8(truncatingIfNeeded: u))
        b.append(UInt8(truncatingIfNeeded: u >> 8))
    }
    return sha256(b)
}

nonisolated(unsafe) let standardFixture: [String: Any] = {
    let d = try! Data(contentsOf: repoRoot.appendingPathComponent("Fixtures/mod-models/Standard.json"))
    return try! JSONSerialization.jsonObject(with: d) as! [String: Any]
}()

func be32b(_ v: UInt32) -> [UInt8] {
    [UInt8(v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]
}

/// A stand-in RB20FUL.DAT of the right size whose bytes are a function of the offset. It counts
/// the bytes it is asked for. (rbm.rs `VirtualDat`)
final class VirtualDat: KeySource, @unchecked Sendable {
    var magic = true
    var len: UInt64 = datHeader + datBody
    var asked = 0

    func byte(_ off: UInt64) -> UInt8 {
        if off < 4 && magic {
            return be32b(datMagic)[Int(off)]
        }
        let x = (off &* 0x9E37_79B9_7F4A_7C15) ^ (off >> 5)
        return UInt8(truncatingIfNeeded: x >> 29)
    }

    func read(at offset: UInt64, count: Int) throws -> [UInt8] {
        asked += count
        let n = Int(min(UInt64(count), len > offset ? len - offset : 0))
        return (0..<n).map { byte(offset + UInt64($0)) }
    }
}

/// A mono 16-bit AIFF of `frames` frames. (rbm.rs `aiff`)
func aiff(_ frames: Int, _ seed: Int16) -> [UInt8] {
    var d = Array("FORM".utf8) + be32b(UInt32(4 + 8 + 18 + 8 + 8 + 2 * frames)) + Array("AIFFCOMM".utf8)
    d += be32b(18) + [0, 1] + be32b(UInt32(frames)) + [0, 16]
    d += [0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0]  // 44100 Hz, 80-bit extended
    d += Array("SSND".utf8) + be32b(UInt32(8 + 2 * frames)) + [UInt8](repeating: 0, count: 8)
    for i in 0..<frames {
        let v = UInt16(bitPattern: Int16(truncatingIfNeeded: i) &* 31 &+ seed)
        d += [UInt8(v >> 8), UInt8(truncatingIfNeeded: v)]
    }
    return d
}

/// One IFF chunk with its pad byte. (rbm.rs `chunk`)
func chunkBytes(_ tag: String, _ payload: [UInt8]) -> [UInt8] {
    var v = Array(tag.utf8) + be32b(UInt32(payload.count)) + payload
    if payload.count & 1 == 1 {
        v.append(0)
    }
    return v
}

/// rbm.rs `embf`
func embf(_ name: String, _ file: [UInt8]) -> [UInt8] {
    Array(name.utf8) + [0] + file
}

/// A `CAT ` of `kind` holding `chunks` (tag, payload). (rbm.rs `cat`)
func catBytes(_ chunks: [(String, [UInt8])], kind: String = "PRBM") -> [UInt8] {
    var b = Array("CAT ".utf8) + [0, 0, 0, 0] + Array(kind.utf8)
    for (t, p) in chunks {
        b += chunkBytes(t, p)
    }
    b.replaceSubrange(4..<8, with: be32b(UInt32(b.count - 8)))
    return b
}

/// rbm.rs `info_chunk`
func infoChunk(name: String = "Test Mod") -> [UInt8] {
    var i = [UInt8](repeating: 0, count: 1280)
    i.replaceSubrange(0..<5, with: Array("hello".utf8))
    i.replaceSubrange(601..<605, with: Array("ftp:".utf8))
    i.replaceSubrange(802..<806, with: Array("web:".utf8))
    i.replaceSubrange(1003..<(1003 + name.utf8.count), with: Array(name.utf8))
    i.replaceSubrange(1073..<1077, with: [0xBC, 1, 2, 3])
    return i
}

/// The chunks of a mod holding `files` (EMBF name, content), HEAD first and INFO last.
func modChunks(_ files: [(String, [UInt8])]) -> [(String, [UInt8])] {
    [("HEAD", [UInt8](repeating: 7, count: 256))] + files.map { ("EMBF", embf($0.0, $0.1)) }
        + [("INFO", infoChunk())]
}

/// The mod of `chunks` with every EMBF scrambled against `table` under its reader's key.
func scrambled(_ chunks: [(String, [UInt8])], _ table: KeyTable) throws -> [UInt8] {
    let clearMod = try Rbm.parse(catBytes(chunks))
    var out = chunks
    for c in clearMod.embedded {
        try scramble(&out[c.ordinal].1, clearMod.chunkKey(c), table)
    }
    return catBytes(out)
}

/// The mod that holds `files`, scrambled with the virtual key file's pages for it, and that
/// table. (rbm.rs `synthetic_mod`)
func syntheticMod(_ files: [(String, [UInt8])]) throws -> ([UInt8], KeyTable) {
    let chunks = modChunks(files)
    let table = try KeyTable.read(try Rbm.parse(catBytes(chunks)), from: VirtualDat())
    return (try scrambled(chunks, table), table)
}

/// The mod that holds `files`, scrambled against the embedded window on both pages (as a
/// recrypted mod's files are; its key sums do not point at the window, so the table is given
/// explicitly).
func windowMod(_ files: [(String, [UInt8])]) throws -> ([UInt8], KeyTable) {
    let table = try KeyTable.window()
    return (try scrambled(modChunks(files), table), table)
}

/// A built-in set whose samples are told apart by their value. (rbm.rs `builtin`)
func testBuiltin() -> SampleSet {
    try! SampleSet((0..<46).map { Sample(audio: [Int16](repeating: Int16($0) + 1, count: 7)) })
}

/// Pseudo-random bytes (an LCG), the stand-in for a file descrambled with a wrong key.
/// (rbm.rs `noise`)
func noise(_ n: Int, _ seed: UInt64) -> [UInt8] {
    var x = seed
    return (0..<n).map { _ in
        x = x &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return UInt8(truncatingIfNeeded: x >> 33)
    }
}

/// An AIFF of `frames` frames of noise. (rbm.rs `noise_aiff`)
func noiseAiff(_ frames: Int, _ seed: UInt64) -> [UInt8] {
    var d = Array(aiff(0, 0)[0..<54])
    d += noise(2 * frames, seed)
    d.replaceSubrange(4..<8, with: be32b(UInt32(d.count - 8)))
    d.replaceSubrange(22..<26, with: be32b(UInt32(frames)))
    d.replaceSubrange(42..<46, with: be32b(UInt32(8 + 2 * frames)))
    return d
}

func modError(_ f: () throws(RbmError) -> Void) -> RbmError? {
    do throws(RbmError) {
        try f()
        return nil
    } catch {
        return error
    }
}
