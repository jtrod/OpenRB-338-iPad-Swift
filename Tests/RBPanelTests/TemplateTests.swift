// The template of a new song: the tests of crates/orb-ui/src/template.rs (the bytes pinned by the
// Rust test's sha256s; its clipboard round trip is left out with the clipboard), and `load_new`.

import RBEngine
import RBPlayer
import RBTestKit
import Testing
@testable import RBPanel

@Suite struct TemplateTests {
    /// `files_are_the_copies_of_the_given_patterns`: the bytes of the given patterns.
    @Test func files_are_the_copies_of_the_given_patterns() {
        let want = [
            "78c37697710ef78f6e8da93350304d47979ee7fa795b181ee7e01396a6296aa2",
            "f3a44cdc291f53395a7682da73f47ba4971529bd5bfd7fbcaa87df652687eb79",
            "2e01f756a8a72c723431e62165921f53a00003459defdbc6ad1ade4adb719adc",
            "cc74796ac3a6eca603421a3f2120d0b260c66a37be74001f00f9e87b6f0302cb",
        ]
        for (r, bytes) in template_a1().enumerated() {
            #expect(sha256Hex(bytes) == want[r], "row \(r)")
        }
    }

    @Test func each_file_parses_for_its_row() {
        for (r, bytes) in template_a1().enumerated() {
            #expect(bytes.count == (r < 2 ? 98 : 194), "row \(r)")
            #expect(bytes[0] == 0, "shuffle off")
            #expect(bytes[1] == 16, "length 16")
        }
    }

    /// The new song holds the template in A1 of each row, the rest as a new song has it, and
    /// the panel shows pattern 1 of bank A.
    @Test func load_new_puts_the_template_in_a1() {
        let (link, _) = Link.make(Tables(), kit)
        var panel = Panel()
        let before = (0..<4).map { link.pattern($0, 1) }
        link.load_new(kit, &panel)
        for (r, bytes) in template_a1().enumerated() {
            #expect(Array(link.pattern(r, 0)) == bytes, "row \(r)")
            #expect(link.pattern(r, 1) == before[r], "row \(r), A2")
            #expect(panel.rows[r].pattern == 0)
        }
    }
}
