// rbplay's arguments and the opening of its files. Its
// play loop needs the Mac's output and is checked by hand (`swift run -c release rbplay ...`).

#if os(macOS)
import Foundation
import Testing
@testable import rbplay
@testable import RBEngine
@testable import RBPlayer
@testable import RBMod
import RBTestKit

private func be32(_ v: UInt32) -> [UInt8] {
    [UInt8(v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8),
     UInt8(truncatingIfNeeded: v)]
}

/// A mono 16-bit AIFF of `frames` frames (as RBModTests' `aiff`).
private func aiff(_ frames: Int) -> [UInt8] {
    var d = Array("FORM".utf8) + be32(UInt32(4 + 8 + 18 + 8 + 8 + 2 * frames)) + Array("AIFFCOMM".utf8)
    d += be32(18) + [0, 1] + be32(UInt32(frames)) + [0, 16]
    d += [0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0]
    d += Array("SSND".utf8) + be32(UInt32(8 + 2 * frames)) + [UInt8](repeating: 0, count: 8)
    for i in 0..<frames {
        let v = UInt16(bitPattern: Int16(truncatingIfNeeded: i) &* 31)
        d += [UInt8(v >> 8), UInt8(truncatingIfNeeded: v)]
    }
    return d
}

/// A mod holding one 808 bass drum, whose key bytes the package does not carry (a mod that is
/// not recrypted; as RBModTests' `modChunks` and `catBytes`).
private func unrecryptedMod() -> [UInt8] {
    var info = [UInt8](repeating: 0, count: 1280)
    info.replaceSubrange(1003..<1011, with: Array("Test Mod".utf8))
    let chunks: [(String, [UInt8])] = [
        ("HEAD", [UInt8](repeating: 7, count: 256)),
        ("EMBF", Array("TR808BD.aif".utf8) + [0] + aiff(3000)),
        ("INFO", info),
    ]
    var b = Array("CAT ".utf8) + [0, 0, 0, 0] + Array("PRBM".utf8)
    for (t, p) in chunks {
        b += Array(t.utf8) + be32(UInt32(p.count)) + p + (p.count & 1 == 1 ? [0] : [])
    }
    b.replaceSubrange(4..<8, with: be32(UInt32(b.count - 8)))
    return b
}

/// A key file's bytes, a function of the offset with the magic first, recording what is read
/// (as RBModTests' `VirtualDat`).
private final class RecordingDat: KeySource {
    var reads: [(UInt64, [UInt8])] = []

    func read(at offset: UInt64, count: Int) throws -> [UInt8] {
        let b = (0..<count).map { i -> UInt8 in
            let off = offset + UInt64(i)
            if off < 4 {
                return be32(datMagic)[Int(off)]
            }
            let x = (off &* 0x9E37_79B9_7F4A_7C15) ^ (off >> 5)
            return UInt8(truncatingIfNeeded: x >> 29)
        }
        reads.append((offset, b))
        return b
    }
}

/// The mod of `unrecryptedMod()` scrambled against the pages of a key file, and that key file
/// on disk: sparse, as long as `RB20FUL.DAT`, holding only the header and the two pages read.
private func scrambledModAndKeyFile() throws -> (mod: String, key: String) {
    let clear = unrecryptedMod()
    let clearMod = try Rbm.parse(clear)
    let dat = RecordingDat()
    let table = try KeyTable.read(clearMod, from: dat)
    var bytes = clear
    for c in clearMod.embedded {
        var payload = Array(bytes[c.offset..<(c.offset + c.size)])
        try scramble(&payload, clearMod.chunkKey(c), table)
        bytes.replaceSubrange(c.offset..<(c.offset + c.size), with: payload)
    }
    let key = try tempFile("RB20FUL.DAT", [])
    let h = try FileHandle(forWritingTo: URL(fileURLWithPath: key))
    try h.truncate(atOffset: datHeader + datBody)
    for (off, b) in dat.reads {
        try h.seek(toOffset: off)
        try h.write(contentsOf: Data(b))
    }
    try h.close()
    return (try tempFile("m.rbm", bytes), key)
}

/// `bytes` written to a new file in the temporary folder; its path.
private func tempFile(_ name: String, _ bytes: [UInt8]) throws -> String {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("rbplay-\(UUID().uuidString)-\(name)")
    try Data(bytes).write(to: url)
    return url.path
}

private func error(_ f: () throws(RbplayError) -> Void) -> String? {
    do {
        try f()
        return nil
    } catch {
        return error.description
    }
}

