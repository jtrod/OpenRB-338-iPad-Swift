// crates/orb-ui/tests/gain_reduction.rs. The compressor's
// gain-reduction LEDs follow the engine's gain byte as the original's bar from the left: five
// LEDs for the idle compressor on the master, none with the master's COMP switch off.
//
// As the Rust test, it opens the new song first (`Link.load_new`, the template's patterns in A1),
// the app's startup song.

import RBEngine
import RBPlayer
import RBTestKit
import Testing
@testable import RBPanel

/// Runs `n` engine calls of the audio callback.
private func calls(_ audio: Audio, _ n: Int) {
    var out = [Int16](repeating: 0, count: 2 * audio.callFrames)
    for _ in 0..<n {
        audio.renderI16(&out)
    }
}

/// The lit LEDs of the main panel, left to right, by their part names.
private func lit(_ panel: Panel) -> [Bool] {
    let all = controls()
    return (1...9).map { i in
        let c = all.first { $0.id == "comp.gr\(i)" }!
        return !panel.part_name(c, false, 0.0).hasPrefix("gr_led_off_")
    }
}

@Suite struct GainReductionTests {
    @Test func the_master_comp_switch_turns_the_bar_off() {
        let (link, audio) = Link.make(Tables(), kit)
        var panel = Panel()
        link.load_new(kit, &panel)
        // the new song routes the compressor to the master; make sure it is on
        if !panel.toggle_on("master.comp") {
            panel.press("master.comp", 0.0)
        }
        link.sync(&panel)
        calls(audio, 64)
        link.sync(&panel)
        #expect(panel.toggle_on("master.comp"))
        // silence: the compressor's gain rises toward unity (byte 18), LEDs 1 to 5 (16..=25)
        #expect((16...18).contains(panel.gr_byte), "byte \(panel.gr_byte)")
        #expect(gr_lit(panel.gr_byte) == 5)
        #expect(lit(panel) == [true, true, true, true, true, false, false, false, false])

        // the master's COMP off: the engine clears the byte, no LED is lit
        panel.press("master.comp", 0.0)
        link.sync(&panel)
        calls(audio, 64)
        link.sync(&panel)
        #expect(!panel.toggle_on("master.comp"))
        #expect(panel.gr_byte == 0)
        #expect(lit(panel) == [Bool](repeating: false, count: 9))
    }
}
