// the model read from each corpus song equals its fixture (the model
// `tools/rbs.py json` decoded, Fixtures/README.md). As crates/rbs/tests/corpus.rs
// `model_equals_rbs_py_json`, over all 184 corpus songs.

import Foundation
import Testing
@testable import RBSong

@Suite struct ReaderTests {
    @Test func theCorpusIsComplete() throws {
        #expect(corpusSongs.count == 184)
        for name in corpusSongs {
            let path = fixturesDir.appendingPathComponent(name + ".json").path
            #expect(FileManager.default.fileExists(atPath: path), "no fixture for \(name)")
        }
    }

    /// HEAD, GLOB and USRI of one shipped song.
    @Test func headerOfAShippedSong() throws {
        let song = try Song.parse(try silent())
        let want = try fixture(silentName)
        let got = headerJSON(song)
        #expect(
            NSDictionary(dictionary: got).isEqual(subset(want, keysOf: got)),
            "\(firstDifference(NSDictionary(dictionary: got), subset(want, keysOf: got)) ?? "")")
        #expect(song.head.version == "4.1")
        #expect(song.glob.tempo == 140_000)
        #expect(song.glob.modName == "Standard ReBirth")
        #expect(song.usri.showOnOpen == 1)
    }

    /// the devices of every corpus song.
    @Test(arguments: corpusSongs) func devices(_ name: String) throws {
        let song = try Song.parse(try songBytes(name))
        let got = NSDictionary(dictionary: devicesJSON(song))
        let want = subset(try fixture(name), keysOf: devicesJSON(song))
        #expect(got.isEqual(want), "\(firstDifference(got, want) ?? "")")
    }

    /// the whole model of every corpus song (spec: "Every corpus song reads to the
    /// reference model").
    @Test(arguments: corpusSongs) func wholeModel(_ name: String) throws {
        let song = try Song.parse(try songBytes(name))
        let got = NSDictionary(dictionary: toJSON(song))
        let want = try fixture(name)
        #expect(got.isEqual(want), "\(firstDifference(got, want) ?? "")")
    }
}

/// The comparison is not vacuous: a one-field change in the model, a 303 step's note or one
/// event's controller, is found.
@Test func aChangedModelDiffersFromItsFixture() throws {
    var song = try Song.parse(try silent())
    let want = try fixture(silentName)
    song.tb303[1].patterns[31].steps[15].note &+= 1
    #expect(firstDifference(NSDictionary(dictionary: toJSON(song)), want)?.hasPrefix(".tb303[1].patterns[31].steps[15].note") == true)
    song = try Song.parse(try silent())
    song.tracks[8].events[0].ctrl = 99
    #expect(firstDifference(NSDictionary(dictionary: toJSON(song)), want)?.hasPrefix(".tracks.comp[0].ctrl") == true)
}

/// The lenient cases (spec: "A track with no events"), read from the Silent Default
/// Song with its mixer TRAK replaced.
@Suite struct LenientTracks {
    @Test func aTrackWithZeroEventsIsEmpty() throws {
        let song = try Song.parse(try withTrack(try silent(), [0, 0, 0, 0]))
        #expect(song.tracks[0].events.isEmpty)
        #expect(song.tracks[0].trailer.isEmpty)
    }

    @Test func aFirstEventAfterPositionZero() throws {
        // count 2: delta 0x81 0x00 (= 128), then delta 32
        let song = try Song.parse(try withTrack(try silent(), [0, 0, 0, 2, 0x81, 0x00, 6, 9, 32, 7, 1]))
        #expect(song.tracks[0].events == [Event(pos: 128, ctrl: 6, value: 9), Event(pos: 160, ctrl: 7, value: 1)])
    }

    @Test func bytesAfterTheLastEventAreKept() throws {
        let song = try Song.parse(try withTrack(try silent(), [0, 0, 0, 1, 0, 6, 9, 0xAA, 0xBB, 0xCC]))
        #expect(song.tracks[0].events == [Event(pos: 0, ctrl: 6, value: 9)])
        #expect(song.tracks[0].trailer == [0xAA, 0xBB, 0xCC])
    }
}
