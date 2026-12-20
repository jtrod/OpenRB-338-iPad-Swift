// crates/orb-engine/src/delay/tests.rs.

import Testing
@testable import RBEngine
import RBTestKit

typealias DD = DelayDevice

func delayCtx(_ tempo: UInt32) -> BlockContext {
    BlockContext(tables: sharedTables, meterIndex: 0, tempo: tempo, tick: 0, stackWord: nil)
}

@Suite struct DelayTests {
    @Test func theLengthFormula() {
        // 120 BPM, 3 sixteenths: q = 4*120000/100 = 4800, 79380000 / 4800 = 16537.5 → 16537 (the
        // corpus export-start dump's D)
        #expect(delayLength(120_000, 3, 1) == 16537)
        // any non-zero mode is sixteenths
        #expect(delayLength(120_000, 3, 7) == 16537)
        // mode 0, triplets: q = 3600, 79380000 / 3600 = 22050
        #expect(delayLength(120_000, 3, 0) == 22050)
        // 66.667 BPM, 1 sixteenth: q = 266668/100 = 2666, 26460000 / 2666 = 9924.98 → 9924
        #expect(delayLength(66_667, 1, 1) == 9924)
        // 32 triplets at 120 BPM: 846720000 / 3600 = 235200, clamped to 0x1FFFF
        #expect(delayLength(120_000, 32, 0) == 0x1FFFF)
        // 26460000 * 200 wraps: 5292000000 - 2^32 = 997032704, / 4800 = 207715 → clamped
        #expect(delayLength(120_000, 200, 1) == 0x1FFFF)
        // 26460000 * 170 = 4498200000 wraps to 203232704, / 48000 (1200 BPM) = 4234
        #expect(delayLength(1_200_000, 170, 1) == 4234)
    }

    @Test func theGainsSmoothBy09And01Unrounded() {
        // 0 * 0.9 + 1 * 0.1 is the f64 0.1, which the block uses as it is
        #expect(delaySmooth(0.0, 1.0) == 0.1)
        #expect(delaySmooth(0.0, 2.0) == 0.2)
        #expect(delaySmooth(1.0, 1.0) == 1.0)
        #expect(delaySmooth(10.0, 0.0) == 9.0)
    }

    @Test func anImpulseComesBackAfterTheLength() {
        let c = delayCtx(120_000)
        let p = ProcessState()
        p.refillDelayLine()
        let d = DelayDevice(p)
        // steps 1, sixteenths: 26460000 / 4800 = 5512 samples; feedback 0; pan 64
        d.live = [1, 1, 1, 0, 64, 0]
        var out: [(Float, Float)] = []
        for b in 0..<100 {
            var send = Block(repeating: guardValue, count: blockLen)
            if b == 0 {
                send[0] = 0.5
            }
            var l = Block(repeating: 0, count: blockLen)
            var r = Block(repeating: 0, count: blockLen)
            d.process(&send, &l, &r, c)
            #expect(send.allSatisfy { $0 == guardValue })
            #expect(!p.delayLine.gate)
            out += zip(l, r).map { ($0, $1) }
        }
        #expect(d.length == 5512)
        #expect(d.write == UInt32(100 * blockLen))
        #expect(d.counter == 100)
        // the line held 1e-6 everywhere, so the left output is 1e-6 x the gain until 5512, where
        // the 0.5 written at sample 0 comes back
        let pg = sharedTables.pan[127][64]
        let t = Float(Double(guardValue) + Double(pg[0]))
        #expect(d.target == [t, t])
        #expect(out[5511].0 < 1e-5 && out[5511].0 > 0.0)
        #expect(out[5512].0 > 0.4 && out[5512].1 > 0.4)
        #expect(out[5513].0 < 1e-5)
    }

    @Test func aDisabledDelayRefillsTheLineOnce() {
        let c = delayCtx(120_000)
        let p = ProcessState()
        let d = DelayDevice(p)
        d.live[DD.ctrlEnabled] = 0
        var send = Block(repeating: 0.5, count: blockLen)
        var l = Block(repeating: 0.25, count: blockLen)
        var r = Block(repeating: 0.25, count: blockLen)
        d.process(&send, &l, &r, c)
        #expect(send.allSatisfy { $0 == guardValue })
        #expect((l + r).allSatisfy { $0 == 0.25 })
        let line = p.delayLine
        #expect(line.gate && line.buf.allSatisfy { $0 == guardValue })
        // with the gate set, a later disabled block leaves the line alone
        var mark = p.delayLine
        mark.buf[0] = 3.0
        p.setDelayLine(mark)
        d.process(&send, &l, &r, c)
        #expect(p.delayLine.buf[0] == 3.0)
        #expect(d.counter == 0 && d.write == 0 && d.peak == guardValue)
    }

    @Test func msg86GoesLiveOnlyInPatternModeAndSlot6Refills() {
        let p = ProcessState()
        let d = DelayDevice(p)
        d.data([0, 5, 0, 10, 20, 0], true)
        #expect(d.pattern == [0, 5, 0, 10, 20, 0] && d.live == DD.defaults)
        d.data([1, 6, 1, 11, 21, 0], false)
        #expect(d.live == [1, 6, 1, 11, 21, 0])
        d.setParam(4, 99)
        d.setParam(5, 1)
        #expect(d.live == [1, 6, 1, 11, 99, 0])
        d.reset()
        #expect(p.delayLine.gate)
    }

