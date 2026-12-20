// The DLL's process globals that reach an export: state that is not part of a song and that no
// song, stop, locate or msg 33 resets (Docs/export_state.md section 7.3). Follows
// crates/orb-engine/src/process.rs.
//
// These are the four drum counters and the delay line:
//
// - The drum counters live in BSS (0 when the DLL loads) and change only on drum hits, so an
//   export depends on every snare and bass-drum hit since the process started.
// - The delay line `flt_10054794` (131072 f32) and its gate `byte_10054790` are BSS too (0 when
//   the DLL loads). Every delay object reads and writes the one line; it is refilled with 1e-6 by
//   the delay's slot 6 (0x100100E0: a song switch, msg 53, and msg 33 through slot 5 0x1000F4F0)
//   and once when a disabled delay runs (0x1000FAD1), so an export depends on what the delays
//   wrote since the last refill.
//
// `ProcessState` is the engine's handle on them: the song's devices share one handle
// (`Devices.process`), and a caller that reproduces a capture made in a process that had played
// before sets them before the export, as `tools/rbhost --drum-counters A,B,C,D` presets the
// counters (`setDrumCounters`, `setDelayLine`).
//
// Swift: a final class with plain stored properties, shared by reference, where
// Rust shares atomics through `Arc`s for its real-time thread; step 7 decides the real-time
// form. The per-channel echo lines of the plugin's output routing (`EchoLines`,
// `with_echo_lines`, task-364) are not ported (out of this port's scope).

/// The value of the original's guard writes, 1e-6 (`358637BDh`). (frame/mod.rs `GUARD`)
public let guardValue = Float(bitPattern: 0x3586_37BD)

/// The delay line's length, a power of two (`and 1FFFFh` at 0x1000FA05, 0x1000FA6D).
/// (`DELAY_LEN`)
public let delayLen = 1 << 17
/// The index mask. (`DELAY_MASK`)
public let delayMask = UInt32(delayLen) - 1

/// The global delay line and its gate. (process.rs `DelayLine`)
public struct DelayLine: Equatable, Sendable {
    /// `flt_10054794`; `delayLen` cells.
    public var buf: [Float]
    /// `byte_10054790`: set by every refill, cleared by every enabled delay block (0x1000F95F);
    /// a disabled delay refills the line only while it is clear (0x1000FAD8).
    public var gate: Bool

    /// What the DLL has right after it is loaded: BSS, all zero.
    public init() {
        buf = [Float](repeating: 0, count: delayLen)
        gate = false
    }

    public init(buf: [Float], gate: Bool) {
        self.buf = buf
        self.gate = gate
    }

    /// The refill of 0x100100E0 and 0x1000FADA: every cell 1e-6 (`358637BDh`), the gate set.
    public mutating func refill() {
        for i in buf.indices {
            buf[i] = guardValue
        }
        gate = true
    }

}

/// The four process-global drum counters, in the order of `rbhost --drum-counters A,B,C,D`.
/// (process.rs `DrumCounters`)
public struct DrumCounters: Equatable, Sendable {
    /// `word_1014CBD4`: the TR-808 snare's noise sequence position (`sub_1002A1E4`,
    /// pre-incremented, `& 31`).
    public var snare808: UInt16 = 0
    /// `word_1014E548`: the TR-909 snare's (`sub_1002DC54`).
    public var snare909: UInt16 = 0
    /// `word_1014CBD0`: the TR-808 bass drum's voice toggle (0x1002A0DA..0x1002A12A).
    public var bd808: UInt16 = 0
    /// `word_1014E544`: the TR-909 bass drum's (0x1002DB82 / 0x1002DC3B).
    public var bd909: UInt16 = 0

    public init(snare808: UInt16 = 0, snare909: UInt16 = 0, bd808: UInt16 = 0, bd909: UInt16 = 0) {
        self.snare808 = snare808
        self.snare909 = snare909
        self.bd808 = bd808
        self.bd909 = bd909
    }
}

/// A shared handle on the process globals: every reference to one object shares its state; a
/// fresh one holds what the DLL has right after it is loaded (all zero). (process.rs
/// `ProcessState`, with `SharedDelayLine`'s accessors as its own)
public final class ProcessState {
    var drums = DrumCounters()
    /// The delay line's cells (`SharedDelayLine.buf`).
    var delayBuf = [Float](repeating: 0, count: delayLen)
    /// `SharedDelayLine.gate`.
    var delayGate = false

    public init() {}

    /// The counters as they are now.
    public var drumCounters: DrumCounters { drums }

    /// Presets the counters (rbhost `--drum-counters`).
    public func setDrumCounters(_ c: DrumCounters) {
        drums = c
    }

    /// A copy of the delay line and its gate as they are now.
    public var delayLine: DelayLine {
        DelayLine(buf: delayBuf, gate: delayGate)
    }

    /// Presets the delay line and its gate (a capture's export-start state, e.g. rbhost's
    /// `delay_buffer` and `delay_gate` dumps). Traps unless `line.buf` has `delayLen` cells.
    public func setDelayLine(_ line: DelayLine) {
        precondition(line.buf.count == delayLen)
        delayBuf = line.buf
        delayGate = line.gate
    }

    /// The delay's slot 6, 0x100100E0: the line refilled with 1e-6 and the gate set. The effect
    /// of msg 53 when it replaces a current song (that song's delay runs it) and of msg 33
    /// (slot 5, 0x1000F4F0, calls slot 6).
    public func refillDelayLine() {
        delayRefill()
    }

    /// Whether two handles share the same state.
    public func same(_ other: ProcessState) -> Bool {
        self === other
    }

    // SharedDelayLine

    @inline(__always) func delayGet(_ i: UInt32) -> Float {
        delayBuf[Int(i)]
    }

    @inline(__always) func delaySet(_ i: UInt32, _ x: Float) {
        delayBuf[Int(i)] = x
    }

    /// `DelayLine::refill` on the shared line.
    func delayRefill() {
        for i in delayBuf.indices {
            delayBuf[i] = guardValue
        }
        delayGate = true
    }

    /// The 808 snare's hit: `c = (c + 1) & 31` is stored and returned (0x1002A23F..0x1002A27D:
    /// the word is incremented as a 32-bit value, masked, stored as a word).
    func nextSnare808() -> UInt16 {
        let c = (UInt32(drums.snare808) + 1) & 31
        drums.snare808 = UInt16(truncatingIfNeeded: c)
        return UInt16(truncatingIfNeeded: c)
    }

    var bd808: UInt16 {
        get { drums.bd808 }
        set { drums.bd808 = newValue }
    }

    /// The 909 snare's hit: `c = (c + 1) & 31` is stored and returned (0x1002DCB8..0x1002DCED:
    /// the word is incremented as a 32-bit value, masked, stored as a word).
    func nextSnare909() -> UInt16 {
        let c = (UInt32(drums.snare909) + 1) & 31
        drums.snare909 = UInt16(truncatingIfNeeded: c)
        return UInt16(truncatingIfNeeded: c)
    }

    /// The 909 bass drum's toggle (`test edx, 0FFFFh` at 0x1002DB51); set at 0x1002DB82 (0) and
    /// 0x1002DC3B (1).
    var bd909: UInt16 {
        get { drums.bd909 }
        set { drums.bd909 = newValue }
    }
}
