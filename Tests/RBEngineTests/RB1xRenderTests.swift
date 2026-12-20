// (spec rb1x-songs: "A synthetic song renders as the Rust clone
// renders it"): each synthetic 1.x song of crates/orb-engine/tests/rb1x_messages.rs, read,
// converted and exported at idle 0 on the built-in kit, against the sha256 of the Rust clone's
// `orb render` of the same file (Fixtures/rb1x/renders.json; Fixtures/rb1x/README.md says how
// it was made).
//
// With OPENRB_RB1X_OUT set to a folder, the test also writes the song files there, named
// `<seed>.rbs`, for making the fixtures again.

import Foundation
import Testing
@testable import RBEngine
import RBTestKit
import RBSong

struct RB1xFixture: Decodable, Sendable, CustomTestStringConvertible {
    var seed: UInt32
    var songSHA256: String
    var wavSHA256: String

    enum CodingKeys: String, CodingKey {
        case seed
        case songSHA256 = "song_sha256"
        case wavSHA256 = "wav_sha256"
    }

    var testDescription: String { "seed \(seed)" }
}

func rb1xFixtures() -> [RB1xFixture] {
    let url = engineRepoRoot.appendingPathComponent("Fixtures/rb1x/renders.json")
    let data = (try? Data(contentsOf: url)) ?? Data("[]".utf8)
    return (try? JSONDecoder().decode([RB1xFixture].self, from: data)) ?? []
}

/// A song made with ReBirth 1.x (Fixtures/rb1x/originals.json) and the original DLL's render.
struct RB1xOriginal: Decodable, Sendable, CustomTestStringConvertible {
    var file: String
    var version: String
    var songSHA256: String
    var renderSHA256: String

    enum CodingKeys: String, CodingKey {
        case file, version
        case songSHA256 = "song_sha256"
        case renderSHA256 = "render_sha256"
    }

    var testDescription: String { "\(file) (\(version))" }
}

func rb1xOriginals() -> [RB1xOriginal] {
    let url = engineRepoRoot.appendingPathComponent("Fixtures/rb1x/originals.json")
    let data = (try? Data(contentsOf: url)) ?? Data("[]".utf8)
    return (try? JSONDecoder().decode([RB1xOriginal].self, from: data)) ?? []
}

@Suite struct RB1xRenderTests {
    @Test func theOriginalsAreThere() {
        #expect(rb1xOriginals().count == 6)
    }

    /// Spec rb1x-songs, "The author's 1.x songs render as the original does", on six of them.
    @Test(arguments: rb1xOriginals())
    func rendersAsTheOriginal(_ f: RB1xOriginal) throws {
        let url = engineRepoRoot.appendingPathComponent("Fixtures/rb1x/originals/\(f.file)")
        let data = [UInt8](try Data(contentsOf: url))
        #expect(sha256Hex(data) == f.songSHA256, "the collection's file")
        #expect(isRb1x(data))
        let song = try convert1x(try Song1x.parse(data))
        let out = try exportSong(Engine(sharedTables, Devices.implemented(samples: kit)), song, 0)
        #expect(wavSHA256(out) == f.renderSHA256)
    }

    @Test func everySeedHasAFixture() {
        #expect(rb1xFixtures().map(\.seed) == rb1xSeeds)
    }

    @Test(arguments: rb1xFixtures())
    func rendersAsTheRustClone(_ f: RB1xFixture) throws {
        let data = rb1xSong(f.seed)
        if let dir = ProcessInfo.processInfo.environment["OPENRB_RB1X_OUT"] {
            try Data(data).write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(f.seed).rbs"))
        }
        #expect(sha256Hex(data) == f.songSHA256, "the generator's file")
        let song = try convert1x(try Song1x.parse(data))
        let out = try exportSong(Engine(sharedTables, Devices.implemented(samples: kit)), song, 0)
        #expect(wavSHA256(out) == f.wavSHA256)
    }
}
