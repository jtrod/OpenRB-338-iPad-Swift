// the first-difference report of a corpus mismatch, from the
// FLAC reference decoded with AVAudioFile. Follows crates/orb-engine/src/compare.rs
// (`first_difference`, `seconds`, `bar`, `describe`) and corpus_golden.rs (`flac_samples`,
// `check`).

import AVFoundation
import Foundation
import Testing
@testable import RBEngine
import RBTestKit

/// The int16 interleaved samples of a FLAC reference under Corpus/refs/. (`flac_samples`)
func flacSamples(_ rel: String) throws -> [Int16] {
    let url = engineRepoRoot.appendingPathComponent("Corpus/refs").appendingPathComponent(rel)
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
    let f = file.processingFormat
    precondition(f.channelCount == 2 && f.sampleRate == 44100, "\(rel): \(f)")
    let frames = AVAudioFrameCount(file.length)
    let buf = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: frames)!
    try file.read(into: buf)
    let n = 2 * Int(buf.frameLength)
    return Array(UnsafeBufferPointer(start: buf.int16ChannelData![0], count: n))
}

/// Where two renders first differ. (compare.rs `Difference`)
enum Difference: Equatable {
    case sample(frame: Int, channel: Int, got: Int16, want: Int16)
    case length(got: Int, want: Int)
}

/// The first differing sample of two interleaved stereo renders, else their lengths when one is a
/// prefix of the other. (`first_difference`)
func firstDifference(_ got: [Int16], _ want: [Int16]) -> Difference? {
    if let i = zip(got, want).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset {
        return .sample(frame: i / 2, channel: i % 2, got: got[i], want: want[i])
    }
    return got.count != want.count ? .length(got: got.count / 2, want: want.count / 2) : nil
}

/// The time of `frame` from the start of the export, in seconds. (`seconds`)
func seconds(_ frame: Int) -> Double {
    Double(frame) / Double(sampleRate)
}

/// The song position of `frame` of an export of `range`, in bars counted from 0 as in the file:
/// the loop start plus the frame's time at the song's tempo. (`bar`)
func bar(_ range: ExportRange, _ frame: Int) -> Double {
    let beats = seconds(frame) * (Double(range.tempo) / 1000.0) / 60.0
    return Double(range.loopStart) / 768.0 + beats / 4.0
}

/// (`describe`)
func describe(_ d: Difference, _ range: ExportRange) -> String {
    switch d {
    case let .sample(frame, channel, got, want):
        let s = String(format: "%.6f s, bar %.3f", seconds(frame), bar(range, frame))
        return "first difference at frame \(frame) (\(s)), channel \(channel) "
            + "(\(channel == 0 ? "left" : "right")): orb \(got), ref \(want)"
    case let .length(got, want):
        let m = min(got, want)
        let s = String(format: "%.6f s, bar %.3f", seconds(m), bar(range, m))
        return "equal up to frame \(m) (\(s)), but orb has \(got) frames and ref \(want)"
    }
}

/// nil when the render of entry `e` with `devices` (of song `s`, the entry's own by default)
/// equals its reference, else what differs: the first difference from the FLAC. (`check`)
func corpusCheck(_ e: CorpusEntry, _ devices: Devices, _ s: RBEngine.Song? = nil) -> String? {
    let song = s ?? corpusSong(e)
    let got = renderWith(devices, song, e.idleBlocks)
    if wavSHA256(got) == e.wavSHA256 {
        return nil
    }
    let range = ExportRange(song.globals)
    let what: String
    if let flac = e.flac {
        do {
            if let d = firstDifference(got, try flacSamples(flac)) {
                what = describe(d, range)
            } else {
                what = "the samples equal the FLAC's but the sha256 differs from wav_sha256 "
                    + "(the manifest and the FLAC disagree)"
            }
        } catch {
            what = "sha256 differs; the FLAC \(flac) could not be read: \(error)"
        }
    } else {
        what = "sha256 differs (\(got.count / 2) frames, reference \(e.frames)); no audio committed"
    }
    return "\(e.name) (N \(e.idleBlocks)): \(what)"
}

@Suite struct CorpusCompareTests {
    /// The FLAC decoder gives the reference: its samples, written as the export's WAV, have the
    /// manifest's sha256.
    @Test func theFlacIsTheReference() throws {
        let e = corpusEntry("diag", "303_saw_lowcut")
        let s = try flacSamples(e.flac!)
        #expect(s.count == 2 * e.frames)
        #expect(wavSHA256(s) == e.wavSHA256)
    }

    @Test func theFirstDifference() {
        #expect(firstDifference([1, 2, 3, 4], [1, 2, 3, 4]) == nil)
        #expect(firstDifference([1, 2, 3, 4], [1, 2, 3, 5]) == .sample(frame: 1, channel: 1, got: 4, want: 5))
        #expect(firstDifference([1, 2], [1, 2, 3, 4]) == .length(got: 1, want: 2))
        let r = ExportRange(tempo: 120_000, loopStart: 768, loopEnd: 1536)
        // 44100 frames at 120 BPM are 2 beats: bar 1.5
        #expect(describe(.sample(frame: 44100, channel: 0, got: 1, want: 2), r)
            == "first difference at frame 44100 (1.000000 s, bar 1.500), channel 0 (left): orb 1, ref 2")
    }

    /// A mismatch is reported with the FLAC's first difference: the 303 song with its 303s
    /// silent.
    @Test func aMismatchNamesTheFirstDifference() {
        let d = Devices.implemented()
        d.channels[0] = Silent()
        d.channels[1] = Silent()
        let r = corpusCheck(corpusEntry("diag", "303_saw_lowcut"), d)
        #expect(r?.contains("first difference at frame") == true, "\(r ?? "nil")")
    }
}
