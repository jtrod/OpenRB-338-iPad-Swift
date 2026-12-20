// the panel's live messages. Follows the tests of
// crates/orb-engine/src/frame/edit.rs in crates/orb-engine/src/frame/tests.rs:
// `device_param_messages`, `mixer_messages`, `pattern_messages_303`, `pattern_messages_drums`,
// `a_step_edit_is_heard`, `panel_messages_record`.

import Testing
@testable import RBEngine
import RBTestKit

/// An engine with every device implemented on silent samples. (`edit_engine`)
private func editEngine() -> Engine {
    let s = try! SampleSet((0..<sampleCount).map { _ in Sample(audio: [Int16](repeating: 0, count: 16)) })
    return Engine(Tables(), Devices.implemented(samples: s))
}

/// The pattern array of a pattern device. (`patterns`)
private func patterns(_ e: Engine, _ d: Device) -> [UInt8] {
    var out: [UInt8] = []
    let ok = e.frame.devices.channels[Int(d.rawValue) - 1].patternsMut { out = $0 }
    precondition(ok)
    return out
}

@Suite struct EditTests {
    /// (`device_param_messages`)
    @Test func deviceParamMessages() {
        let e = editEngine()
        // 303 msg 40: controllers 0..8 as slot 11, 9 nothing, 10 the unused byte 10
        for c in UInt8(0)...8 {
            e.deviceParam(.tb303_1, c, 100 + c)
        }
        e.deviceParam(.tb303_1, 9, 55)
        e.deviceParam(.tb303_1, 10, 66)
        e.deviceParam(.tb303_1, 11, 77)
        let live = e.frame.devices.channels[0].live
        #expect(Array(live[..<9]) == [100, 101, 102, 103, 104, 105, 106, 107, 108])
        #expect(Array(live[9...]) == [0, 66, 0])
        // 808 msg 57: 0..28, 29 nothing, 30 the unused byte
        e.deviceParam(.tr808, 28, 9)
        e.deviceParam(.tr808, 29, 9)
        e.deviceParam(.tr808, 30, 9)
        e.deviceParam(.tr808, 31, 9)
        var l = e.frame.devices.channels[2].live
        #expect([l[28], l[29], l[30], l[31]] == [9, 0, 9, 0])
        // 909 msg 74: 20..22 permuted as slot 11, 29 flam, 30 nothing, 31 the unused byte
        e.deviceParam(.tr909, 20, 1)
        e.deviceParam(.tr909, 21, 2)
        e.deviceParam(.tr909, 22, 3)
        e.deviceParam(.tr909, 29, 4)
        e.deviceParam(.tr909, 30, 5)
        e.deviceParam(.tr909, 31, 6)
        e.deviceParam(.tr909, 32, 7)
        l = e.frame.devices.channels[3].live
        #expect(Array(l[20...]) == [3, 1, 2, 32, 127, 100, 64, 100, 64, 4, 0, 6, 0])
        // the effects: slot 11's controllers, nothing beyond
        for (d, n) in [(Device.delay, UInt8(5)), (.distortion, 3), (.pcf, 7), (.compressor, 3)] {
            let before = e.frame.devices.device(d).live
            for c in UInt8(0)...n {
                e.deviceParam(d, c, 11 + c)
            }
            let after = e.frame.devices.device(d).live
            for (c, (b, a)) in zip(before, after).enumerated() {
                let want = c < Int(n) ? 11 + UInt8(c) : b
                #expect(a == want, "\(d) byte \(c)")
            }
        }
        // the mixer has no {ctrl, v} message
        let m = (e.frame.devices.mixer.live, e.frame.devices.mixer.pattern)
        e.deviceParam(.mixer, 7, 1)
        #expect(e.frame.devices.mixer.live == m.0 && e.frame.devices.mixer.pattern == m.1)
    }

    /// (`mixer_messages`)
    @Test func mixerMessages() {
        let e = editEngine()
        let pattern = e.frame.devices.mixer.pattern
        e.mixerGlobal(0, 90)
        e.mixerGlobal(1, 3)
        e.mixerGlobal(2, 4)
        e.mixerGlobal(3, 9)
        e.mixerGlobal(4, 9)
        let l = e.frame.devices.mixer.live
        #expect(l.master == 90 && l.compId == 3 && l.pcfId == 4)
        for k in UInt8(0)...5 {
            e.mixerChannel(2, k, 10 + k)
        }
        e.mixerChannel(4, 1, 1)
        let ch = e.frame.devices.mixer.live.channels
        #expect(ch[2] == ChannelParams(enabled: 10, level: 11, pan: 12, send: 13, dist: 14))
        #expect(ch[0] == MixerParams().channels[0])
        #expect(ch[3] == MixerParams().channels[3])
        // live only
        #expect(e.frame.devices.mixer.pattern == pattern)
    }

