// the audio check (crates/rbm/src/dat.rs), the sample slots
// (`load_samples`, crates/rbm/tests/rbm.rs) and the built-in kit (standard.rs).

import Foundation
import Testing
@testable import RBEngine
@testable import RBMod

@Suite struct AudioCheckTests {
    /// rbm.rs `good_files_pass_the_checks_past_byte_1024` (the shares)
    @Test func rampsAreNotNoiseAndNoiseIs() throws {
        let ramp = try #require(fileJumpShare(aiff(2000, 0)))
        #expect(ramp < 0.01)
        let n = try #require(fileJumpShare(noiseAiff(3000, 4)))
        #expect((0.45..<0.7).contains(n))
        #expect(fileJumpShare([UInt8](repeating: 0, count: 1023)) == nil)
        #expect(fileJumpShare([UInt8](repeating: 0, count: 1024 + 2 * 63)) == nil)  // 63 samples
        #expect(fileJumpShare([UInt8](repeating: 0, count: 1024 + 2 * 64 + 1)) == 0)
        #expect(jumpShare([0, 20000] + [Int16](repeating: 20000, count: 63)) == 1.0 / 64)
    }

    @Test func aModIsNoiseWhenMostOfAtLeastFourFilesAre() throws {
        #expect(!audioIsNoise([0.5, 0.5, 0.5]))  // too few files
        #expect(!audioIsNoise([0.5, 0.5, 0, 0]))  // half is not most
        #expect(audioIsNoise([0.5, 0.5, 0.5, 0]))
        #expect(!audioIsNoise([0.3, 0.3, 0.3, 0.3]))  // above 0.3, not at it
        try checkAudio([("a", 0.5), ("b", 0.0), ("c", 0.0), ("d", 0.0)])
        #expect(throws: RbmError.wrongKey("4 of its 5 sample files are noise (a, b, c, ...)")) {
            try checkAudio([("a", 0.5), ("b", 0.5), ("c", 0.5), ("d", 0.5), ("e", 0)])
        }
    }
}

@Suite struct SlotTests {
    /// rbm.rs `samples_map_by_name_with_builtin_fallback`
    @Test func samplesMapByNameWithBuiltinFallback() throws {
        let files: [(String, [UInt8])] = [
            ("12017.JPG", [UInt8](repeating: 0xFF, count: 3001)),
            ("tr808bd.AIF", aiff(900, 5)), ("TR808SD1.aif", aiff(100, 9)),
            ("TR909rcy.aif", aiff(1500, 3)), ("Startup.aif", aiff(777, 11)),
            ("TR808BD.aif", aiff(600, 99)),
        ]
        let (data, table) = try syntheticMod(files)
        let bi = testBuiltin()
        let l = try Rbm.parse(data).loadSamples(table, builtin: bi)
        let fromMod: [(UInt16, [UInt8])] = [(1000, files[1].1), (1001, files[2].1), (1045, files[3].1), (1024, files[4].1)]
        for (id, f) in fromMod {
            #expect(l.isFromMod(id))
            #expect(l.set.get(id) == (try Sample(aiff: f)))
        }
        var nMod = 0
        for id in firstSampleID...lastSampleID {
            if l.isFromMod(id) { nMod += 1 } else { #expect(l.set.get(id) == bi.get(id)) }
        }
        #expect(nMod == fromMod.count)
        #expect(!l.isFromMod(0) && !l.isFromMod(2000))
        // A mod with no samples at all is the built-in set.
        let (d2, t2) = try syntheticMod([("12017.JPG", [UInt8](repeating: 1, count: 10))])
        #expect(try Rbm.parse(d2).loadSamples(t2, builtin: bi).set == bi)
    }

    /// Spec: "A mod with some of the samples": three slots from the mod, 43 built in.
    @Test func aModWithThreeSlots() throws {
        let (data, table) = try windowMod([("TR808CB.aif", aiff(1200, 1)), ("TR909ohh.aif", aiff(5000, 2)), ("TR808N3.aif", aiff(80, 3))])
        let l = try Rbm.parse(data).loadSamples(table, builtin: testBuiltin())
        let ids = (firstSampleID...lastSampleID).filter(l.isFromMod)
        #expect(ids == [1008, 1010, 1043])
        #expect(l.set.get(1043).frames == 5000)
    }

    /// Spec: "A sample that is not usable audio". (rbm.rs `bad_sample_is_an_error`)
    @Test func aBadSampleIsAnErrorThatNamesIt() throws {
        let (data, table) = try syntheticMod([("TR808BD.aif", [UInt8](repeating: 0x55, count: 3000))])
        let e = modError { () throws(RbmError) in _ = try Rbm.parse(data).loadSamples(table, builtin: testBuiltin()) }
        #expect(e == .sample("TR808BD.aif", "not an AIFF file (no FORM header)"))
    }

    /// Spec: "A mod whose audio is noise". (rbm.rs `loading_refuses_a_recrypted_noise_mod`,
    /// `one_noise_drum_is_not_a_wrong_key`)
    @Test func aModOfNoiseIsRefused() throws {
        let slots = ["TR808BD.aif", "TR808SD1.aif", "TR808SD2.aif", "TR808SD3.aif", "TR808SD4.aif"]
        var files = slots.enumerated().map { ($0.1, aiff(2000 + 100 * $0.0, Int16($0.0))) }
        files[1].1 = noiseAiff(3000, 5)  // a noise drum
        files[2].1 = noiseAiff(3000, 6)  // two of five are not most of them
        var (data, table) = try windowMod(files)
        _ = try Rbm.parse(data).loadSamples(table, builtin: testBuiltin())
        files[3].1 = noiseAiff(3000, 7)  // three are
        (data, table) = try windowMod(files)
        let e = modError { () throws(RbmError) in _ = try Rbm.parse(data).loadSamples(table, builtin: testBuiltin()) }
        guard case .wrongKey(let m) = e else { Issue.record("\(String(describing: e))"); return }
        #expect(m.hasPrefix("3 of its 5 sample files are noise"))
        // and a mod descrambled with the wrong key file is refused the same way
        let clearFiles = slots.enumerated().map { ($0.1, aiff(3000, Int16($0.0))) }
        let (good, _) = try syntheticMod(clearFiles)
        let wrong = try KeyTable.fromBytes(noise(4096, 1))
        let e2 = modError { () throws(RbmError) in _ = try Rbm.parse(good).loadSamples(wrong, builtin: testBuiltin()) }
        if case .wrongKey = e2 {} else { Issue.record("\(String(describing: e2))") }
    }
}

@Suite struct BuiltinKitTests {
    /// Spec: "The standard mod's samples" and "The built-in samples".
    @Test func theStandardModsSlotsAndTheBuiltinKit() throws {
        let r = try Standard.mod()
        let t = try r.keyTable(from: nil)
        let all = try r.loadAllSamples(t)
        let slots = standardFixture["slots"] as! [[String: Any]]
        #expect(slots.count == 46)
        for want in slots {
            let id = UInt16(want["id"] as! Int)
            #expect(slotName(id) == want["name"] as? String)
            #expect(all.get(id).frames == want["frames"] as! Int, "\(id)")
            #expect(audioSHA(all.get(id)) == want["sha256"] as! String, "\(id)")
        }
        let l = try r.loadSamples(t, builtin: testBuiltin())
        #expect((firstSampleID...lastSampleID).allSatisfy(l.isFromMod))
        #expect(l.set == all)
        #expect(try Standard.builtinSamples() == all)
        #expect(r.isStandard)
        #expect(Standard.builtinFile("tr808bd.aif").map { try? Sample(aiff: $0) } == all.get(1000))
        #expect(Standard.builtinFile("nope") == nil)
    }
}

/// Opt-in: the author's mods. `OPENRB_MOD_DIR` names a folder of mods (skipped when it
/// is not set); `OPENRB_RB20FUL` names the key file for mods that are not recrypted; when
/// `OPENRB_MOD_REF` names the output of the Rust export's `--dir` (Fixtures/README.md), each
/// mod's outcome and slots must equal it.
@Suite struct OwnerModsTests {
    static let dir = ProcessInfo.processInfo.environment["OPENRB_MOD_DIR"]

