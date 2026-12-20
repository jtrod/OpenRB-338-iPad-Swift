// malformed files are errors, never crashes (spec: "Malformed files are errors").

import Testing
@testable import RBSong

@Suite struct ErrorTests {
    /// Spec: "Not a song file". The error names the header that was found.
    @Test func aWrongHeaderIsNamed() throws {
        var bad = try silent()
        bad[0] = UInt8(ascii: "X")
        #expect(throws: SongError(chunk: "file", offset: 0, msg: "not an RB40 song (header \"XAT\")")) {
            try Song.parse(bad)
        }
        bad = try silent()
        bad.replaceSubrange(8..<12, with: Array("RB39".utf8))
        #expect(throws: SongError(chunk: "file", offset: 0, msg: "not an RB40 song (header \"CAT RB39\")")) {
            try Song.parse(bad)
        }
        // a file of another kind whose second word overruns: the error names its tag
        let png: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0x0d]
        do {
            _ = try Song.parse(png)
            Issue.record("no error")
        } catch {
            #expect(error.chunk == "\\x89PNG")
            #expect(error.description.contains("PNG"))
        }
        // files too short for a chunk header
        #expect(throws: SongError(chunk: "file", offset: 0, msg: "not an RB40 song (an empty file)")) {
            try Song.parse([])
        }
        #expect(throws: SongError(chunk: "file", offset: 0, msg: "not an RB40 song (header \"CAT \\x00\\x00\")")) {
            try Song.parse(Array("CAT ".utf8) + [0, 0])
        }
        #expect(throws: SongError(chunk: "file", offset: 0, msg: "not an RB40 song (header \"hello\")")) {
            try Song.parse(Array("hello".utf8))
        }
        // a song followed by more data
        let more = try silent() + chunk(Array("XTRA".utf8), [1, 2])
        #expect(throws: SongError(chunk: "file", offset: 16840, msg: "not an RB40 song (data after the RB40 catalog)")) {
            try Song.parse(more)
        }
    }

    /// Spec: "An unknown chunk inside the device or track list".
    @Test func anUnknownChunkInDEVLIsAnError() throws {
        var bad = try silent()
        let i = try #require(find(bad, "PCF "))
        bad.replaceSubrange(i..<(i + 4), with: Array("XXXX".utf8))
        #expect(throws: SongError(chunk: "DEVL", offset: devlOffset(bad), msg: "chunks are not MIXR DELY PCF DIST COMP 303 303 808 909 in order")) {
            try Song.parse(bad)
        }
    }

    @Test func anUnknownChunkInTRKLIsAnError() throws {
        var bad = try silent()
        let i = try #require(find(bad, "TRAK"))
        bad.replaceSubrange(i..<(i + 4), with: Array("XXXX".utf8))
        do {
            _ = try Song.parse(bad)
            Issue.record("no error")
        } catch {
            #expect(error.chunk == "TRKL")
            #expect(error.msg == "must hold 9 TRAK chunks")
        }
    }

    @Test func duplicateAndMissingItemsAreErrors() throws {
        let it = try items(try silent()).map { $0.1 }
        #expect(throws: SongError.self) { try Song.parse(assemble(it + [it[1]])) }  // two GLOBs
        do {
            _ = try Song.parse(assemble(Array(it.dropFirst())))
            Issue.record("no error")
        } catch {
            #expect(error.chunk == "HEAD")
            #expect(error.msg == "missing chunk")
        }
    }

    /// Spec: "A truncated file". Every length shorter than the file, for three corpus songs
    /// (the smallest shape, an edited one and the largest).
    @Test(arguments: [silentName, "edit_init/init_loop", "shipped/Mutilated Species II"])
    func everyTruncationIsAnErrorOrAModel(_ name: String) throws {
        let data = try songBytes(name)
        var errors = 0
        for n in 0..<data.count {
            do {
                _ = try Song.parse(Array(data[0..<n]))
            } catch {
                errors += 1
                #expect(!error.chunk.isEmpty, "\(error)")
            }
        }
        // a song cut anywhere loses the end of the RB40 catalog, so every length is an error
        #expect(errors == data.count)
    }

    /// The same cuts with the outer catalog's size patched to the cut, so that the walk goes
    /// on into the items and fails (or not) inside them.
    @Test(arguments: [silentName, "edit_init/init_loop", "shipped/Mutilated Species II"])
    func everyTruncationInsideTheCatalog(_ name: String) throws {
        let data = try songBytes(name)
        var models = 0
        for n in 12..<data.count {
            var cut = Array(data[0..<n])
            cut.replaceSubrange(4..<8, with: UInt32(n - 8).bigEndianBytes)
            if (n - 8) & 1 == 1 {
                cut.append(0)  // the pad byte, so the walk goes on into the items
            }
            do {
                _ = try Song.parse(cut)
                models += 1
            } catch {
                #expect(!error.chunk.isEmpty, "\(error)")
            }
        }
        // the cuts that end exactly after an unknown-free item list still lack TRKL's end
        #expect(models == 0)
    }

    /// The Rust corpus test's case: cut 5 bytes short, the error names a chunk.
    @Test func cutFiveBytesShort() throws {
        let data = try silent()
        do {
            _ = try Song.parse(Array(data.dropLast(5)))
            Issue.record("no error")
        } catch {
            #expect(!error.chunk.isEmpty)
        }
    }
}

func find(_ data: [UInt8], _ tag: String) -> Int? {
    let t = Array(tag.utf8)
    return (0...(data.count - t.count)).first { Array(data[$0..<($0 + t.count)]) == t }
}

/// The file offset of the DEVL catalog's header (its `CAT `).
func devlOffset(_ data: [UInt8]) -> Int {
    find(data, "DEVL")! - 8
}
