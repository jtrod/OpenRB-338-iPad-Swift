// The 1.x reader's tests, ported by name from crates/rbs/src/rb1x.rs `mod tests`, and the
// truncation test of (spec rb1x-songs: "A truncated file").

import Foundation
import Testing
@testable import RBSong

@Suite struct RB1xTests {
    func block() -> Block1x {
        var b = [UInt8](repeating: 0, count: blockLen1x)
        b.replaceSubrange(0..<5, with: [0xBC, 3, 1, 0, 0])
        b.replaceSubrange(5..<9, with: Array("TinY".utf8))
        for i in 9..<blockLen1x {
            b[i] = UInt8(i * 37 % 251)
        }
        return Block1x(bytes: b)
    }

    @Test func sysexRoundTrip() throws {
        let b = block()
        let sx = b.encode()
        #expect(sx.count == 7 + 2341 * 8 + 1)
        #expect(try Block1x.decode(sx) == b)
    }

    @Test func badSysexHeaderIsAnError() {
        var sx = block().encode()
        sx[5] = 0
        #expect(throws: SongError.self) { try Block1x.decode(sx) }
        #expect(throws: SongError.self) { try Block1x.decode([0, 0]) }
    }

    @Test func midiRoundTripAndRunningStatus() throws {
        let s = Song1x(
            format: 1,
            division: 32,
            tracks: [
                [Event1x(time: 0, kind: .meta(kind: 2, data: Array("File version 3.1.0 (c)1997".utf8)))],
                [
                    Event1x(time: 0, kind: .cc(ctrl: 7, value: 100)),
                    Event1x(time: 200, kind: .cc(ctrl: 14, value: 3)),
                ],
            ],
            version: (3, 1)
        )
        let data = s.write()
        #expect(try Song1x.parse(data) == s)
        // the same track with running status: 00 B0 07 64, 81 48 0E 03
        var rs = Array(data[..<(data.count - 17)])
        rs += Array("MTrk".utf8) + [0, 0, 0, 8, 0x00, 0xB0, 0x07, 0x64, 0x81, 0x48, 0x0E, 0x03]
        #expect(try Song1x.parse(rs) == s)
    }

    @Test func versionText() {
        func v(_ s: String) -> [UInt32]? { parseVersion(Array(s.utf8)).map { [$0.0, $0.1] } }
        #expect(v("File version 3.1.0 (c)1997") == [3, 1])
        #expect(v("File version 3.2") == [3, 2])
        #expect(v("File version 300.1") == nil)
        #expect(v("File version 3") == nil)
        #expect(v("Something") == nil)
    }

    @Test func truncatedFilesAreErrorsNotPanics() {
        let data = Song1x(
            format: 1,
            division: 32,
            tracks: [[Event1x(time: 5, kind: .sysex(block().encode()))]],
            version: (2, 0)
        ).write()
        for n in 0..<data.count {
            _ = try? Song1x.parse(Array(data[..<n]))
        }
    }

    /// a synthetic song with every kind of event, cut at every length. No cut traps,
    /// and each fails with a chunk and an offset inside the file.
    @Test func everyCutFailsWithAChunkAndAnOffset() throws {
        let data = Song1x(
            format: 1,
            division: 8,
            tracks: [
                [
                    Event1x(time: 0, kind: .meta(kind: 2, data: Array("File version 3.1.0".utf8))),
                    Event1x(time: 0, kind: .meta(kind: 0x2F, data: [])),
                ],
                [
                    Event1x(time: 0, kind: .sysex(block().encode())),
                    Event1x(time: 0, kind: .meta(kind: 0x2F, data: [])),
                ],
                [
                    Event1x(time: 3, kind: .cc(ctrl: 7, value: 100)),
                    Event1x(time: 300, kind: .other(status: 0xC1, data: [5])),
                    Event1x(time: 20000, kind: .other(status: 0x92, data: [60, 64])),
                    Event1x(time: 20001, kind: .meta(kind: 0x2F, data: [])),
                ],
            ],
            version: (3, 1)
        ).write()
        #expect(try Song1x.parse(data).tracks.count == 3)
        for n in 0..<data.count {
            do {
                _ = try Song1x.parse(Array(data[..<n]))
                Issue.record("a cut at \(n) was read")
            } catch {
                #expect(["MThd", "MTrk"].contains(error.chunk), "cut \(n): \(error)")
                #expect(error.offset >= 0 && error.offset <= n, "cut \(n): \(error)")
            }
        }
    }

    @Test func aBadVersionTextNamesIt() {
        let data = Song1x(
            format: 1, division: 8,
            tracks: [[Event1x(time: 0, kind: .meta(kind: 2, data: Array("File version 3".utf8)))]],
            version: (2, 0)
        ).write()
        #expect(throws: SongError(chunk: "MTrk", offset: 0, msg: "bad version text \"File version 3\"")) {
            try Song1x.parse(data)
        }
    }
}

/// The song information of a song made with ReBirth 1.x, as the Rust code reads it (`Usri1x::of`
/// of crates/orb-cli/src/info.rs, exported once into Fixtures/rb1x/originals.json).
struct Usri1xFixture: Decodable, Sendable, CustomTestStringConvertible {
    struct Values: Decodable, Sendable {
        var title: String
        var text: String
        var web_page: String
        var show_on_open: UInt8
    }

    var file: String
    var usri: Values

    var testDescription: String { file }
}

func usri1xFixtures() -> [Usri1xFixture] {
    let url = repoRoot.appendingPathComponent("Fixtures/rb1x/originals.json")
    let data = (try? Data(contentsOf: url)) ?? Data("[]".utf8)
    return (try? JSONDecoder().decode([Usri1xFixture].self, from: data)) ?? []
}

/// `Usri1x` reads the six originals as the Rust code does.
@Suite struct RB1xUsriTests {
    @Test func theOriginalsAreThere() {
        #expect(usri1xFixtures().count == 6)
    }

    @Test(arguments: usri1xFixtures())
    func readsAsTheRustCode(_ f: Usri1xFixture) throws {
        let url = repoRoot.appendingPathComponent("Fixtures/rb1x/originals/\(f.file)")
        let u = Usri1x.of(try Song1x.parse([UInt8](try Data(contentsOf: url))))
        // by scalars: "\r\n" is one Character in Swift
        #expect(Array(u.title.unicodeScalars) == Array(f.usri.title.unicodeScalars))
        #expect(Array(u.text.unicodeScalars) == Array(f.usri.text.unicodeScalars))
        #expect(Array(u.web_page.unicodeScalars) == Array(f.usri.web_page.unicodeScalars))
        #expect(u.show_on_open == f.usri.show_on_open)
    }

    /// `usri_copy`: a 0x0d at the limit is not followed by its 0x0a.
    @Test func aReturnAtTheLimitKeepsNoNewline() {
        let raw: [UInt8] = [0x41, 0x0d, 0x42]
        #expect(Array(usri_copy(raw, 0, 2).unicodeScalars) == ["A", "\r"])
        #expect(Array(usri_copy(raw, 0, 3).unicodeScalars) == ["A", "\r", "\n"])
        #expect(Array(usri_copy(raw, 0, 9).unicodeScalars) == ["A", "\r", "\n", "B"])
    }
}