    @Test(.enabled(if: dir != nil, "OPENRB_MOD_DIR is not set"))
    func theOwnersMods() throws {
        let env = ProcessInfo.processInfo.environment
        let dir = URL(fileURLWithPath: try #require(Self.dir))
        let dat = env["OPENRB_RB20FUL"].map { FileKeySource(url: URL(fileURLWithPath: $0)) }
        var ref: [String: [String: Any]] = [:]
        if let p = env["OPENRB_MOD_REF"] {
            let j = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: p))) as! [String: Any]
            for m in j["mods"] as! [[String: Any]] {
                ref[m["file"] as! String] = m
            }
        }
        let builtin = try Standard.builtinSamples()
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "rbm" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var loaded = 0, refused = 0, compared = 0
        for url in files {
            let name = url.lastPathComponent
            guard let data = try? Data(contentsOf: url) else {
                Issue.record("\(name): cannot be read")
                continue
            }
            let result = Result { () throws(RbmError) -> LoadedSamples in
                let r = try Rbm.parse([UInt8](data))
                return try r.loadSamples(try r.keyTable(from: dat), builtin: builtin)
            }
            switch result {
            case .success: loaded += 1
            case .failure(let e):
                refused += 1
                if dat != nil { Issue.record("\(name): \(e)") }
            }
            guard let want = ref[name] else { continue }
            compared += 1
            switch (result, want["outcome"] as! String) {
            case (.success(let l), "ok"):
                for s in want["slots"] as! [[String: Any]] {
                    let id = UInt16(s["id"] as! Int)
                    #expect(l.isFromMod(id) == s["from_mod"] as! Bool, "\(name) \(id)")
                    #expect(l.set.get(id).frames == s["frames"] as! Int, "\(name) \(id)")
                    #expect(audioSHA(l.set.get(id)) == s["sha256"] as! String, "\(name) \(id)")
                }
            case (.failure, "error"): break
            default: Issue.record("\(name): the outcome differs from the Rust reference")
            }
        }
        print("OPENRB_MOD_DIR: \(files.count) mods, \(loaded) loaded, \(refused) refused, \(compared) compared with the reference")
        #expect(loaded + refused == files.count)
    }
}
