# Fixtures/rb1x: renders of the synthetic ReBirth 1.x songs

`renders.json` holds, for each seed of `rb1xSeeds` (Sources/RBTestKit/RB1xSongs.swift, the port
of `song(seed)` in the Rust repo's `crates/orb-engine/tests/rb1x_messages.rs`):

- `song_sha256`: the sha256 of the song file the Swift generator makes. It pins the port's
  output; nothing claims it equals the Rust generator's bytes.
- `wav_sha256`: the sha256 of the Rust clone's render of that file at idle 0 on the built-in
  kit. `RB1xRenderTests` checks the Swift engine's render against it.

Made once on 2026-12-12 with the Rust repo at commit `4b3c4009ea160d0fc3565d6d2e2bc135ba47c85a`
(branch `ipad`), built outside the repository so that it stays unchanged:

```
CARGO_TARGET_DIR=$SCRATCH/orb-target cargo build --release --locked -p orb-cli --bin orb
OPENRB_RB1X_OUT=$SCRATCH/rb1x swift test --filter RB1xRenderTests   # writes <seed>.rbs
cd $SCRATCH/rb1x
for s in 1 305419896 3735928559; do
  env -u ORB_MOD_DIR $SCRATCH/orb-target/release/orb render --idle-blocks 0 -o $s.wav $s.rbs
  shasum -a 256 $s.rbs $s.wav
done
```

The generator fills the whole song block with random bytes, so the tempo, the song mode and the
pattern numbers are random: the renders are short (0, 122 and 75 frames). For seed 1, `orb`
warns that the original's render call faults (the 808's pattern 105 has length 0 and divides
by zero) and leaves its output unwritten, which the Swift engine reproduces. The full check of
the 1.x import is a full song collection (`OwnerSongsTests`).

## `originals/`: songs made with ReBirth 1.x

Six songs of the public song collection (`pingw33n/rb-songs` at commit
`fc367683b9c7`, the collection `Corpus/refs/thirdparty_songs.json` lists), from the
Propellerhead FTP server's folders: three of version 3.1 and three of 3.2, one with heavy
automation (`DigEerieDoo.RBS`, the largest 1.x file of the collection). `originals.json` gives
each file's path in the collection, its version, its sha256 and `render_sha256`, the original
DLL's render at idle 0 on the built-in kit, copied from `thirdparty_songs.json`.
`RB1xRenderTests.rendersAsTheOriginal` checks the Swift engine's render against it, in every
test run; the whole collection is `OwnerSongsTests`.

Each entry's `usri` is the song information a save copies (`Usri1x::of` of the Rust repo's
`crates/orb-cli/src/info.rs`: the title, the text with its `\r\n`, the web page and
show-on-open), which `RB1xUsriTests` checks the Swift port against. `orb info --json` does not
print show-on-open and turns `\r\n` into `\n`, so the values were exported once on 2026-12-12,
with the Rust repo at the same commit, by a small program built outside the repository that
prints `Usri1x::of` of each file as JSON (a `[workspace]` package in the scratchpad with path
dependencies on `crates/orb-cli` and `crates/rbs`, the repo's `Cargo.lock` and
`rust-toolchain.toml` copied in, `cargo run --release --offline -- originals/*.RBS`), merged
into `originals.json` with `jq`.
