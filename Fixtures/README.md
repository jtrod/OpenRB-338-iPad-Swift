# Fixtures

## `song-models/`

The decoded model of every song in `Corpus/songs/`, as JSON, one file per song at the same
relative path (`Corpus/songs/shipped/X.rbs` → `song-models/shipped/X.json`). They were exported
once, on 2026-12-11, with the Rust repo's `tools/rbs.py json` (its reference decoder, the one
the Rust repo's own `crates/rbs/tests/corpus.rs` compares its model with) at Rust repo commit
`1730dd793bdf92332ce22e2c2b7d412f257377fb`, with Python 3.14.6, and re-dumped without
indentation to keep them small (the output is otherwise unchanged). The tests only read these
files; nothing in this repository runs the export.

The command, from the repository root, with `RB` the Rust repo's checkout:

```sh
cd Corpus/songs && find . -name '*.rbs' -print0 | while IFS= read -r -d '' f; do
  rel=${f#./}; out="../../Fixtures/song-models/${rel%.rbs}.json"
  mkdir -p "$(dirname "$out")"
  python3 -I -B "$RB/tools/rbs.py" json "$f" |
    python3 -I -B -c 'import json,sys; json.dump(json.load(sys.stdin), sys.stdout, separators=(",", ":")); print()' > "$out"
done
```

The shape: `version` ("major.minor"), `head` (`copyright`), `glob`, `usri`, `mixer`, `delay`,
`pcf`, `dist`, `comp` (`values` by parameter name), `tb303` (two, with `params` by name and 32
`patterns`), `tr808` and `tr909` (`params` by name, 32 `patterns` whose `steps` are 16 rows of
12 columns), and `tracks` by track name, each a list of `{pos, ctrl, value}` where `ctrl` is the
controller's name when it has one and its number otherwise. Bytes the model does not name are
not in the JSON; the round-trip test covers them.

## `mod-models/`

`Standard.json`: the decoded model of the standard mod (`Sources/RBMod/Resources/Standard.rbm`),
exported once on 2026-12-11 with the Rust repo's `crates/rbm` at
commit `1730dd793bdf92332ce22e2c2b7d412f257377fb`, Rust 1.99.1. It holds the file's size and
SHA-256, the warnings, the INFO fields, `is_standard`, the key sums and pages, the known bytes
of the embedded key table, every chunk (ordinal, tag, offset, size, name, name length) with,
for each EMBF, its reader (`dll` or `exe`), its key, and the size and SHA-256 of its
descrambled file (the bytes after the name), and the 46 slots (`load_all_samples`) with the
frame count and the SHA-256 of the audio (the frames without the 512 padding samples, as
little-endian 16-bit integers).

The Rust repo has no command that prints these, and it is read-only from here, so the export
is an example program added to a copy of it, built and run outside both repositories:

```sh
X=$(mktemp -d)
git -C ~/Developer/rebirth archive 1730dd793bdf92332ce22e2c2b7d412f257377fb | tar -x -C "$X"
mkdir -p "$X/crates/rbm/examples"   # then write export_fixture.rs below into it
(cd "$X" && CARGO_TARGET_DIR="$X/target" cargo build --offline -p rbm --example export_fixture)
"$X/target/debug/examples/export_fixture" "$X/assets/Standard.rbm" > Fixtures/mod-models/Standard.json
```

With `--dir DIR` instead of a mod, the same program writes, for every `.rbm` of `DIR`, the
outcome of loading its samples over the built-in kit and the frames and SHA-256 of each slot.
That output is not committed (the mods are not); the opt-in test of `RBModTests` compares with
it when `OPENRB_MOD_REF` names it (see `README.md`).

`crates/rbm/examples/export_fixture.rs`:

