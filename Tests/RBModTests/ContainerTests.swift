// names, the container walk (crates/rbm/tests/walk.rs) and its errors.

import Foundation
import Testing
@testable import RBEngine
@testable import RBMod

@Suite struct NameTests {
    @Test func slotNames() {
        #expect(slotName(1000) == "TR808BD.aif")
        #expect(slotName(1023) == "TR808RS.aif")
        #expect(slotName(1024) == "Startup.aif")
        #expect(slotName(1025) == "TR909bd1.aif")
        #expect(slotName(1045) == "TR909rcy.aif")
        #expect(slotName(999) == nil && slotName(1046) == nil && slotName(0) == nil)
        #expect(isSlotName("tr808bd.AIF"))
        #expect(!isSlotName("TR808BD.aiff"))
        // ASCII folding only, as Rust's eq_ignore_ascii_case: É and é differ
        #expect(asciiEqualFold("ÉA", "Éa") && !asciiEqualFold("É", "é"))
    }

    @Test func periodsAndKeys() {
        let periods = (0...UInt16.max).map(period)
        #expect(periods.min() == 123 && periods.max() == 2047)
        #expect(period(0) == 123 && period(1) == 140)
        #expect(Reader.dll.key(300) == 44 && Reader.exe.key(300) == 300)
        #expect(Reader.dll.key(70_000) == UInt16(70_000 % 256) && Reader.exe.key(70_000) == UInt16(70_000 % 65_536))
        #expect(keyNeed(1024, 5) == (1, 0) && keyNeed(1025, 4) == (0, 1))
        #expect(keyNeed(100_000, 0) == (0, 123))
    }
}

/// The cases of walk.rs `cases`, with whether the old parse fails on them.
func walkCases() -> [(String, [UInt8], Bool)] {
    func info(_ name: String) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: infoSize)
        b.replaceSubrange(0..<4, with: Array("text".utf8))
        b.replaceSubrange(1003..<(1003 + name.utf8.count), with: Array(name.utf8))
        return b
    }
    func embfN(_ name: String, _ len: Int) -> [UInt8] {
        embf(name, (0..<len).map { UInt8(truncatingIfNeeded: $0 * 7 + 1) })
    }
    func fix(_ v: [UInt8]) -> [UInt8] {
        var v = v
        v.replaceSubrange(4..<8, with: be32b(UInt32(v.count - 8)))
        return v
    }
    let head = ("HEAD", [UInt8]([1, 2, 3, 4]))
    let good = catBytes([head, ("EMBF", embfN("Kick.wav", 100_000)), ("EMBF", embfN("Odd.wav", 1001)), ("INFO", info("Good Mod"))])
    var c: [(String, [UInt8], Bool)] = [("valid", good, false), ("empty", [], true), ("short", Array("CAT ".utf8) + [0, 0], true)]
    var v = good
    v[0] = UInt8(ascii: "F")
    c.append(("not a CAT", v, true))
    c.append(("CAT size off by one", good + [0], true))
    c.append(("trailing bytes", fix(good + [1, 2, 3]), true))
    c.append(("trailing chunk header", fix(good + Array("JUNK".utf8)), true))
    v = good
    let at = v.count - (8 + infoSize) + 4
    v.replaceSubrange(at..<(at + 4), with: be32b(UInt32(infoSize + 2)))
    c.append(("chunk overrun", v, true))
    v = good
    v.replaceSubrange(16..<20, with: be32b(UInt32.max))
    c.append(("chunk size huge", v, true))
    c.append(("EMBF without a NUL", catBytes([head, ("EMBF", [UInt8](repeating: UInt8(ascii: "x"), count: 600)), ("INFO", info("Bad"))]), true))
    c.append(("EMBF empty", catBytes([("EMBF", []), ("INFO", info("Bad"))]), true))
    c.append(("EMBF name of 700 bytes", catBytes([("EMBF", embfN(String(repeating: "n", count: 700), 10)), ("INFO", info("Long"))]), false))
    c.append(("EMBF NUL at its last byte", catBytes([("EMBF", [UInt8](repeating: UInt8(ascii: "a"), count: 511) + [0])]), false))
    c.append(("INFO first, two INFOs", catBytes([("INFO", info("First")), ("EMBF", embfN("A.wav", 10)), ("INFO", info("Second"))]), false))
    c.append(("INFO of another size", catBytes([head, ("INFO", [UInt8](repeating: 0, count: infoSize - 1))]), false))
    c.append(("no INFO", catBytes([head]), false))
    c.append(("odd chunk without its pad at the end", fix(Array(catBytes([head, ("ODD ", [1, 2, 3])])[0..<35])), true))
    c.append(("not PRBM", catBytes([head, ("INFO", info("Other"))], kind: "XXXX"), false))
    return c
}

