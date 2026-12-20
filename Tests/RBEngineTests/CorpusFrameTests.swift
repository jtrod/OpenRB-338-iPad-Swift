// the parts of crates/orb-engine/tests/corpus_frame.rs and
// corpus_seq.rs that run on the placeholders. The manifest is Corpus/refs/manifest.json; its song
// paths (`tests/songs/...`) are the Rust repo's, under Corpus/ here (Corpus/README.md).
//
// Changed: `the_export_in_steps_equals_the_whole_export` renders the shipped song Calm (14M frames,
// three times) in release builds only, as the golden test renders the shipped songs; a debug build renders the silence song instead, through the same stepping. The
// reference comparisons of the corpus are the golden test's (CorpusGoldenTests.swift).

import CryptoKit
import Foundation
import Testing
@testable import RBEngine
import RBTestKit
import RBSong

/// The mixer's live parameters after the load, derived from the song independently of the
/// sequencer: in pattern mode the chunk; in song mode the ctor values, the chunk's master and
/// enables, and each controller's last tick-0 event of track 0 (the msg 32 chase).
/// (corpus_seq.rs `expected_mixer`)
func expectedMixer(_ s: RBEngine.Song) -> MixerParams {
    let chunk = MixerParams(s.mixer)
    if s.globals.songMode == 0 {
        return chunk
    }
    var p = MixerParams()
    p.master = chunk.master
    for c in 0..<4 {
        p.channels[c].enabled = chunk.channels[c].enabled
    }
    for e in s.tracks[0] where e.tick == 0 {
        switch e.ctrl {
        case Mixer.ctrlCompId: p.compId = e.value
        case Mixer.ctrlPcfId: p.pcfId = e.value
        default:
            let c = (Int(e.ctrl) - 6) / 6
            switch (e.ctrl - 6) % 6 {
            case 0: p.channels[c].level = e.value
            case 1: p.channels[c].pan = e.value
            case 2: p.channels[c].send = e.value
            default: p.channels[c].dist = e.value
            }
        }
    }
    return p
}

@Suite struct CorpusFrameTests {
    /// AC #2: the export driver's frame count equals the reference's for every diagnostic and
    /// shipped song of the corpus.
    @Test func frameCountsMatchTheCorpus() {
        let entries = corpusEntries(["diag", "shipped"])
        for e in entries {
            let s = corpusSong(e)
            #expect(frameCount(ExportRange(s.globals)) == e.frames, "\(e.set)/\(e.name)")
        }
        #expect(entries.count == 157 + 8)
    }

    /// AC #3: the silence song renders exactly equal to its reference (the WAV's sha256, header
    /// included), at the manifest's idle count.
    @Test func silenceMatchesItsReference() throws {
        let e = corpusEntry("diag", "silence")
        let s = corpusSong(e)
        let eng = Engine(sharedTables, Devices.placeholders())
        let samples = try exportSong(eng, s, e.idleBlocks)
        #expect(samples.count / 2 == e.frames)
        #expect(wavSHA256(samples) == e.wavSHA256)
        #expect(samples.allSatisfy { $0 == 0 })
    }

    /// The export in steps (`Export`, the web build's export, task-172) makes the same calls as
    /// the one-shot export: a shipped song with the built-in kit (Calm; in a debug build the
    /// silence song), stepped one call and seven calls at a time, equals `exportSong` and its
    /// reference's sha256; the steps count up to the total (the 9088 idle blocks' 568 calls, then
    /// the chunks).
    @Test func theExportInStepsEqualsTheWholeExport() throws {
        let e = debugBuild ? corpusEntry("diag", "silence") : corpusEntry("shipped", "Calm")
        let s = corpusSong(e)
        let idle = e.idleBlocks
        func engine() -> Engine {
            Engine(sharedTables, Devices.implemented(samples: kit))
        }
        let whole = try exportSong(engine(), s, idle)
        for per in [1, 7] {
            let eng = engine()
            let x = try exportSongSteps(eng, s, idle)
            let total = x.total
            #expect(total == (Int(idle) + 15) / 16 + chunkSizes(ExportRange(s.globals)).count)
            var steps = 0
            while !x.step(eng, per) {
                steps += 1
                #expect(x.done < total)
            }
            #expect(x.done == total)
            #expect(steps == (total + per - 1) / per - 1, "per \(per)")
            #expect(x.samples == whole, "per \(per)")
        }
        #expect(wavSHA256(whole) == e.wavSHA256)
    }

    /// The song load's sequencer and mixer state over every song of the corpus.
    /// (corpus_seq.rs `load_state_over_the_corpus`)
    @Test(arguments: corpusEntries(["diag", "shipped"]))
    func loadStateOverTheCorpus(_ entry: CorpusEntry) throws {
        let s = corpusSong(entry)
        let e = Engine(sharedTables, Devices.placeholders())
        try e.load(s)
        let q = e.frame.seq
        let g = q.globals
        #expect(g.songMode == s.globals.songMode && g.play == 0 && g.loopOn == s.globals.loopOn)
        #expect(g.tempo == s.globals.tempo && g.shuffle == s.globals.shuffle)
        #expect(g.loopStart == s.globals.loopStart && g.loopEnd == s.globals.loopEnd)
        #expect(q.pos == 0.0 && q.lastTick == 0)
        // every event was accepted by the insert (all ticks are below 767232 and distinct per
        // tick and controller), and in song mode the pointer is past the tick-0 events
        for (i, tr) in q.tracks.enumerated() {
            #expect(tr.events(q.pool).count == s.tracks[i].count, "track \(i)")
            let at0 = s.tracks[i].filter { $0.tick == 0 }.count
            #expect(tr.next == (s.globals.songMode != 0 ? at0 : 0), "track \(i)")
        }
        #expect(e.frame.devices.mixer.live == expectedMixer(s))
    }

    /// Some songs of the corpus are in song mode, so the chase is tested.
    @Test func theCorpusHasSongModeSongs() {
        let songMode = corpusEntries(["diag", "shipped"]).filter { corpusSong($0).globals.songMode != 0 }
        #expect(!songMode.isEmpty)
    }

    /// The export's transport over the first 40 songs: the length, and where the export leaves
    /// the song. (corpus_seq.rs `export_transport_over_the_corpus`)
    @Test(arguments: Array(corpusEntries(["diag", "shipped"]).prefix(40)))
    func exportTransportOverTheCorpus(_ entry: CorpusEntry) throws {
        let s = corpusSong(entry)
        let e = Engine(sharedTables, Devices.placeholders())
        let r = ExportRange(s.globals)
        let out = try exportSong(e, s, 16)
        #expect(out.count == 2 * frameCount(r))
        // the export ends stopped, at the start of a bar, after the loop wrapped (song mode with
        // the loop on) or ran past the loop end
        let q = e.frame.seq
        #expect(q.globals.play == 0)
        #expect(q.pos.truncatingRemainder(dividingBy: 768.0) == 0.0)
        let start = Double(s.globals.loopStart)
        if s.globals.songMode != 0 && s.globals.loopOn != 0 {
            #expect(q.pos == start)
        } else {
            #expect(q.pos >= Double(s.globals.loopEnd) - 768.0)
        }
    }
}
