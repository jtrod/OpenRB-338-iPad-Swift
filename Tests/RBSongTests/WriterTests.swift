// the writer. Ports crates/rbs/tests/corpus.rs
// (`round_trip_is_byte_identical`, `modified_field_is_written_and_reparsed`,
// `unknown_chunk_is_preserved_and_errors_name_the_chunk`) and the tests module of
// crates/rbs/src/lib.rs.

import Foundation
import Testing
@testable import RBSong

@Suite struct WriterTests {
    /// Spec: "Byte-exact round trip", for every corpus song.
    @Test(arguments: corpusSongs) func roundTripIsByteIdentical(_ name: String) throws {
        let data = try songBytes(name)
        let song = try Song.parse(data)
        #expect(try song.write() == data, "\(name) does not round-trip")
    }

    /// Spec: "A changed field is written".
    @Test func aChangedTempoIsWrittenAndReadBack() throws {
        let first = try Song.parse(try silent())
        var changed = first
        changed.glob.tempo = 133_000
        let again = try Song.parse(try changed.write())
        #expect(again.glob.tempo == 133_000)
        // otherwise equal: the named model, and the bytes once the tempo is set back (the raw
        // copy of GLOB holds the new tempo, so `==` of the models differs there by design)
        var back = again
        back.glob.tempo = first.glob.tempo
        #expect(NSDictionary(dictionary: toJSON(back)).isEqual(to: toJSON(first)))
        #expect(back.glob.raw != first.glob.raw)
        #expect(try back.write() == (try first.write()))
    }

    /// corpus.rs `modified_field_is_written_and_reparsed`
    @Test func modifiedFieldsAreWrittenAndReparsed() throws {
        var song = try Song.parse(try silent())
        song.glob.tempo = 133_000
        song.usri.windowTitle = "hello"
        song.tracks[3].events.append(Event(pos: 41024, ctrl: 0, value: 1))
        let again = try Song.parse(try song.write())
        #expect(again.glob.tempo == 133_000)
        #expect(again.usri.windowTitle == "hello")
        #expect(again.tracks[3].events.last?.pos == 41024)
    }

    /// Spec: "Catalog items in any order" and "A non-canonical file is normalized".
    /// (lib.rs `reordered_items_parse_and_write_canonically`)
    @Test func reorderedItemsReadAndWriteCanonically() throws {
        let data = try silent()
        var it = try items(data).map { $0.1 }
        it.swapAt(0, 1)  // GLOB, HEAD, ...
        let odd = assemble(it)
        #expect(odd != data)
        let song = try Song.parse(odd)
        #expect(song == (try Song.parse(data)))
        #expect(try song.write() == data)
        #expect(try Song.parse(try song.write()) == song)
    }

    /// Spec: "A non-canonical file is normalized". (lib.rs
    /// `noncanonical_delta_and_trailer_are_normalized_but_kept`)
    @Test func nonMinimalDeltasAndTrailerAreNormalizedButKept() throws {
        // count 1, delta 0x80 0x80 0x01 (= 1, three bytes), ctrl 6, value 9, then 2 trailing bytes.
        let body: [UInt8] = [0, 0, 0, 1, 0x80, 0x80, 0x01, 6, 9, 0xAA, 0xBB]
        let odd = try withTrack(try silent(), body)
        let song = try Song.parse(odd)
        #expect(song.tracks[0].events == [Event(pos: 1, ctrl: 6, value: 9)])
        let out = try song.write()
        #expect(out != odd)
        let again = try Song.parse(out)
        #expect(again == song)
        #expect(try again.write() == out)
        // the canonical body: count, delta 1, ctrl, value, trailer kept
        let canonical: [UInt8] = [0, 0, 0, 1, 1, 6, 9, 0xAA, 0xBB]
        #expect((0...(out.count - 9)).contains { Array(out[$0..<($0 + 9)]) == canonical })
        // and the same model as the canonical file
        #expect(again == (try Song.parse(try withTrack(try silent(), canonical))))
    }