    /// (`pattern_messages_303`)
    @Test func patternMessages303() {
        let e = editEngine()
        let base = patterns(e, .tb303_2)
        var want = base
        // msg 42: field 0 shuffle, 1 length, other fields nothing
        e.patternField(.tb303_2, 3, 0, 1)
        e.patternField(.tb303_2, 3, 1, 7)
        e.patternField(.tb303_2, 3, 2, 9)
        want[98 * 3] = 1
        want[98 * 3 + 1] = 7
        // msg 43: both header bytes
        e.patternHeader(.tb303_2, 4, (1, 5))
        want[98 * 4] = 1
        want[98 * 4 + 1] = 5
        // msg 45: fields 0..5 of a step; field 6 nothing
        for f in UInt8(0)...6 {
            e.stepField(.tb303_2, 5, 15, f, 20 + f)
        }
        for f in 0..<6 {
            want[98 * 5 + 2 + 6 * 15 + f] = 20 + UInt8(f)
        }
        // msg 46: a whole step; a wrong length is ignored
        e.step(.tb303_2, 6, 0, [1, 2, 3, 4, 5, 6])
        e.step(.tb303_2, 6, 1, [1, 2, 3])
        want.replaceSubrange((98 * 6 + 2)..<(98 * 6 + 8), with: [1, 2, 3, 4, 5, 6])
        // msg 44: a whole pattern
        let pat = (0..<98).map { UInt8($0) }
        e.pattern(.tb303_2, 31, pat)
        e.pattern(.tb303_2, 30, Array(pat[..<97]))
        want.replaceSubrange((98 * 31)..., with: pat)
        // unbounded steps land in the next pattern, beyond the array nothing
        e.stepField(.tb303_2, 7, 16, 0, 99)
        want[98 * 7 + 2 + 96] = 99
        e.stepField(.tb303_2, 31, 16, 0, 99)
        e.patternField(.tb303_2, 32, 0, 99)
        e.pattern(.tb303_2, 32, pat)
        #expect(patterns(e, .tb303_2) == want)
        // the other 303 is untouched
        #expect(patterns(e, .tb303_1) == base)
    }

    /// (`pattern_messages_drums`)
    @Test func patternMessagesDrums() {
        let e = editEngine()
        for d in [Device.tr808, .tr909] {
            var want = patterns(e, d)
            e.patternField(d, 2, 1, 12)
            want[194 * 2 + 1] = 12
            e.patternHeader(d, 1, (1, 3))
            want[194] = 1
            want[195] = 3
            // msgs 62 / 79: any instrument byte (12 is the next step's accent)
            e.stepField(d, 0, 3, 11, 3)
            e.stepField(d, 0, 3, 12, 2)
            want[2 + 12 * 3 + 11] = 3
            want[2 + 12 * 4] = 2
            // msgs 63 / 80
            let st = (1...12).map { UInt8($0) }
            e.step(d, 9, 15, st)
            e.step(d, 9, 14, Array(st[..<6]))
            want.replaceSubrange((194 * 9 + 2 + 12 * 15)..<(194 * 10), with: st)
            // msgs 61 / 78
            let pat = [UInt8](repeating: 1, count: 194)
            e.pattern(d, 0, pat)
            e.pattern(d, 5, Array(pat[..<98]))
            want.replaceSubrange(0..<194, with: pat)
            #expect(patterns(e, d) == want, "\(d)")
        }
        // the mixer and the effects have no patterns
        let before = e.frame.devices.delay.live
        e.patternField(.delay, 0, 0, 1)
        e.stepField(.mixer, 0, 0, 0, 1)
        #expect(e.frame.devices.delay.live == before)
    }

    /// A pattern edit is heard the next time the step plays: the 303 plays the edited note.
    /// (`a_step_edit_is_heard`)
    @Test func aStepEditIsHeard() {
        func render(_ edit: Bool) -> [Int16] {
            let e = editEngine()
            e.setSongMode(0)
            // pattern 0, step 0: a note (rest off) at note 0 or 12
            e.stepField(.tb303_1, 0, 0, 5, 0)
            if edit {
                e.stepField(.tb303_1, 0, 0, 0, 12)
            }
            e.play()
            var buf = [Int16](repeating: 0, count: 2 * 4096)
            e.render(&buf, 4096)
            return buf
        }
        let (a, b) = (render(false), render(true))
        #expect(a.contains { $0 != 0 })
        #expect(a != b)
    }

    /// (`panel_messages_record`)
    @Test func panelMessagesRecord() {
        let e = editEngine()
        func recorded(_ d: Device) -> [[Int32]] {
            e.frame.seq.recorded(Int(d.id)).map { [$0.tick, Int32($0.ctrl), Int32($0.value)] }
        }
        e.setSongMode(1)
        e.locate(1000)
        // record off: nothing
        e.deviceParam(.tb303_1, 3, 77)
        #expect(recorded(.tb303_1).isEmpty)
        e.setRecord(1)
        #expect(e.recording)
        for c: UInt8 in [3, 8, 9, 10, 11] {
            e.deviceParam(.tb303_1, c, 70 + c)
        }
        for c: UInt8 in [28, 29, 30] {
            e.deviceParam(.tr808, c, 1)
            e.deviceParam(.tr909, c, 2)
        }
        e.deviceParam(.delay, 5, 9)
        e.deviceParam(.distortion, 3, 9)
        e.deviceParam(.mixer, 7, 9)
        e.mixerGlobal(0, 50)
        e.mixerGlobal(1, 1)
        e.mixerChannel(1, 2, 60)
        e.mixerChannel(1, 0, 0)
        // stopped at 1000: down to 984 (the 303's pattern would go to the bar, 768)
        #expect(recorded(.tb303_1) == [[984, 8, 78], [984, 3, 73]])
        #expect(recorded(.tr808) == [[984, 28, 1]])
        #expect(recorded(.tr909) == [[984, 29, 2], [984, 28, 2]])
        #expect(recorded(.delay) == [[984, 5, 9]])
        #expect(recorded(.distortion) == [[984, 3, 9]])
        #expect(recorded(.mixer) == [[984, 13, 60], [984, 1, 1]])
        // record off: merged into the tracks, and chased (the 303's controller 3 is 73 live)
        e.setRecord(0)
        #expect(Device.all.allSatisfy { recorded($0).isEmpty })
        #expect(
            e.frame.seq.events(Int(Device.tb303_1.id)).contains {
                $0.tick == 984 && $0.ctrl == 3 && $0.value == 73
            })
        #expect(e.frame.devices.channels[0].live[3] == 73)
    }
}
