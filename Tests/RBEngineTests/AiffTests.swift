// the AIFF reader. Ports the tests of crates/orb-engine/src/samples/aiff.rs.

import Testing
@testable import RBEngine
import RBTestKit

func be(_ v: UInt32) -> [UInt8] {
    [UInt8(v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]
}

func be(_ v: UInt16) -> [UInt8] {
    [UInt8(v >> 8), UInt8(truncatingIfNeeded: v)]
}

func be(_ v: Int16) -> [UInt8] {
    be(UInt16(bitPattern: v))
}

let rate44100: [UInt8] = [0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0]

func ext(_ exp: UInt16, _ mant: UInt64) -> [UInt8] {
    be(exp) + (0..<8).map { UInt8(truncatingIfNeeded: mant >> (56 - 8 * UInt64($0))) }
}

/// A mono 16-bit AIFF of `frames` samples whose FORM and SSND sizes claim only `claimed`.
func staleSizes(_ frames: Int, _ claimed: Int) -> [UInt8] {
    var d = Array("FORM".utf8)
    d += be(UInt32(4 + 8 + 18 + 8 + 8 + 2 * claimed))
    d += Array("AIFFCOMM".utf8)
    d += be(UInt32(18))
    d += be(UInt16(1))
    d += be(UInt32(frames))
    d += be(UInt16(16))
    d += rate44100
    d += Array("SSND".utf8)
    d += be(UInt32(8 + 2 * claimed))
    d += [UInt8](repeating: 0, count: 8)
    for i in 0..<frames {
        d += be(Int16(i) &* 3 &- 100)
    }
    return d
}

/// The COMM body of a mono 16-bit 44100 Hz file of `frames` frames.
func comm(_ frames: UInt32) -> [UInt8] {
    be(UInt16(1)) + be(frames) + be(UInt16(16)) + rate44100
}

/// The SSND body (offset 0, block size 0) holding `frames` samples 1, 2, 3...
func ssnd(_ frames: Int16) -> [UInt8] {
    var s = [UInt8](repeating: 0, count: 8)
    for i in 1...frames {
        s += be(i)
    }
    return s
}

/// FORM AIFF with `chunks` (id, declared size, body, a pad byte after an odd body), then `tail`;
/// the FORM size covers the whole file.
func file(_ chunks: [(String, UInt32, [UInt8])], _ tail: [UInt8] = []) -> [UInt8] {
    var d = Array("FORM".utf8) + [0, 0, 0, 0] + Array("AIFF".utf8)
    for (id, size, body) in chunks {
        d += Array(id.utf8)
        d += be(size)
        d += body
        if body.count % 2 == 1 {
            d.append(0)
        }
    }
    d += tail
    d.replaceSubrange(4..<8, with: be(UInt32(d.count - 8)))
    return d
}

func message(_ d: [UInt8]) -> String {
    do {
        _ = try parseAiff(d)
        return "no error"
    } catch {
        return error.description
    }
}

@Suite struct AiffTests {
    @Test func theAudioIsReadPastAStaleSSNDSize() throws {
        // sub_10002FC4 reads 2 * frames bytes after the SSND header whatever the chunk says
        let s = try parseAiff(staleSizes(100, 60))
        #expect(s.count == 100 + samplePadding)
        #expect(s[99] == 99 * 3 - 100)
        // a file that really ends early is still an error
        var d = staleSizes(100, 60)
        d.removeLast(2)
        #expect(throws: SampleError.self) { try parseAiff(d) }
    }

    @Test func junkAfterSSNDIsNeverRead() throws {
        // Black_Steel.rbm, Black_Steel_2.rbm, O.S.C.rbm: the SSND size leaves out the 8-byte
        // header, so the audio ends 8 bytes past it and those 8 bytes (audio) would be taken for
        // a chunk header with a huge size. The walk stops at SSND and never reads them.
        let (c, s) = (comm(10), ssnd(10))
        let short = UInt32(s.count - 8)
        var d = file([("COMM", 18, c), ("SSND", short, s)])
        let tail = Array(d[(d.count - 8)...])
        #expect(Int(be32(tail, 4)) > d.count)
        #expect(Array(try parseAiff(d)[0..<10]) == [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])

        // mellow.rbm: COMM, INST, a correct SSND, then 20 stray bytes inside the FORM.
        let inst = [UInt8](repeating: 0, count: 20)
        let stray = [UInt8](repeating: 0xA5, count: 20)
        d = file([("COMM", 18, c), ("INST", 20, inst), ("SSND", UInt32(s.count), s)], stray)
        let out = try parseAiff(d)
        #expect(Array(out[0..<10]) == [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
        #expect(out[10...].allSatisfy { $0 == 0 })

        // SSND before COMM, junk last: each search starts from the file's start.
        d = file([("SSND", UInt32(s.count), s), ("COMM", 18, c)], stray)
        #expect(Array(try parseAiff(d)[0..<2]) == [1, 2])
    }

    @Test func aJunkChunkBeforeSSND() throws {
        let (c, s) = (comm(4), ssnd(4))
        // A chunk whose size runs past the FORM's end: the walk gives up, SSND is missing
        // (the DLL throws at 0x10003018).
        var d = file([("COMM", 18, c), ("JUNK", 0x7000_0000, []), ("SSND", 16, s)])
        #expect(message(d).contains("missing SSND"))
        // COMM is still found when the junk follows it, and missing when the junk precedes it.
        d = file([("JUNK", 0x7000_0000, []), ("COMM", 18, c), ("SSND", 16, s)])
        #expect(message(d).contains("missing COMM"))

        // A size that wraps the position below 0: pos + 8 is negative, so the DLL goes on and
        // reads before the buffer; this reader rejects the file.
        d = file([("COMM", 18, c), ("JUNK", 0xFFFF_0000, []), ("SSND", 16, s)])
        #expect(message(d).contains("outside the file"))

        // A FORM size past the end of the file lets the walk read past it (out of bounds in
        // the DLL); this reader rejects the file.
        d = file([("COMM", 18, c), ("JUNK", 100, []), ("SSND", 16, s)])
        d.replaceSubrange(4..<8, with: be(UInt32(1000)))
        #expect(message(d).contains("outside the file"))

        // A size of -8 leaves the position where it is: the DLL loops forever.
        d = file([("COMM", 18, c), ("JUNK", 0xFFFF_FFF8, []), ("SSND", 16, s)])
        #expect(message(d).contains("never ends"))

        // A damaged chunk whose size lands on SSND's header (here an odd size, padded): found.
        d = file([("COMM", 18, c), ("JUNK", 7, [UInt8](repeating: 0, count: 8)), ("SSND", 16, s)])
        #expect(Array(try parseAiff(d)[0..<4]) == [1, 2, 3, 4])
    }

    @Test func theWalkBoundsAndTheFormHeader() throws {
        let (c, s) = (comm(1), ssnd(1))
        // A chunk header is read only when it ends before the FORM's end (signed `jge`): an
        // SSND of size 0 whose header ends exactly at the FORM's end is not found.
        var d = file([("COMM", 18, c), ("SSND", 0, [])])
        #expect(message(d).contains("missing SSND"))
        // The first header (at 12) is read whatever the FORM size: a FORM of size 4 still
        // finds a COMM there (and then misses SSND, which the bound excludes).
        d.replaceSubrange(4..<8, with: be(UInt32(4)))
        #expect(message(d).contains("missing SSND"))
        d.replaceSubrange(4..<8, with: be(UInt32(3)))
        #expect(message(d).contains("FORM size"))

        // The FORM type is never compared (sub_100054D4): an AIFC form type is read the same.
        d = file([("COMM", 18, c), ("SSND", 10, s)])
        d.replaceSubrange(8..<12, with: Array("AIFC".utf8))
        #expect(try parseAiff(d)[0] == 1)

        // A negative SSND offset is not skipped (0x10003033 `jle`).
        var neg = s
        neg.replaceSubrange(0..<4, with: be(UInt32(bitPattern: -4)))
        d = file([("COMM", 18, c), ("SSND", 10, neg)])
        #expect(try parseAiff(d)[0] == 1)
    }

    @Test func ratesTheDLLSeesAsZero() {
        #expect(rateIsZero([UInt8](repeating: 0, count: 10)))
        #expect(!rateIsZero(rate44100))  // 44100 Hz
        #expect(!rateIsZero(ext(0x3FFF, 1 << 63)))  // 1 Hz is the smallest accepted
        #expect(rateIsZero(ext(0x3FFE, 1 << 63)))  // 0.5 Hz truncates to 0
        #expect(!rateIsZero(ext(0x3FFF, 0xFFC0_0000_0000_0000)))  // 1.999 Hz truncates to 1
        #expect(rateIsZero(ext(0x3FFF + 32, 1 << 63)))  // 2^32 has zero low 32 bits
        #expect(rateIsZero(ext(0x7FFF, 1 << 63)))  // infinity: the integer indefinite
    }

    // Swift only: the cases Rust's slices would panic on must be errors here.

    @Test func channelZeroOfAStereoFile() throws {
        var c = comm(3)
        c.replaceSubrange(0..<2, with: be(UInt16(2)))
        let audio: [Int16] = [1, -1, 2, -2, 3, -3]
        let s = [UInt8](repeating: 0, count: 8) + audio.flatMap { be($0) }
        #expect(Array(try parseAiff(file([("COMM", 18, c), ("SSND", UInt32(s.count), s)]))[0..<3]) == [1, 2, 3])
    }

    @Test func malformedFilesAreErrors() {
        #expect(message([]).contains("no FORM header"))
        #expect(message(Array("FORM".utf8)).contains("no FORM header"))
        var c = comm(4)
        c.replaceSubrange(6..<8, with: be(UInt16(8)))
        #expect(message(file([("COMM", 18, c), ("SSND", 16, ssnd(4))])).contains("8 bits"))
        c = comm(4)
        c.replaceSubrange(6..<8, with: be(UInt16(40)))
        #expect(message(file([("COMM", 18, c), ("SSND", 16, ssnd(4))])).contains("COMM chunk is invalid"))
        // a huge SSND offset, and a frame count that overflows nothing but needs more bytes
        var s = ssnd(4)
        s.replaceSubrange(0..<4, with: be(UInt32(0x7FFF_FFFF)))
        #expect(message(file([("COMM", 18, comm(4)), ("SSND", 16, s)])).contains("offset is past"))
        #expect(message(file([("COMM", 18, comm(0xFFFF_FFFF)), ("SSND", 16, ssnd(4))])).contains("bytes of audio"))
        // every truncation of a valid file is an error or a sample, never a crash
        let d = file([("COMM", 18, comm(10)), ("SSND", 28, ssnd(10))])
        for n in 0..<d.count {
            _ = try? parseAiff(Array(d[0..<n]))
        }
    }
}