```rust
//! One-time export for the Swift port (OpenRB-338-iPad-Swift): the decoded model
//! of a mod as JSON. Not part of the Rust repo.
//!
//! `export_fixture MOD`: the chunks, the INFO, the key sums and pages, each EMBF's descrambled
//! file (`Rbm::file`, the bytes after the name) as size and SHA-256, and the 46 slots
//! (`load_all_samples`) as frames and the SHA-256 of `audio()` (frames only, no padding) as
//! little-endian i16.
//!
//! `export_fixture --dir DIR`: for every .rbm of DIR (sorted by name), the outcome of loading
//! its samples over the built-in kit with the embedded key table, and per slot whether it is
//! the mod's, its frames and the SHA-256 of its audio.

use rbm::*;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

fn hex(b: &[u8]) -> String {
    Sha256::digest(b).iter().map(|x| format!("{x:02x}")).collect()
}

fn audio_sha(s: &orb_engine::samples::Sample) -> String {
    let b: Vec<u8> = s.audio().iter().flat_map(|v| v.to_le_bytes()).collect();
    hex(&b)
}

fn tag(t: &[u8; 4]) -> String {
    assert!(t.iter().all(|c| (0x20..0x7f).contains(c)), "tag {t:?} is not printable");
    t.iter().map(|&c| c as char).collect()
}

fn one(path: &str) -> Value {
    let data = std::fs::read(path).unwrap();
    let r = Rbm::parse(data.clone()).unwrap();
    let t = KeyTable::embedded(&r).expect("recrypted");
    assert!(r.all_covered(&t));
    let chunks: Vec<Value> = r
        .chunks()
        .iter()
        .map(|c| {
            let mut v = json!({"ordinal": c.ordinal, "tag": tag(&c.tag), "offset": c.offset,
                "size": c.size, "name": c.name, "name_len": c.name_len});
            if &c.tag == b"EMBF" {
                let f = r.file(c, &t).unwrap();
                v["reader"] = json!(match r.reader(c) { Reader::Dll => "dll", Reader::Exe => "exe" });
                v["key"] = json!(r.chunk_key(c));
                v["file_size"] = json!(f.len());
                v["file_sha256"] = json!(hex(&f));
            }
            v
        })
        .collect();
    let set = r.load_all_samples(&t).unwrap();
    let slots: Vec<Value> = (orb_engine::samples::FIRST_ID..=orb_engine::samples::LAST_ID)
        .map(|id| {
            let s = set.get(id);
            json!({"id": id, "name": slot_name(id), "frames": s.frames(), "sha256": audio_sha(s)})
        })
        .collect();
    let info = r.info().map(|i| json!({"text": i.text, "ftp": i.ftp, "web": i.web,
        "name": i.name, "version": i.version.map(|(a, b, c)| vec![a, b, c])}));
    json!({"file_size": data.len(), "file_sha256": hex(&data), "warnings": r.warnings(),
        "info": info, "is_standard": r.is_standard(), "key_sums": r.key_sums(),
        "key_pages": r.key_pages(), "known": t.known(), "chunks": chunks, "slots": slots})
}

fn dir(path: &str) -> Value {
    let builtin = standard::builtin_samples();
    let mut names: Vec<_> = std::fs::read_dir(path).unwrap()
        .map(|e| e.unwrap().path())
        .filter(|p| p.extension().is_some_and(|x| x.eq_ignore_ascii_case("rbm")))
        .collect();
    names.sort();
    let mods: Vec<Value> = names.iter().map(|p| {
        let name = p.file_name().unwrap().to_string_lossy().to_string();
        let data = std::fs::read(p).unwrap();
        let out = (|| -> Result<Value, String> {
            let r = Rbm::parse(data.clone()).map_err(|e| e.to_string())?;
            let t = KeyTable::embedded(&r).ok_or("not recrypted")?;
            let l = r.load_samples(&t, &builtin).map_err(|e| e.to_string())?;
            let slots: Vec<Value> = (orb_engine::samples::FIRST_ID..=orb_engine::samples::LAST_ID)
                .map(|id| { let s = l.set.get(id);
                    json!({"id": id, "from_mod": l.is_from_mod(id), "frames": s.frames(), "sha256": audio_sha(s)}) })
                .collect();
            Ok(json!({"slots": slots, "all_covered": r.all_covered(&t)}))
        })();
        match out {
            Ok(mut v) => { v["file"] = json!(name); v["sha256"] = json!(hex(&data)); v["outcome"] = json!("ok"); v }
            Err(e) => json!({"file": name, "sha256": hex(&data), "outcome": "error", "error": e}),
        }
    }).collect();
    json!({"mods": mods})
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let v = if a.len() == 3 && a[1] == "--dir" { dir(&a[2]) } else { one(&a[1]) };
    println!("{}", serde_json::to_string(&v).unwrap());
}
```

