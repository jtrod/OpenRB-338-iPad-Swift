// the key table, the embedded files, and RB20FUL.DAT.

import Foundation
import Testing
@testable import RBEngine
@testable import RBMod

@Suite struct EmbeddedKeyTests {
    @Test func theResourcesAreTheRustRepos() throws {
        #expect(sha256(try EmbeddedKey.bytes()) == EmbeddedKey.windowSHA256)
        let url = try #require(Bundle.module(forRBMod: "Standard", "rbm"))
        #expect(sha256([UInt8](try Data(contentsOf: url))) == "6355b5f14fc2ebfe7ed9e6e42208f97817f96c5e30ed42fdca4205d3cdab5fbe")
    }

    /// the standard mod's sums and pages; both pages are the window.
    @Test func theStandardModsKeyPages() throws {
        let r = try Standard.mod()
        #expect(r.keySums().map(Int.init) == standardFixture["key_sums"] as! [Int])
        #expect(r.keyPages().map(Int.init) == standardFixture["key_pages"] as! [Int])
        #expect(r.keyPages() == [EmbeddedKey.window, EmbeddedKey.window])
        let t = try #require(try KeyTable.embedded(r))
        #expect(t.known == standardFixture["known"] as! [Int])
        #expect(r.allCovered(t) && r.slotsCovered(t))
    }

    /// Spec: "The standard mod's files". Reader, key, and the descrambled file.
    @Test func theStandardModsFiles() throws {
        let r = try Standard.mod()
        let t = try r.keyTable(from: nil)
        let chunks = standardFixture["chunks"] as! [[String: Any]]
        var checked = 0
        for (c, want) in zip(r.chunks, chunks) where c.isEMBF {
            #expect((r.reader(c) == .dll ? "dll" : "exe") == want["reader"] as! String, "\(c.name ?? "")")
            #expect(Int(r.chunkKey(c)) == want["key"] as! Int)
            let f = try r.file(c, t)
            #expect(f.count == want["file_size"] as! Int, "\(c.name ?? "")")
            #expect(sha256(f) == want["file_sha256"] as! String, "\(c.name ?? "")")
            checked += 1
        }
        #expect(checked == 106)
        #expect(throws: RbmError.noSuchFile("nope")) { try r.fileByName("nope", t) }
        // a chunk of another mod is refused
        var other = r.chunks[1]
        other.size += 2
        #expect(throws: RbmError.self) { try r.file(other, t) }
    }

    /// Spec: "A recrypted mod needs no key file".
    @Test func aRecryptedModNeedsNoKeyFile() throws {
        let r = try Standard.mod()
        let dat = VirtualDat()
        let t = try r.keyTable(from: dat)
        #expect(dat.asked == 0)  // the embedded table covers every file: the key file is not read
        let embedded = try KeyTable.embedded(r)
        #expect(t == embedded)
    }
}

@Suite struct SyntheticModTests {
    /// rbm.rs `test_files`
    func testFiles() -> [(String, [UInt8])] {
        [
            ("12017.JPG", [UInt8](repeating: 0xFF, count: 3001)),
            ("tr808bd.AIF", aiff(900, 5)),  // other case, scrambled
            ("TR808SD1.aif", aiff(100, 9)),  // under 1024 bytes: not scrambled
            ("TR909rcy.aif", aiff(1500, 3)),  // scrambled
            ("Startup.aif", aiff(777, 11)),
            ("TR808BD.aif", aiff(600, 99)),  // a second TR808BD: the first wins
            ("Demo.rbs", (0..<2500).map { UInt8(truncatingIfNeeded: $0 * 7) }),
        ]
    }

    /// rbm.rs `synthetic_mod_round_trips`
    @Test func aSyntheticModRoundTrips() throws {
        let files = testFiles()
        let (data, table) = try syntheticMod(files)
        let r = try Rbm.parse(data)
        #expect(r.warnings.isEmpty)
        #expect(r.chunks.count == files.count + 2)
        #expect(r.embedded.count == files.count)
        let i = try #require(r.info)
        #expect(i.name == "Test Mod" && i.text == "hello" && i.ftp == "ftp:" && i.web == "web:")
        #expect(i.version == [1, 2, 3])
        for (k, (n, f)) in files.enumerated() {
            // The second TR808BD.aif (index 5) is shadowed by the first (index 1).
            #expect(try r.fileByName(n, table) == (k == 5 ? files[1].1 : f), "\(n)")
        }
        #expect(try r.fileByName("demo.RBS", table) == files[6].1)
        // The table read back from the same DAT is the same: key pages are a function of the mod.
        #expect(try KeyTable.read(r, from: VirtualDat()) == table)
    }