    @Test func aPanAbove127IsClamped() {
        let d = DelayDevice(ProcessState())
        d.setParam(UInt8(DD.ctrlPan), 200)
        #expect(d.live[DD.ctrlPan] == 127)
        d.data([1, 3, 1, 0, 255, 0], false)
        #expect(d.live[DD.ctrlPan] == 127)
        var send = Block(repeating: guardValue, count: blockLen)
        var l = Block(repeating: 0, count: blockLen)
        var r = Block(repeating: 0, count: blockLen)
        d.process(&send, &l, &r, delayCtx(120_000))
        let pg = sharedTables.pan[127][127]
        #expect(d.target[1] == Float(Double(guardValue) + Double(pg[1])))
    }

    @Test func theEnabledBlockLeavesItsOutputPointer() {
        let d = DelayDevice(ProcessState())
        let end: Int32? = 0x100F_012C + 4 * 63
        #expect(d.stackWord(end, 5) == end)
        #expect(d.stackWord(nil, 5) == nil)
        d.setParam(UInt8(DD.ctrlEnabled), 0)
        #expect(d.stackWord(end, 5) == 5)
    }
}

// ---------------------------------------------------------------- the frame's cases

/// Marks the global delay line: a value that is not the guard and the gate cleared.
/// (frame/tests.rs `dirty_delay_line`)
func dirtyDelayLine(_ p: ProcessState) {
    var l = p.delayLine
    for i in l.buf.indices {
        l.buf[i] = 0.5
    }
    l.gate = false
    p.setDelayLine(l)
}

/// (`assert_refilled`)
func expectRefilled(_ p: ProcessState, sourceLocation: SourceLocation = #_sourceLocation) {
    let l = p.delayLine
    #expect(l.gate, sourceLocation: sourceLocation)
    #expect(l.buf.allSatisfy { $0.bitPattern == guardValue.bitPattern }, sourceLocation: sourceLocation)
}

@Suite struct DelayFrameTests {
    @Test func msg53ReplacingASongRefillsTheDelayLine() {
        for a in [Activation.replacesCurrent(currentPlaying: false), .noneCurrent] {
            let e = Engine(sharedTables, Devices.implemented())
            let p = e.processState
            dirtyDelayLine(p)
            e.activate(a)
            expectRefilled(p)
        }
    }

    @Test func msg53OverAPlayingSongLeavesTheDelayLine() {
        // 0x1001BDCC: the current song's play flag set, the routine returns before slot 6
        let e = Engine(sharedTables, Devices.implemented())
        let p = e.processState
        dirtyDelayLine(p)
        let before = p.delayLine
        e.activate(.replacesCurrent(currentPlaying: true))
        let l = p.delayLine
        #expect(!l.gate)
        #expect(l.buf == before.buf)
    }

    @Test func msg33Reset() {
        let log = Log()
        let e = loudEngine()
        e.frame.devices.comp = Op("comp", log, { $0 })
        let p = e.processState
        e.frame.devices.delay = DelayDevice(p)
        var buf = [Int16](repeating: 0, count: 2 * 64)
        e.render(&buf, 40)
        e.frame.state.masterPeak = [0.5, 0.5]
        e.frame.state.send = Block(repeating: 0.25, count: blockLen)
        dirtyDelayLine(p)
        let before = e.state
        e.reset()
        // the delay's slot 5 (0x1000F4F0) runs slot 6: the global line refilled, the gate set
        expectRefilled(p)
        let s = e.state
        #expect(s.mixer.master == 0.0)
        #expect(s.mixer.masterTarget == before.mixer.masterTarget)
        #expect(s.mixer.masterPeak == [0.0, 0.0])
        #expect(s.mixer.send == Block(repeating: guardValue, count: blockLen))
        #expect(s.output.leftover == [Block](repeating: Block(repeating: 0, count: blockLen), count: 2))
        #expect(s.output.leftoverPos == 40)
        #expect(s.mixer.counter == before.mixer.counter)
        #expect(s.mixer.channels == before.mixer.channels)
        #expect(log.entries == ["comp.reset"])
    }

    @Test func theSavedBlocksAreTheLiveOnesInPatternModeAndTheCopiesInSongMode() {
        let d = Devices.implemented()
        // pattern mode: the queries reply with the live block
        d.channels[0].setParam(3, 40)
        d.delay.setParam(3, 11)
        d.mixer.setParam(6, 33)
        #expect(d.channels[0].savedBlock(false) == d.channels[0].live)
        #expect(d.delay.savedBlock(false) == d.delay.live)
        #expect(d.mixer.saved(false) == d.mixer.live)
        // song mode (slot 9 copies the live blocks), then the tracks and the panel move the live
        // values: the queries reply with the copies
        d.channels[0].setSongMode(true)
        d.delay.setSongMode(true)
        d.mixer.setSongMode(true)
        d.channels[0].setParam(3, 50)
        d.delay.setParam(3, 99)
        d.mixer.setParam(6, 90)
        d.mixer.live.master = 7
        d.mixer.live.channels[1].enabled = 0
        #expect(d.channels[0].live[3] == 50)
        #expect(d.channels[0].savedBlock(true)[3] == 40)
        #expect(d.delay.savedBlock(true)[3] == 11)
        let m = d.mixer.saved(true)
        #expect(m.channels[0].level == 33)
        // the master and the enables (no controller) are the live ones (0x10015635)
        #expect(m.master == 7 && m.channels[1].enabled == 0)
        // a placeholder has no block
        #expect(d.channels[2].savedBlock(true).isEmpty)
    }
}
