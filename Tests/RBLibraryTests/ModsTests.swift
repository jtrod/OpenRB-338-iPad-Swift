// the tests of crates/orb-cli/src/mods.rs ported by name (except
// `the_mod_option_overrides_the_songs_name`, the command line's `--mod`), on mods built in the
// tests, and the task's cases: a file that is no mod, and the top level only.

import Foundation
import Testing
@testable import RBLibrary

/// A mod with no files whose INFO menu name is `name`. (mods.rs `empty_mod`)
func emptyMod(_ name: String) -> [UInt8] {
    var b = Array("CAT ".utf8) + [0, 0, 0, 0] + Array("PRBM".utf8)
    b += Array("INFO".utf8) + [0, 0, 0x05, 0x00]  // 1280
    var info = [UInt8](repeating: 0, count: 1280)
    // INFO text is Latin-1
    let latin1 = name.unicodeScalars.map { UInt8($0.value) }
    info.replaceSubrange(1003..<(1003 + latin1.count), with: latin1)
    b += info
    let size = UInt32(b.count - 8)
    b.replaceSubrange(4..<8, with: [UInt8(size >> 24), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)])
    return b
}

/// A fresh temporary folder.
func tempDir() throws -> URL {
    let d = FileManager.default.temporaryDirectory
        .appendingPathComponent("rb-mods-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

func put(_ d: URL, _ name: String, _ bytes: [UInt8]) throws {
    let u = d.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(bytes).write(to: u)
}

func found(_ d: URL, _ want: String) throws -> String? {
    try findInDir(d, want)?.lastPathComponent
}

@Suite struct ModsTests {
    @Test func byteOrderComparesFileNameBytes() {
        let v = ["axiom(b3).rbm", "b.rbm", "AXIOM.rbm", "alpha3.rbm", "Alpha2.rbm"]
            .map { URL(fileURLWithPath: "/m/\($0)") }
            .sorted(by: byteOrder)
        #expect(v.map(\.lastPathComponent) == ["AXIOM.rbm", "Alpha2.rbm", "alpha3.rbm", "axiom(b3).rbm", "b.rbm"])
        // no Unicode folding: 'É' (C3 89) sorts before 'é' (C3 A9)
        #expect(byteOrder(URL(fileURLWithPath: "/m/\u{C9}.rbm"), URL(fileURLWithPath: "/m/\u{E9}.rbm")))
        #expect(!byteOrder(URL(fileURLWithPath: "/m/\u{E9}.rbm"), URL(fileURLWithPath: "/m/\u{C9}.rbm")))
    }

    @Test func theFirstFileByBytesOwnsADuplicatedName() throws {
        let d = try tempDir()
        try put(d, "AXIOM.rbm", emptyMod("AXIOM"))
        try put(d, "axiom(b3).rbm", emptyMod("AXIOM"))
        #expect(try found(d, "AXIOM") == "AXIOM.rbm")
        // also when the song's name differs in case
        #expect(try found(d, "Axiom") == "AXIOM.rbm")
        // INFO names that differ only in ASCII case are the same name
        try put(d, "Aa.rbm", emptyMod("Dup"))
        try put(d, "Ab.rbm", emptyMod("DUP"))
        #expect(try found(d, "dup") == "Aa.rbm")
    }

    @Test func aPreferredFileWinsWhenItIsThere() throws {
        let d = try tempDir()
        try put(d, "AXIOM.rbm", emptyMod("AXIOM"))
        try put(d, "axiom(b3).rbm", emptyMod("AXIOM"))
        try put(d, "other.rbm", emptyMod("Other"))
        func get(_ pref: String?) throws -> String? {
            try findPreferring(d, "AXIOM", pref)?.lastPathComponent
        }
        #expect(try get("axiom(b3).rbm") == "axiom(b3).rbm")
        // a missing file, or one of another name, falls back to the default
        #expect(try get("gone.rbm") == "AXIOM.rbm")
        #expect(try get("other.rbm") == "AXIOM.rbm")
        #expect(try get(nil) == "AXIOM.rbm")
    }

    @Test func aNameMatchesIgnoringAsciiCase() throws {
        let d = try tempDir()
        try put(d, "Omega.rbm", emptyMod("Omega"))
        for want in ["Omega", "omega", "OMEGA"] {
            #expect(try found(d, want) == "Omega.rbm", "\(want)")
        }
        #expect(try found(d, "Omega2") == nil)
    }

    @Test func aFileNameDoesNotMatch() throws {
        let d = try tempDir()
        try put(d, "PBE2.rbm", emptyMod("Bass Machine"))
        for want in ["PBE2", "pbe2", "PBE2.rbm", "pbe2.RBM"] {
            #expect(try found(d, want) == nil, "\(want)")
        }
        #expect(try found(d, "bass machine") != nil)
    }

    @Test func aNonAsciiLetterComparesExactly() throws {
        #expect(!namesMatch("çoNaNbox 2.0", "ÇoNaNbox 2.0"))
        #expect(namesMatch("çoNaNbox 2.0", "çONanBOX 2.0"))
        let d = try tempDir()
        try put(d, "c.rbm", emptyMod("çoNaNbox 2.0"))
        #expect(try found(d, "ÇoNaNbox 2.0") == nil)
        #expect(try found(d, "çonanbox 2.0") != nil)
    }

    @Test func aFileThatIsNoModMatchesNothing() throws {
        let d = try tempDir()
        try put(d, "Omega.rbm", Array("not a mod at all".utf8))
        try put(d, "Cut.rbm", Array(emptyMod("Omega").prefix(600)))
        #expect(try scan(d).map { $0.name == nil } == [true, true])
        #expect(try found(d, "Omega") == nil)
        // a mod in another case of extension is found
        try put(d, "Real.RBM", emptyMod("Omega"))
        #expect(try found(d, "omega") == "Real.RBM")
    }

    @Test func onlyTheTopLevelIsSearched() throws {
        let d = try tempDir()
        try put(d, "Pack/Deep.rbm", emptyMod("Deep"))
        try put(d, "Deep.txt", emptyMod("Deep"))
        #expect(try found(d, "Deep") == nil)
        #expect(try scan(d).isEmpty)
    }

    @Test func aMissingFolderIsAnError() {
        #expect(throws: ModFolderError.self) {
            try scan(URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
        }
    }
}