/// The walk fed only the bytes it asks for. Returns the result and the number of bytes read.
/// (walk.rs `lazy`)
func lazy(_ data: [UInt8]) -> (Result<Walked, RbmError>, Int) {
    var w = Walk(size: data.count)
    var read = 0
    while true {
        switch w.want() {
        case .bytes(let at, let len):
            read += len
            do throws(RbmError) {
                try w.feed(Array(data[at..<(at + len)]))
            } catch {
                return (.failure(error), read)
            }
        case .done:
            do throws(RbmError) {
                return (.success(try w.finish()), read)
            } catch {
                return (.failure(error), read)
            }
        }
    }
}

@Suite struct WalkTests {
    @Test func theWalkGivesTheOldParsesVerdicts() {
        for (what, data, fails) in walkCases() {
            let parsed = Result { () throws(RbmError) in try Rbm.parse(data) }
            let (walked, _) = lazy(data)
            switch (parsed, walked) {
            case (.success(let r), .success(let w)):
                #expect(!fails, "\(what)")
                #expect(r.chunks == w.chunks && r.info == w.info && r.warnings == w.warnings, "\(what)")
            case (.failure(let a), .failure(let b)):
                #expect(fails, "\(what)")
                #expect(a == b, "\(what)")
            default:
                Issue.record("\(what): the parse and the lazy walk disagree")
            }
        }
        let byName = Dictionary(uniqueKeysWithValues: walkCases().map { ($0.0, $0.1) })
        let r = try? Rbm.parse(byName["EMBF name of 700 bytes"]!)
        #expect(r?.embedded.first?.name?.count == 700)
        #expect(r?.embedded.first?.nameLen == 701)
        let two = try? Rbm.parse(byName["INFO first, two INFOs"]!)
        #expect(two?.info?.name == "Second")  // the last 1280-byte INFO wins
        #expect((try? Rbm.parse(byName["INFO of another size"]!))?.info == nil)
    }

    /// Spec: "A container of another type".
    @Test func aContainerOfAnotherTypeIsReadWithAWarning() throws {
        let data = walkCases().first { $0.0 == "not PRBM" }!.1
        let r = try Rbm.parse(data)
        #expect(r.warnings == ["CAT type \"XXXX\" is not PRBM"])
        #expect(r.info?.name == "Other")
    }

    /// walk.rs `the_walk_reads_headers_names_and_the_info_only`
    @Test func theWalkReadsHeadersNamesAndTheInfoOnly() throws {
        let data = walkCases()[0].1
        let (walked, read) = lazy(data)
        let w = try walked.get()
        #expect(w.info?.name == "Good Mod")
        #expect(w.chunks.compactMap(\.name) == ["Kick.wav", "Odd.wav"])
        // the CAT header, four chunk headers, two names (a 256-byte step each) and the INFO
        #expect(read == 12 + 4 * 8 + 2 * 256 + infoSize)
        #expect(data.count > 50 * read)
    }

