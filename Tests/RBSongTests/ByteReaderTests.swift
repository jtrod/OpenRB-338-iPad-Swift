// the byte reader and the IFF chunk walk (crates/rbs/src/lib.rs `read_chunks`).

import Testing
@testable import RBSong

@Suite struct ByteReaderTests {
    @Test func bigEndianReads() throws {
        let r = ByteReader([0x12, 0x34, 0x56, 0x78, 0x9a], chunk: "TEST", base: 100)
        #expect(try r.u8(0) == 0x12)
        #expect(try r.u8(4) == 0x9a)
        #expect(try r.u32(0) == 0x1234_5678)
        #expect(try r.u32(1) == 0x3456_789a)
        #expect(try r.bytes(3, 2) == [0x78, 0x9a])
        #expect(try r.bytes(5, 0) == [])
    }

    @Test func zeroTerminatedLatin1() throws {
        let r = ByteReader([0x41, 0xe9, 0, 0x42, 0x43, 0x44], chunk: "TEST", base: 0)
        #expect(try r.z(0, 6) == "A\u{e9}")
        #expect(try r.z(3, 3) == "BCD")  // no terminator: the whole field
    }

    @Test func aReadPastTheEndThrows() {
        let r = ByteReader([1, 2, 3], chunk: "TEST", base: 100)
        #expect(throws: SongError.self) { try r.u8(3) }
        #expect(throws: SongError.self) { try r.u8(-1) }
        #expect(throws: SongError.self) { try r.u32(0) }
        #expect(throws: SongError.self) { try r.bytes(2, 2) }
        #expect(throws: SongError.self) { try r.bytes(0, Int.max) }
        do {
            _ = try r.u32(1)
            Issue.record("no error")
        } catch {
            #expect(error.chunk == "TEST")
            #expect(error.offset == 101)  // absolute
        }
    }

    @Test func chunksAreSplitWithTheirPadByte() throws {
        // "AAAA" of 3 bytes and its pad byte, then "BBBB" of 2 bytes
        let data: [UInt8] = Array("AAAA".utf8) + [0, 0, 0, 3, 1, 2, 3, 0]
            + Array("BBBB".utf8) + [0, 0, 0, 2, 4, 5]
        let c = try readChunks(data, 0, data.count, "file")
        #expect(c.map(\.tag) == [Array("AAAA".utf8), Array("BBBB".utf8)])
        #expect(c.map(\.start) == [8, 20])
        #expect(c.map(\.body) == [[1, 2, 3], [4, 5]])
        #expect(chunk(c[0].tag, c[0].body) + chunk(c[1].tag, c[1].body) == data)
    }

    @Test func aChunkLongerThanItsParentIsAnError() {
        let data: [UInt8] = Array("AAAA".utf8) + [0, 0, 0, 9, 1, 2, 3, 4]
        #expect(throws: SongError(chunk: "AAAA", offset: 0, msg: "chunk of 9 bytes overruns its parent")) {
            try readChunks(data, 0, data.count, "file")
        }
        // the same chunk read within a parent that ends before it
        let ok: [UInt8] = Array("AAAA".utf8) + [0, 0, 0, 2, 1, 2]
        #expect(throws: SongError.self) { try readChunks(ok, 0, ok.count - 1, "file") }
        // a size near 2^32
        let huge: [UInt8] = Array("AAAA".utf8) + [0xff, 0xff, 0xff, 0xff]
        #expect(throws: SongError.self) { try readChunks(huge, 0, huge.count, "file") }
    }

    @Test func truncatedHeaderAndBadPadAreErrors() {
        let short: [UInt8] = Array("AAAA".utf8) + [0, 0]
        #expect(throws: SongError(chunk: "file", offset: 0, msg: "truncated chunk header")) {
            try readChunks(short, 0, short.count, "file")
        }
        let noPad: [UInt8] = Array("AAAA".utf8) + [0, 0, 0, 1, 7]
        #expect(throws: SongError(chunk: "AAAA", offset: 9, msg: "missing pad byte")) {
            try readChunks(noPad, 0, noPad.count, "file")
        }
        let badPad: [UInt8] = Array("AAAA".utf8) + [0, 0, 0, 1, 7, 1]
        #expect(throws: SongError(chunk: "AAAA", offset: 9, msg: "nonzero pad byte")) {
            try readChunks(badPad, 0, badPad.count, "file")
        }
    }

    /// lib.rs tests `error_tags_are_trimmed_and_escaped`
    @Test func errorTagsAreTrimmedAndEscaped() {
        #expect(tagStr(Array("PCF ".utf8)) == "PCF")
        #expect(tagStr([0xff, UInt8(ascii: "A"), 0, UInt8(ascii: " ")]) == "\\xffA\\x00")
        #expect(err("303 ", 7, "x").chunk == "303")
    }
}