    /// Spec: "A file of 1,024 bytes or fewer": the stored bytes, and a file of 1,025 bytes.
    @Test func payloadsOf1024And1025Bytes() throws {
        let small = noise(1024 - 6, 1)  // name "a.bin\0" + 1018 bytes = 1024
        let big = noise(1025 - 6, 2)
        let (data, table) = try windowMod([("a.bin", small), ("b.bin", big)])
        let r = try Rbm.parse(data)
        #expect(try r.rawPayload(r.chunks[1]) == embf("a.bin", small))  // stored as it is
        #expect(try r.rawPayload(r.chunks[2]) != embf("b.bin", big))  // its last byte scrambled
        #expect(try r.fileByName("a.bin", table) == small)
        #expect(try r.fileByName("b.bin", table) == big)
        // with no key bytes at all, only the unscrambled file reads
        let zero = KeyTable(bytes: [UInt8](repeating: 0, count: tableLen), known: [0, 0])
        #expect(try r.fileByName("a.bin", zero) == small)
        #expect(throws: RbmError.keyNotCovered("b.bin")) { try r.fileByName("b.bin", zero) }
    }

    /// Spec: "A chunk index of 256 or more": a slot sample keyed by the low byte of its index,
    /// another file by the whole index.
    @Test func chunkIndexesOf256AndMore() throws {
        let sample = aiff(2000, 4)
        let other = noise(3000, 7)
        var chunks: [(String, [UInt8])] = [("HEAD", [UInt8](repeating: 7, count: 256))]
        chunks += [(String, [UInt8])](repeating: ("    ", []), count: 299)  // fillers
        chunks.append(("EMBF", embf("TR808BD.aif", sample)))  // index 300
        chunks.append(("EMBF", embf("12016.jpg", other)))  // index 301
        let table = try KeyTable.window()
        let r = try Rbm.parse(try scrambled(chunks, table))
        let s = try #require(r.find("TR808BD.aif"))
        let o = try #require(r.find("12016.jpg"))
        #expect(s.ordinal == 300 && r.reader(s) == .dll && r.chunkKey(s) == 44)
        #expect(o.ordinal == 301 && r.reader(o) == .exe && r.chunkKey(o) == 301)
        #expect(try r.file(s, table) == sample)
        #expect(try r.file(o, table) == other)
        let l = try r.loadSamples(table, builtin: testBuiltin())
        let want = try Sample(aiff: sample)
        #expect(l.isFromMod(1000) && l.set.get(1000) == want)
    }
}

@Suite struct KeyFileTests {
    /// (spec: "A mod that is not recrypted, with the key file", "Only the pages are
    /// read").
    @Test func aModThatIsNotRecryptedReadsWithTheKeyFile() throws {
        let files: [(String, [UInt8])] = [("TR808BD.aif", aiff(3000, 1)), ("12017.jpg", noise(5000, 3))]
        let (data, _) = try syntheticMod(files)
        let r = try Rbm.parse(data)
        let dat = VirtualDat()
        let t = try r.keyTable(from: dat)
        #expect(dat.asked == 256 + 2 * 2048)
        #expect(t.known == [2048, 2048])
        for (n, f) in files {
            #expect(try r.fileByName(n, t) == f)
        }
    }

    /// Spec: "A mod that is not recrypted, without the key file".
    @Test func withoutTheKeyFileItIsRefused() throws {
        let (data, _) = try syntheticMod([("TR808BD.aif", aiff(3000, 1))])
        let r = try Rbm.parse(data)
        let e = modError { () throws(RbmError) in _ = try r.keyTable(from: nil) }
        #expect(e == .keyNotCovered("TR808BD.aif"))
        #expect(e?.description.contains("RB20FUL.DAT") == true)
        #expect(e?.description.contains("orb mod recrypt") == true)
    }