    /// Spec: "Embedded files are found by name without regard to case".
    @Test func findTakesTheFirstOfNamesThatDifferInCase() throws {
        let r = try Rbm.parse(catBytes([("EMBF", embf("tr808bd.AIF", [1])), ("EMBF", embf("TR808BD.aif", [2]))]))
        #expect(r.find("TR808BD.AIF")?.ordinal == 0)
        #expect(r.find("Tr808Bd.Aif")?.name == "tr808bd.AIF")
        #expect(r.find("TR808BD") == nil)
        #expect(r.reader(r.chunks[0]) == .dll && r.reader(r.chunks[1]) == .exe)
    }

    /// The standard mod's chunks and information against the fixture (spec: "The standard
    /// mod's chunks").
    @Test func theStandardModsChunks() throws {
        let r = try Standard.mod()
        let f = standardFixture
        #expect(r.warnings == f["warnings"] as! [String])
        #expect(r.isStandard == f["is_standard"] as! Bool)
        let i = f["info"] as! [String: Any]
        #expect(r.info?.text == i["text"] as? String)
        #expect(r.info?.ftp == i["ftp"] as? String)
        #expect(r.info?.web == i["web"] as? String)
        #expect(r.info?.name == i["name"] as? String)
        #expect(r.info?.version.map { $0.map(Int.init) } == i["version"] as? [Int])
        let chunks = f["chunks"] as! [[String: Any]]
        #expect(r.chunks.count == chunks.count)
        for (c, want) in zip(r.chunks, chunks) {
            #expect(c.ordinal == want["ordinal"] as! Int)
            #expect(String(decoding: c.tag, as: UTF8.self) == want["tag"] as! String)
            #expect(c.offset == want["offset"] as! Int)
            #expect(c.size == want["size"] as! Int)
            #expect(c.name == want["name"] as? String)
            #expect(c.nameLen == want["name_len"] as! Int)
        }
    }
}

@Suite struct ContainerErrorTests {
    func msg(_ d: [UInt8]) -> String {
        modError { () throws(RbmError) in _ = try Rbm.parse(d) }?.description ?? "no error"
    }

    @Test func malformedContainers() {
        let cases = Dictionary(uniqueKeysWithValues: walkCases().map { ($0.0, $0.1) })
        #expect(msg(cases["not a CAT"]!) == "not a ReBirth mod: not an IFF CAT")
        #expect(msg(cases["empty"]!) == "not a ReBirth mod: not an IFF CAT")
        #expect(msg(cases["CAT size off by one"]!).contains("does not match the file"))
        #expect(msg(cases["chunk overrun"]!).contains("overruns the file"))
        #expect(msg(cases["chunk size huge"]!) == "not a ReBirth mod: chunk at 12 overruns the file")
        #expect(msg(cases["EMBF without a NUL"]!) == "not a ReBirth mod: EMBF at 24 has no file name")
        #expect(msg(cases["EMBF empty"]!) == "not a ReBirth mod: EMBF at 12 has no file name")
        #expect(msg(cases["trailing bytes"]!).contains("trailing bytes at"))
    }

    /// Spec: "A truncated mod", plain and with the CAT size patched to the cut.
    @Test func everyTruncationIsAnError() throws {
        let (data, _) = try syntheticMod([("TR808BD.aif", aiff(700, 3)), ("12017.JPG", [UInt8](repeating: 0xFF, count: 1500))])
        var patchedModels = 0
        for n in 0..<data.count {
            #expect(throws: RbmError.self) { try Rbm.parse(Array(data[0..<n])) }
            if n >= 8 {
                var cut = Array(data[0..<n])
                cut.replaceSubrange(4..<8, with: be32b(UInt32(n - 8)))
                if (try? Rbm.parse(cut)) != nil {
                    patchedModels += 1
                }
            }
        }
        // a cut that ends exactly after a chunk is a smaller valid mod; every other is an error
        #expect(patchedModels == 4)  // after the CAT type, HEAD, the first and the second EMBF
    }
}
