// The synthetic ReBirth 1.x songs of crates/orb-engine/tests/rb1x_messages.rs (`Rng`, `song`):
// a pseudo-random song block and every mapped controller of tracks 2..5, with enough events to
// flush a track buffer mid-walk. Fixtures/rb1x/renders.json holds their renders by the Rust
// clone.

import CryptoKit
import Foundation
import RBSong

/// xorshift32. (rb1x_messages.rs `Rng`)
public struct Xorshift32 {
    public var state: UInt32

    public init(_ seed: UInt32) {
        state = seed
    }

    public mutating func next() -> UInt32 {
        state ^= state << 13
        state ^= state >> 17
        state ^= state << 5
        return state
    }
}

/// The seeds the Rust test renders. (rb1x_messages.rs `equals_rb1x_py`)
public let rb1xSeeds: [UInt32] = [1, 0x1234_5678, 0xDEAD_BEEF]

/// The 1.x song file of `seed`. (rb1x_messages.rs `song`)
public func rb1xSong(_ seed: UInt32) -> [UInt8] {
    var r = Xorshift32(seed)
    var b = [UInt8](repeating: 0, count: blockLen1x)
    for i in b.indices {
        b[i] = UInt8(truncatingIfNeeded: r.next())
    }
    b.replaceSubrange(5..<9, with: Array("TinY".utf8))
    for i in 10..<18 {
        b[i] = 0
    }
    b[13] = 1  // loop start bar 1
    b[17] = 8  // 8 bars
    let ccs: [[UInt8]] = [
        [7, 10, 12, 14, 15, 16, 17, 18, 19, 20, 21, 22],
        [7, 10, 12, 14, 15, 16, 22],
        [7, 10, 12, 14, 15, 24, 27, 30, 42],
        [16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31],
    ]
    var tracks: [[Event1x]] = [
        [Event1x(time: 0, kind: .meta(kind: 2, data: Array("File version 3.2.0 (c)1997".utf8)))],
        [Event1x(time: 0, kind: .sysex(Block1x(bytes: b).encode()))],
    ]
    for (i, set) in ccs.enumerated() {
        let n = i == 0 ? 3000 : 400
        var t: UInt32 = 0
        var ev: [Event1x] = []
        for _ in 0..<n {
            t += r.next() % 3 * 8
            let ctrl = set[Int(r.next() % UInt32(set.count))]
            let value = UInt8(r.next() % 128)
            ev.append(Event1x(time: t, kind: .cc(ctrl: ctrl, value: value)))
        }
        tracks.append(ev)
    }
    return Song1x(format: 1, division: 32, tracks: tracks, version: (3, 2)).write()
}

/// The sha256 of `bytes`, in hex.
public func sha256Hex(_ bytes: [UInt8]) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}