## `tables/` and `tb303_nodelay.json`

Copied with no change from the Rust repo at commit `1730dd793bdf92332ce22e2c2b7d412f257377fb`, with `git archive`:

- `tables/` is `crates/orb-engine/tests/fixtures/tables/`: the original DLL's run-time tables,
  dumped once from the running DLL. `tables/README.md` and `tables/manifest.json` say how and
  what each file holds. The engine's table tests compare every generated entry with them, bit
  for bit. Like the standard mod, this is Propellerhead material, committed as in the Rust repo.
- `tb303_nodelay.json` is `crates/orb-engine/tests/fixtures/tb303_nodelay.json`: the sha256 of
  the original's renders (by `rbhost`) of the 36 TB-303 songs with the delay switched off. Its
  `note` says how the variants are made; the tests make them the same way.

| File | SHA-256 |
|---|---|
| `tables/README.md` | `654037f0bd51d614ba0521944aa7a8c0c4c28b8cfbb0c233170c26d804e0531d` |
| `tables/manifest.json` | `242f6b1211d757063f57bc875d424df567132d7c635dd97460284bb80d7714fb` |
| `tables/.gitattributes` | `c7c6541111ee53947140bac154f1275c6b1b244c40c045b190662f23226509c9` |
| `tables/dist_w.bin` | `7b05325bd7e28d1196825fdab62a1d19239d7ef9b8991b7a6809dfdb93618146` |
| `tables/dt909.bin` | `d6a51b4960c89ede439019857a86b5b688836e6c396239e7bac0ff364f755b5a` |
| `tables/filt303.bin` | `21ac45c9f74bdb9dc43f41055bb92326d93e8c4f7c01f8f1f6339f134f0d9295` |
| `tables/pan.bin` | `c8f87aa8262d61840bde0d8a4d818117567ecac29a352e40a1bc6925ca49e410` |
| `tables/pcf_bp.bin` | `15741b3c3caa296193d55d53ffccb27c13df338254e699b8737fac95f7831765` |
| `tables/pcf_lp.bin` | `ddeb69a559a5ad2e37647ae53819a6f81976999f796bfb9e22c11ae103c168f5` |
| `tables/pitch303.bin` | `2f343d38eb8662495cc33bfe86a2975d4c90faa2c9298caf6981518a58a80aae` |
| `tables/smooth303.bin` | `52b162bb48ec397cff335f1061613f78f7a5f225441e3dbb3aa448bc2e6410a1` |
| `tables/smooth_pcf.bin` | `52b162bb48ec397cff335f1061613f78f7a5f225441e3dbb3aa448bc2e6410a1` |
| `tables/t.bin` | `d6f73f16a989bd64f26defecbe5d0dba4b76e5d399287c551079219637db3e13` |
| `tables/t808.bin` | `0e9c43ac0e9156571812ce979cbcd0f03efe75db7ae3f639c14f22f83584712c` |
| `tables/t909.bin` | `df78c91c48e53ff66956e330e85bcc0b216ca80ba4290412ae562c7f6de2c75d` |
| `tb303_nodelay.json` | `741045260e30e40c8c50b93a7e2ddd6f7a82c761cc39d406b114ec1344626c05` |