    /// As the Rust app (orb-ui session.rs `mod_file`): with no key file, a mod whose slots the
    /// embedded bytes cover loads, and only a file they lack is refused. A file is uncovered
    /// only on a page away from the window (the window is as long as the longest period), so
    /// the mod is steered to have page 0 on the window and page 1 elsewhere: `pad.bin`
    /// (ordinal 1, exe key 1: page 1) carries a word that sets the first sum; `TR808BD.aif`
    /// (ordinal 2, DLL key 2: page 0) is the only slot.
    @Test func slotsCoveredIsEnoughWithoutTheKeyFile() throws {
        let sample = aiff(3000, 6)
        var pad = [UInt8](repeating: 0x11, count: 4000)
        func chunks() -> [(String, [UInt8])] {
            [("HEAD", [UInt8](repeating: 7, count: 256)), ("EMBF", embf("pad.bin", pad)),
             ("EMBF", embf("TR808BD.aif", sample)), ("INFO", infoChunk())]
        }
        // the payload's word at bytes 8..<12 is pad[0..<4]: add what the first sum lacks
        let target = UInt32(EmbeddedKey.window - datHeader)
        let sum0 = try Rbm.parse(catBytes(chunks())).keySums()[0]
        let w = beU32(pad, 0) &+ (target &- sum0)
        pad.replaceSubrange(0..<4, with: be32b(w))
        let r = try Rbm.parse(try scrambled(chunks(), try KeyTable.window()))
        #expect(r.keyPages()[0] == EmbeddedKey.window && r.keyPages()[1] != EmbeddedKey.window)
        let t = try r.keyTable(from: nil)
        #expect(t.known == [EmbeddedKey.windowLen, 0])
        #expect(!r.allCovered(t) && r.slotsCovered(t))
        #expect(try r.fileByName("TR808BD.aif", t) == sample)
        #expect(throws: RbmError.keyNotCovered("pad.bin")) { try r.fileByName("pad.bin", t) }
        let l = try r.loadSamples(t, builtin: testBuiltin())
        #expect(l.isFromMod(1000) && !l.isFromMod(1001))
        // with the key file, its pages are read instead
        let dat = VirtualDat()
        _ = try r.keyTable(from: dat)
        #expect(dat.asked == 256 + 2 * 2048)
    }

    /// Spec: "A file that is not the key file", "A key file that is too short".
    @Test func wrongAndShortKeyFiles() throws {
        let r = try Rbm.parse(try syntheticMod([("TR808BD.aif", aiff(3000, 1))]).0)
        let bad = VirtualDat()
        bad.magic = false
        let e = modError { () throws(RbmError) in _ = try KeyTable.read(r, from: bad) }
        #expect(e?.description.contains("bad magic, not the ReBirth CD's RB20FUL.DAT") == true)
        let short = VirtualDat()
        short.len = min(r.keyPages().min()!, 100_000)
        #expect(throws: RbmError.keyFile("the file is too short")) { try KeyTable.read(r, from: short) }
        short.len = 10
        #expect(throws: RbmError.keyFile("the file is too short")) { try KeyTable.read(r, from: short) }
    }

    /// The file source reads what the virtual one gives, from a real file.
    @Test func aKeyFileOnDisk() throws {
        let files: [(String, [UInt8])] = [("TR909bd1.aif", aiff(2500, 2))]
        let (data, _) = try syntheticMod(files)
        let r = try Rbm.parse(data)
        // a sparse file holding the header and the mod's two pages of the virtual key file
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RB20FUL-\(UUID()).DAT")
        defer { try? FileManager.default.removeItem(at: url) }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let h = try FileHandle(forWritingTo: url)
        let v = VirtualDat()
        for (off, n) in [(UInt64(0), 256)] + r.keyPages().map({ ($0, 2048) }) {
            try h.seek(toOffset: off)
            h.write(Data(try v.read(at: off, count: n)))
        }
        try h.close()
        let t = try r.keyTable(from: FileKeySource(url: url))
        #expect(try r.fileByName("TR909bd1.aif", t) == files[0].1)
        let e = modError { () throws(RbmError) in
            _ = try KeyTable.read(r, from: FileKeySource(url: url.appendingPathExtension("missing")))
        }
        if case .io = e {} else { Issue.record("\(String(describing: e))") }
    }
}

extension Bundle {
    /// A resource of RBMod's bundle (the tests' own `Bundle.module` is RBModTests').
    static func module(forRBMod name: String, _ ext: String) -> URL? {
        RBMod.resourceURL(name, ext)
    }
}
