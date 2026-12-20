# Format documents and copied data

Copied from the Rust repo's `docs/` at commit `1730dd793bdf92332ce22e2c2b7d412f257377fb`:

- `RBS42.txt`: the RBS 4.2 song file format.
- `song_load.md`: how ReBirth loads a song; section 10 is the errata of `RBS42.txt` that the
  reader follows.
- `rbm.md`: the mod file format (`.rbm`): the container, the key table, the descrambling, the
  sample slots, recrypting and the standard mod.
- `initial_investigation.md`: the engine's first analysis: the numerics rules (section 4), the
  export length (section 3) and the tables (sections 6 to 8, 10).
- `export_state.md`: the state an export depends on, how the original's export runs, and how
  `rbhost` reproduces it (the reference corpus's renders).
- `midi.md`: the original's MIDI input and what the clone does with it; section 5 is the note
  mode of the TB-303 and the TR-808.

| File | SHA-256 |
|---|---|
| `initial_investigation.md` | `f6ae3ecd7911ea6b562b837dba4097a337767ca7c4bd67e372e11588acd68377` |
| `export_state.md` | `57550505dc48b9fa785eec5da1cb5331431acbab36e1dbdd901b2cfe9ee110e2` |
| `midi.md` | `55ac867a0f19435e68114676c3fc9426ec6b998aaf8a2d71e8d0dcdd9300ed40` |

Copied from the same commit into `Sources/RBMod/Resources/`, with
`git archive`:

| File | From | SHA-256 |
|---|---|---|
| `Standard.rbm` | `assets/Standard.rbm` | `6355b5f14fc2ebfe7ed9e6e42208f97817f96c5e30ed42fdca4205d3cdab5fbe` (`rbm.md` section 13) |
| `rb20ful_window.bin` | `crates/rbm/src/rb20ful_window.bin` | `2c292d920763bc50b058feb019eccc839369528aa92ac4cab3935b8c744956bc` (`embedded.rs` `WINDOW_SHA256`) |

Both are Propellerhead material, committed here as in OpenRB-338: the standard mod is the original's built-in kit as a recrypted mod, and the
window is 2,047 bytes of `RB20FUL.DAT` that every recrypted mod is descrambled with.