    /// Spec: "An unknown top-level chunk survives". (corpus.rs
    /// `unknown_chunk_is_preserved_and_errors_name_the_chunk`)
    @Test func anUnknownTopLevelChunkIsKept() throws {
        var song = try Song.parse(try silent())
        song.unknown.append(Unknown(index: 2, tag: Array("XTRA".utf8), body: [1, 2, 3]))
        let bytes = try song.write()
        let again = try Song.parse(bytes)
        #expect(again.unknown == song.unknown)
        #expect(try again.write() == bytes)
        // in the file at its index, with its bytes and pad
        #expect(try items(bytes)[2].1 == Array("XTRA".utf8) + [0, 0, 0, 3, 1, 2, 3, 0])
    }

    @Test func anUnknownChunkInAFileIsKeptAtItsPosition() throws {
        var it = try items(try silent()).map { $0.1 }
        it.insert(chunk(Array("ZZZZ".utf8), [9, 8]), at: 4)  // between DEVL and TRKL
        let odd = assemble(it)
        let song = try Song.parse(odd)
        #expect(song.unknown == [Unknown(index: 4, tag: Array("ZZZZ".utf8), body: [9, 8])])
        #expect(try song.write() == odd)
    }

    /// lib.rs `a_delta_of_any_length_reads_as_the_exe_does`
    @Test func aDeltaOfAnyLengthReadsAsTheExeDoes() throws {
        // A 5-byte delta (8f ff fa 94 00, from a third-party song): 0xFFFE8A00, as sub_4A09D1's
        // 32-bit shift gives; then 6 bytes, whose top bits are shifted out (0x81 x5, 0x02 is
        // 2^35 + .. + 2 modulo 2^32). Both read, and the 5-byte one writes back unchanged.
        var body: [UInt8] = [0, 0, 0, 2, 0, 6, 9, 0x8f, 0xff, 0xfa, 0x94, 0x00, 7, 1]
        let odd = try withTrack(try silent(), body)
        var song = try Song.parse(odd)
        #expect(song.tracks[0].events == [Event(pos: 0, ctrl: 6, value: 9), Event(pos: 0xFFFE_8A00, ctrl: 7, value: 1)])
        #expect(try song.write() == odd)

        body = [0, 0, 0, 1, 0x81, 0x81, 0x81, 0x81, 0x81, 0x02, 6, 9]
        song = try Song.parse(try withTrack(try silent(), body))
        let v = [UInt32(1), 1, 1, 1, 1, 2].reduce(UInt32(0)) { ($0 &<< 7) | $1 }
        #expect(song.tracks[0].events == [Event(pos: v, ctrl: 6, value: 9)])
        #expect(try Song.parse(try song.write()) == song)
    }

    /// lib.rs `a_track_that_wraps_past_2_32_writes_back_its_deltas`
    @Test func aTrackThatWrapsPast2To32WritesBackItsDeltas() throws {
        // deltas 0xFFFFFFF0 (8f ff ff ff 70) then 0x20: positions 0xFFFFFFF0 and 0x10
        var body: [UInt8] = [0, 0, 0, 2, 0x8f, 0xff, 0xff, 0xff, 0x70, 6, 9, 0x20, 7, 1]
        var odd = try withTrack(try silent(), body)
        var song = try Song.parse(odd)
        #expect(song.tracks[0].events == [Event(pos: 0xFFFF_FFF0, ctrl: 6, value: 9), Event(pos: 0x10, ctrl: 7, value: 1)])
        #expect(try song.write() == odd)

        // every backward step is a wrap, whatever its delta: 0x10 then 0 (delta 0xFFFFFFF0),
        // 0x80000000 then 0 (delta 2^31) and 5 then 4 (delta 2^32 - 1) all write and read back
        for evs in [
            [Event(pos: 0x10, ctrl: 6, value: 9), Event(pos: 0, ctrl: 7, value: 1)],
            [Event(pos: 0x8000_0000, ctrl: 6, value: 9), Event(pos: 0, ctrl: 7, value: 1)],
            [Event(pos: 5, ctrl: 6, value: 9), Event(pos: 4, ctrl: 7, value: 1)],
        ] {
            var s = song
            s.tracks[0].events = evs
            let bytes = try s.write()
            let back = try Song.parse(bytes)
            #expect(back.tracks[0].events == evs)
            #expect(try back.write() == bytes)
        }
        // 0x10 then delta 0xFFFFFFF0, as a file holds it, round-trips byte for byte
        body = [0, 0, 0, 2, 0x10, 6, 9, 0x8f, 0xff, 0xff, 0xff, 0x70, 7, 1]
        odd = try withTrack(try silent(), body)
        song = try Song.parse(odd)
        #expect(song.tracks[0].events == [Event(pos: 0x10, ctrl: 6, value: 9), Event(pos: 0, ctrl: 7, value: 1)])
        #expect(try song.write() == odd)
    }

