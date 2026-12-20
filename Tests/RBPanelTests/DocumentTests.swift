// the tests of crates/orb-ui/src/document.rs `mod tests`,
// ported by name (`save_after_save_as_writes_to_the_chosen_file` is with the session's).

import Foundation
import RBEngine
import RBMod
import RBSong
import Testing

@testable import RBPanel

@Suite struct DocumentTests {
    func ev(_ tick: Int32) -> RBEngine.Event {
        RBEngine.Event(tick: tick, ctrl: 6, value: 1)
    }

    @Test func engine_tracks_become_positions() {
        var s = RBSong.Song.empty()
        var tracks = [[RBEngine.Event]](repeating: [], count: 9)
        tracks[0] = [ev(0), ev(24), ev(768)]
        set_engine_tracks(&s, tracks)
        #expect(s.tracks[0].events.map(\.pos) == [0, 1, 32])
    }

    #if DEBUG
    /// A debug precondition: release builds leave it out.
    @Test func unsorted_engine_tracks_are_a_model_bug() async {
        await #expect(processExitsWith: .failure) {
            var s = RBSong.Song.empty()
            var tracks = [[RBEngine.Event]](repeating: [], count: 9)
            tracks[2] = [RBEngine.Event(tick: 48, ctrl: 6, value: 1),
                         RBEngine.Event(tick: 24, ctrl: 6, value: 1)]
            set_engine_tracks(&s, tracks)
        }
    }
    #endif

    @Test func a_new_document_is_untitled_on_the_built_in_kit() {
        let d = Document.new()
        #expect(d.name == "Untitled")
        #expect(d.path == nil && !d.modified && !d.is_1x)
        #expect(d.mod_name == standardName)
        #expect(d.source == RBSong.Song.empty())
    }
}