@Suite struct RbplayTests {
    @Test func theArguments() throws {
        #expect(try parseArguments(["a.rbs"]) == Options(song: "a.rbs", mod: nil, key: nil))
        #expect(try parseArguments(["--mod", "m.rbm", "a.rbs", "--key", "RB20FUL.DAT"])
            == Options(song: "a.rbs", mod: "m.rbm", key: "RB20FUL.DAT"))
        // no song, two songs, an unknown option, an option without its file, --key alone
        for bad in [[], ["a.rbs", "b.rbs"], ["-x", "a.rbs"], ["a.rbs", "--mod"],
                    ["a.rbs", "--key", "k"], ["--help"]] {
            let e = error { () throws(RbplayError) in _ = try parseArguments(bad) }
            #expect(e?.contains("usage: rbplay") == true, "\(bad)")
        }
    }

    @Test func aFileThatIsNotASong() throws {
        let path = try tempFile("x.rbs", Array("not a song at all".utf8))
        let e = error { () throws(RbplayError) in _ = try openSong(path) }
        #expect(e?.hasPrefix(path + ": ") == true)
        let missing = error { () throws(RbplayError) in _ = try openSong(path + ".none") }
        #expect(missing?.hasPrefix(path + ".none: ") == true)
        // run reports it with exit status 1
        #expect(run([path]) == 1)
    }

    /// A mod that is not recrypted, without its key file: the error names both fixes; with a
    /// file that is not RB20FUL.DAT, the error says so.
    @Test func aModThatIsNotRecrypted() throws {
        let mod = try tempFile("m.rbm", unrecryptedMod())
        let e = try #require(error { () throws(RbplayError) in _ = try openMod(mod, key: nil) })
        #expect(e.hasPrefix(mod + ": "))
        #expect(e.contains("RB20FUL.DAT") && e.contains("orb mod recrypt"))
        // run reports it with exit status 1, before the output starts
        let song = engineRepoRoot.appendingPathComponent(corpusEntry("diag", "full_mix").song).path
        #expect(run([song, "--mod", mod]) == 1)
        let notKey = try tempFile("k.dat", [UInt8](repeating: 1, count: 300))
        let k = try #require(error { () throws(RbplayError) in _ = try openMod(mod, key: notKey) })
        #expect(k.contains("bad magic"))
    }

    /// Spec "A mod that is not recrypted" (with the key file the user names): the mod is read
    /// with that key file, and its sample replaces the built-in one.
    @Test func aModThatIsNotRecryptedWithItsKeyFile() throws {
        let (mod, key) = try scrambledModAndKeyFile()
        let e = error { () throws(RbplayError) in _ = try openMod(mod, key: nil) }
        #expect(e?.contains("orb mod recrypt") == true)
        var set: SampleSet?
        #expect(error { () throws(RbplayError) in set = try openMod(mod, key: key) } == nil)
        let bd = try #require(set).get(1000)
        #expect(Array(bd.audio.prefix(3000)) == (0..<3000).map { Int16(truncatingIfNeeded: $0) &* 31 })
        #expect(bd != kit.get(1000))
    }

    @Test func aCorpusSongOpens() throws {
        let e = corpusEntry("diag", "full_mix")
        let opened = try openSong(engineRepoRoot.appendingPathComponent(e.song).path)
        #expect(opened.modName == "Standard ReBirth")
    }

    /// A song with its loop off stops by itself at its end, bar 999 (tick 767231), and the play
    /// loop's rule then ends: started near the end, so as not to play half an hour.
    @Test func theSongEndsThePlayLoop() throws {
        let (p, a) = Player.make(Tables(), kit)
        try p.load(corpusSong(corpusEntry("diag", "303_accent0")), samples: kit)
        for c: Command in [.songMode(true), .loopOn(false), .locate(767_231 - 4 * 768), .play] {
            #expect(p.send(c) == nil)
        }
        var buf = [Int16](repeating: 0, count: 2 * callFramesDefault)
        var started = false
        var ended = false
        for _ in 0..<2000 where !ended {
            a.renderI16(&buf)
            p.collectGarbage()
            ended = stoppedByItself(p.snapshot().playing, &started)
        }
        #expect(ended)
        #expect(p.snapshot().tick == 0)
    }

    @Test func thePositionLine() {
        #expect(positionLine(0) == "bar 1 beat 1")
        #expect(positionLine(768 + 2 * 192 + 5) == "bar 2 beat 3")
        #expect(positionLine(-1) == "bar 1 beat 1")
    }
}
#endif