    /// lib.rs `the_empty_song_writes_and_reads_back`
    @Test func theEmptySongWritesAndReadsBack() throws {
        let s = Song.empty()
        let bytes = try s.write()
        let back = try Song.parse(bytes)
        #expect(back.head.version == "4.2")
        #expect(back.glob.modName == "Standard ReBirth")
        #expect(back.tb303[1].patterns.count == 32)
        #expect(back.tr909.patterns[31].length == 16)
        #expect(try back.write() == bytes)
    }

    /// lib.rs `empty_track_is_accepted`
    @Test func anEmptyTrackRoundTrips() throws {
        let odd = try withTrack(try silent(), [0, 0, 0, 0])
        let song = try Song.parse(odd)
        #expect(song.tracks[0].events.isEmpty)
        #expect(try song.write() == odd)
    }

    /// lib.rs `wrong_model_shapes_are_errors_not_panics`, and the lengths Swift's arrays do not
    /// fix by type.
    @Test func wrongModelShapesAreErrorsNotCrashes() throws {
        let base = try Song.parse(try silent())
        var s = base
        s.delay.values.append(1)
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.pcf.values.removeAll()
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.tb303[0].patterns.removeLast()
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.tr909.patterns.removeLast()
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.tr808.params.removeLast()
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.glob.modName = String(repeating: "x", count: 65)
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.usri.text = "\u{263A}"
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.tb303[1].patterns[0].steps[0].flagsHi = 8
        #expect(throws: SongError.self) { try s.write() }
        // Swift only: arrays whose length Rust's types fix
        s = base
        s.tb303[0].params.removeLast()
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.tb303[0].patterns[3].steps.removeLast()
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.tr808.patterns[3].steps[2].append(0)
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.tr909.patterns[3].steps.removeLast()
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.mixer.channels.removeLast()
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.tb303.removeLast()
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.tracks.append(Track())
        #expect(throws: SongError.self) { try s.write() }
        s = base
        s.unknown = [Unknown(index: 0, tag: [1, 2], body: [])]
        #expect(throws: SongError.self) { try s.write() }
        // A position below the one before is no error: the writer stores it as a u32 wrap,
        // which reads back the same.
        s = base
        s.tracks[0].events = [Event(pos: 5, ctrl: 0, value: 0), Event(pos: 1, ctrl: 0, value: 0)]
        let back = try Song.parse(try s.write())
        #expect(back.tracks[0].events == s.tracks[0].events)
    }

    /// A string equal to the field by Unicode scalars keeps the bytes after its terminator; one
    /// only canonically equivalent (Swift's `==`) is a change.
    @Test func stringsAreComparedByScalars() throws {
        var song = Song.empty()
        song.glob.modName = "Caf\u{e9}"
        let bytes = try song.write()
        var again = try Song.parse(bytes)
        #expect(again.glob.modName.unicodeScalars.elementsEqual("Caf\u{e9}".unicodeScalars))
        again.glob.modName = "Cafe\u{301}"  // == "Café" in Swift, but not latin-1
        #expect(throws: SongError.self) { try again.write() }
    }
}
