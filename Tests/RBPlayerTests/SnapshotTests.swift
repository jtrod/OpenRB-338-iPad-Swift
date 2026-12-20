// the snapshot is plain data, and the tracks the UI keeps
// are copies of their own. Not Rust tests: in Rust both hold by construction.

import Testing
@testable import RBEngine
@testable import RBPlayer
import RBTestKit

/// The address of `p`'s nodes.
private func nodesAddress(_ p: Pool) -> UnsafeRawPointer? {
    p.nodes.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) }
}

@Suite struct SnapshotTests {
    /// A `Snapshot` holds no reference: copying one touches no reference count.
    @Test func theSnapshotIsPlainData() {
        #expect(_isPOD(Snapshot.self))
        #expect(_isPOD(LiveBlock.self))
        #expect(_isPOD(MixerRow.self))
        #expect(_isPOD(SoundingRow.self))
    }

    /// The three track slots have pools of their own, and a kept `tracks()` copy has its own
    /// storage: it does not change when the song's tracks change and are published again.
    @Test func aKeptTracksCopyDoesNotChange() throws {
        let (player, audio) = Player.make(Tables(), kit)
        let slots = (0..<3).map { nodesAddress(audio.trackCopies.t.copies[$0].events) }
        #expect(Set(slots.map { $0.map { Int(bitPattern: $0) } ?? 0 }).count == 3)
        try player.load(corpusSong(corpusEntry("diag", "full_mix")), samples: kit)
        var out = [Int16](repeating: 0, count: 2 * 1024)
        audio.renderI16(&out)
        let kept = player.tracks()
        let lists = (0..<trackCount).map { Array(kept.events.list($0)) }
        #expect(lists.contains { !$0.isEmpty })
        #expect(!slots.contains(nodesAddress(kept.events)))
        // Initialize Song changes the tracks; the next calls publish them
        player.send(.initSong(PoolBox()))
        for _ in 0..<3 {
            audio.renderI16(&out)
        }
        let now = player.tracks()
        #expect(now.revision != kept.revision)
        #expect((0..<trackCount).map { Array(now.events.list($0)) } != lists)
        #expect((0..<trackCount).map { Array(kept.events.list($0)) } == lists)
    }

    /// Spec "The saved blocks": in pattern mode the saved blocks are the live ones; in song mode
    /// they are the pattern-mode copies, while the live blocks hold what the panel (or a track)
    /// moved. Every device's published blocks are the engine's.
    @Test func theSavedBlocksAreThePatternModeCopies() throws {
        let (p, a) = Player.make(Tables(), kit)
        try p.load(corpusSong(corpusEntry("diag", "full_mix")), samples: kit)
        var out = [Int16](repeating: 0, count: 2 * 1024)
        func block(_ d: Device, _ ctrl: UInt8, _ v: UInt8) {
            #expect(p.send(.deviceParam(device: d, ctrl: ctrl, value: v)) == nil)
        }
        #expect(p.send(.songMode(false)) == nil)
        block(.tb303_1, 3, 40)
        block(.delay, 3, 11)
        a.renderI16(&out)
        var s = p.snapshot()
        #expect(s.live(.tb303_1)[3] == 40 && s.saved(.tb303_1)[3] == 40)
        #expect(s.saved(.delay) == s.live(.delay))
        // song mode copies the live blocks; the panel then moves the live values
        #expect(p.send(.songMode(true)) == nil)
        block(.tb303_1, 3, 90)
        block(.delay, 3, 99)
        a.renderI16(&out)
        s = p.snapshot()
        #expect(s.live(.tb303_1)[3] == 90 && s.saved(.tb303_1)[3] == 40)
        #expect(s.live(.delay)[3] == 99 && s.saved(.delay)[3] == 11)
        // every device's published blocks are the engine's
        let d = a.currentSong.frame.devices
        for c in 0..<4 {
            let dev = Device.all[1 + c]
            #expect(s.live(dev).array == Array(d.channels[c].live), "\(dev)")
            #expect(s.saved(dev).array == Array(d.channels[c].savedBlock(true)), "\(dev)")
        }
        #expect(s.saved(.delay).array == Array(d.delay.savedBlock(true)))
        #expect(s.saved(.distortion).array == Array(d.dist.savedBlock(true)))
        #expect(s.saved(.pcf).array == Array(d.pcf.savedBlock(true)))
        #expect(s.saved(.compressor).array == Array(d.comp.savedBlock(true)))
    }
}
