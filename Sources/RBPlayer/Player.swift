// the real-time player. Follows
// crates/orb-player/src/lib.rs, with the commands the Rust iPad app sends (the author's decision
// of 2026-12-11): not the plugin's host position, note clock, notes, gate and relocate, nor the
// taps and the output routing.
//
// Threads. `Player.make` returns two halves that share only three lock-free single-producer,
// single-consumer channels, all made up front (Queues.swift): the command queue, the garbage
// queue, and the triple buffers of the snapshot and the tracks.
//
// - `Player`, the UI side: it builds songs (`build`, on the player's process globals), sends
//   commands, releases what the callback hands back (`collectGarbage`), and reads the
//   snapshot and the tracks.
// - `Audio`, the callback side: `renderI16` and `renderF32` are the body of the audio callback
//   at 44.1 kHz. It takes no lock and allocates and frees nothing: what a command lets go of
//   goes back to the UI side through the garbage queue.
//
// Timing, as the original. The engine renders in calls of `callFrames` (1024, one MME buffer of
// the original) into a buffer the callback hands out; the commands queued so far are applied
// at the start of each call, before it renders, as `SafeSoundCallback` drains the panel's
// messages. A command takes effect at the next 64-frame block after the call that is playing.
//
// Songs. A loaded song becomes current at once when the current song is stopped (top-level
// msg 53, `sub_1001BDA4`); while the current song plays it waits for Play (msg 35 `{1,1}` on the
// pending song, `sub_1001BE74`). Every command addresses the newest song, pending or current.
//
// Swift: `Command` is never `indirect` (an indirect case allocates a box); its payloads are
// classes (`Engine`, `ModSwap`, `Preview`, `PoolBox`), arrays made on the UI side, or inline
// tuples.

import Darwin
import RBEngine

/// The engine's output rate. (`RATE`)
public let rate = 44_100
/// The frames of one engine call: one MME buffer of the original. (`CALL_FRAMES`)
public let callFramesDefault = 1024
/// The command queue's capacity. (`COMMANDS`)
public let commandRoom = 1024
/// The garbage queue's capacity. Each command lets go of at most `garbagePerCommand` values, and
/// the callback takes a command only when the queue has room for them (`Audio.roomFor`), so
/// nothing is ever released in the callback. (`GARBAGE`)
public let garbageRoom = 64
/// The values one command can hand back: a load replaces the pending song and the current one.
/// (`GARBAGE_PER_COMMAND`)
public let garbagePerCommand = 2

/// A whole step's bytes, inline: 6 for a 303, 12 for a drum machine. (Rust's `[u8; 12]`)
public typealias StepBytes = (
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
)

/// What the UI sends to the newest song. Each case names the engine message it stands for.
/// (`Command`)
public enum Command: @unchecked Sendable {
    // Safe to send: a command's payload is made on the UI side and then used by the callback
    // only, until it comes back as garbage.

    /// Song msg 35 `{1,1}`: play (on a pending song, the switch of `sub_1001BE74`).
    case play
    /// Song msg 35 `{1,0}`: stop, then locate to the start of the bar.
    case stop
    /// Song msg 35 `{8,tick}`: locate.
    case locate(UInt32)
    /// Song msg 35 `{0,m}`: song mode (true) or pattern mode.
    case songMode(Bool)
    /// Song msg 35 `{2,v}`: record on or off (off merges the recording).
    case record(Bool)
    /// Song msg 35 `{3,v}`.
    case loopOn(Bool)
    /// While on, the song stops at the loop end instead of wrapping, and `Snapshot.loopEnds`
    /// counts it; the player's own flag, kept for every song it makes current.
    case stopAtLoopEnd(Bool)
    /// Song msg 35 `{12,v}`, ticks.
    case loopStart(UInt32)
    /// Song msg 35 `{16,v}`, ticks.
    case loopEnd(UInt32)
    /// Song msg 35 `{4,v}`, BPM*1000.
    case tempo(UInt32)
    /// Song msg 35 `{20,v}`.
    case shuffle(UInt8)
    /// Song msg 35 `{21,v}`: the Vintage sound model.
    case vintage(Bool)
    /// Song msg 28, Initialize Song from Pattern Mode. The box, made off the audio thread, takes
    /// the lists before the command for Undo; the snapshot it replaces goes back as garbage.
    case initSong(PoolBox)
    /// Song msg 29, Initialize Loop from Pattern Mode. The box as for `initSong`.
    case initLoop(PoolBox)
    /// Undo of the last Initialize command (not a message of the original's); the lists it
    /// lets go of go back as garbage.
    case undoInit
    /// A device controller as a track event sets it (slot 11).
    case param(device: Device, ctrl: UInt8, value: UInt8)
    /// The mixer's master level (msg 145 `{0,v}`), not a controller.
    case master(UInt8)
    /// A mixer channel's on/off (mute) switch (msg 147 `{c,0,v}`), not a controller.
    case channelEnabled(channel: UInt8, on: Bool)
    /// A device's whole data block (song msg 41): it goes into the pattern-mode copy, and live
    /// only in pattern mode. The array goes back as garbage.
    case deviceData(device: Device, payload: [UInt8])
    /// The panel's knob or switch message `{ctrl, v}` of a 303, 808, 909 or effect
    /// (`Engine.deviceParam`).
    case deviceParam(device: Device, ctrl: UInt8, value: UInt8)
    /// Mixer msg 145 `{id, v}` (`Engine.mixerGlobal`).
    case mixerGlobal(id: UInt8, value: UInt8)
    /// Mixer msg 147 `{c, k, v}` (`Engine.mixerChannel`).
    case mixerChannel(channel: UInt8, field: UInt8, value: UInt8)
    /// A pattern's shuffle flag (field 0) or length (1) (`Engine.patternField`).
    case patternField(device: Device, pattern: UInt8, field: UInt8, value: UInt8)
    /// Both header bytes of a pattern (`Engine.patternHeader`).
    case patternHeader(device: Device, pattern: UInt8, header: (UInt8, UInt8))
    /// A whole pattern, 98 bytes for a 303, 194 for a drum machine (`Engine.pattern`). The array
    /// goes back as garbage.
    case pattern(device: Device, pattern: UInt8, bytes: [UInt8])
    /// One byte of a step (`Engine.stepField`).
    case stepField(device: Device, pattern: UInt8, step: UInt8, field: UInt8, value: UInt8)
    /// A whole step (`Engine.step`): the first 6 bytes for a 303, all 12 for a drum machine.
    case step(device: Device, pattern: UInt8, step: UInt8, bytes: StepBytes)
    /// Make a song built by `Player.build` current (top-level msg 53).
    case load(Engine)
    /// The waiting song: a song the player starts by itself at the next loop end
    /// `stopAtLoopEnd` stops the current song at. It replaces a waiting song (which goes back
    /// as garbage); `nextClear` and `stopAtLoopEnd(false)` drop it.
    case next(id: UInt32, song: Engine)
    /// Drops the waiting song, if any.
    case nextClear
    /// Song msg 19, the Mods menu's mod change (`Engine.setSamples`). Built by
    /// `Player.setMod`; the box goes back as garbage with what the change let go of.
    case mod(ModSwap)
    /// Top-level msg 58 (`sub_1001DC14`): the preview player plays the sample from its start.
    /// Built by `Player.startupSound`; the one it replaces goes back as garbage.
    case preview(Preview)
    /// Top-level msg 57's clear of the preview player (`sub_1001DB60`).
    case previewStop
}

/// A sample for the preview player (`Command.preview`). (`Preview`)
public final class Preview: @unchecked Sendable {
    // Safe to send: immutable.
    let sample: Sample

    public init(_ sample: Sample) {
        self.sample = sample
    }
}

/// A mod change, built on the UI side (`Player.setMod`): the new sample set and the room for
/// what the change lets go of. (`ModSwap`)
public final class ModSwap: @unchecked Sendable {
    // Safe to send: used by one side at a time (made by the UI, changed by the callback, then
    // handed back).
    public let samples: SampleSet
    /// What the change let go of: the old sample tables and the samples the voices held.
    public internal(set) var retired = Retired()

    init(_ samples: SampleSet) {
        self.samples = samples
    }
}

/// What the callback hands back to the UI side to be released there. (`Garbage`)
public enum Garbage: @unchecked Sendable {
    // Safe to send: the callback no longer uses what it hands back.
    case engine(Engine)
    case bytes([UInt8])
    case mod(ModSwap)
    case preview(Preview)
    /// A song's track lists: an Undo snapshot replaced, or the lists an Undo let go of.
    case pool(PoolBox)
}

/// Why `Player.load` did not queue a song. (`LoadError`)
public enum LoadError: Error {
    /// The node pool refused a batch of the song's events.
    case refused(LoadRefused)
    /// The command queue was full; the command is given back.
    case queue(Command)
}

/// Mixes the preview `audio` from frame `pos` into the interleaved stereo int16 `buf`, as
/// `SafeSoundCallback` does after the song (0x1001AF15..0x1001B037): `min(len - pos, frames)`
/// frames, each sample halved toward zero (`add 80000000h; adc 80000000h; sar 1`, 0x1001AF7E)
/// and added to L and R, each saturated to int16. Returns the new position; the preview ends
/// when it equals `audio.count`. (`mix_preview`)
public func mixPreview(
    _ buf: UnsafeMutableBufferPointer<Int16>, _ audio: ArraySlice<Int16>, _ pos: Int
) -> Int {
    let n = min(max(audio.count - pos, 0), buf.count / 2)
    let base = audio.startIndex + pos
    for k in 0..<n {
        // Swift's division truncates toward zero, as the add/adc/sar sequence
        let h = Int32(audio[base + k]) / 2
        for c in 0..<2 {
            let v = Int32(buf[2 * k + c]) + h
            buf[2 * k + c] = Int16(min(max(v, Int32(Int16.min)), Int32(Int16.max)))
        }
    }
    return pos + n
}

/// The UI side. (`Player`)
public final class Player {
    let commands: Producer<Command>
    let garbage: Consumer<Garbage>
    let snapshots: TripleOutput<Snapshot>
    let trackCopies: TripleOutput<Tracks>
    let tables: Tables
    /// The process globals every song of this player shares.
    public let process: ProcessState

    init(
        _ commands: Producer<Command>, _ garbage: Consumer<Garbage>,
        _ snapshots: TripleOutput<Snapshot>, _ trackCopies: TripleOutput<Tracks>, _ tables: Tables,
        _ process: ProcessState
    ) {
        self.commands = commands
        self.garbage = garbage
        self.snapshots = snapshots
        self.trackCopies = trackCopies
        self.tables = tables
        self.process = process
    }

    /// A player whose current song is a new empty song (the song constructor), with the drum
    /// samples `samples` (nil: silent drum machines), rendering calls of `callFrames` frames
    /// (at least 1). (`new`, `with_call_frames`)
    public static func make(
        _ tables: Tables, _ samples: SampleSet?, callFrames: Int = callFramesDefault
    ) -> (Player, Audio) {
        let process = ProcessState()
        let current = Engine(tables, Devices.implementedWith(samples: samples, process))
        let (cp, cc) = Ring<Command>.make(commandRoom)
        let (gp, gc) = Ring<Garbage>.make(garbageRoom)
        let (si, so) = Triple<Snapshot>.make(Snapshot())
        // each slot with a pool of its own (a shared one would be copied at the first publish)
        let (ti, to) = Triple<Tracks>.make(each: { Tracks() })
        let audio = Audio(current, cc, gp, si, ti, max(callFrames, 1))
        audio.publish()
        return (Player(cp, gc, so, to, tables, process), audio)
    }

    /// A song as the original makes it when a file is opened: the song constructor (msg 52),
    /// then the load's messages (msgs 36, 41, 37, 32), on this player's process globals. A load
    /// whose msg-37 batch the node pool refuses gives the `LoadRefused`. (`build`)
    public func build(_ song: some LoadSource, samples: SampleSet?) throws(LoadRefused) -> Engine {
        let e = Engine(tables, Devices.implementedWith(samples: samples, process))
        try e.load(song)
        return e
    }

    /// A new empty song as the song constructor makes it, on this player's process globals.
    /// (`build_new`)
    public func buildNew(samples: SampleSet?) -> Engine {
        Engine(tables, Devices.implementedWith(samples: samples, process))
    }

    /// `build` and `.load`. A refused song is not queued. (`load`)
    public func load(_ song: some LoadSource, samples: SampleSet?) throws(LoadError) {
        let e: Engine
        do {
            e = try build(song, samples: samples)
        } catch {
            throw .refused(error)
        }
        if let c = send(.load(e)) {
            throw .queue(c)
        }
    }

    /// `.mod` with `samples`: the newest song's drum machines take them (song msg 19). Returns
    /// the command when the queue is full. (`set_mod`)
    @discardableResult
    public func setMod(_ samples: SampleSet) -> Command? {
        send(.mod(ModSwap(samples)))
    }

    /// `.preview` with the startup sound of `samples` (resource ID 1024, the mod record's `+184`
    /// that msg 58 plays: `sub_1001A030`). Returns the command when the queue is full.
    /// (`startup_sound`)
    @discardableResult
    public func startupSound(_ samples: SampleSet) -> Command? {
        send(.preview(Preview(samples.get(startupSampleID))))
    }

    /// Queues a command (after releasing what the callback handed back). Returns the command
    /// when the queue is full, or when it is a data block or a pattern of the wrong length (the
    /// device would read past it). (`send`)
    @discardableResult
    public func send(_ c: Command) -> Command? {
        collectGarbage()
        switch c {
        case .deviceData(let device, let payload) where payload.count != device.dataLen:
            return c
        case .pattern(let device, _, let bytes) where PatternShape.of(device)?.len != bytes.count:
            return c
        case .load(let e), .next(_, let e):
            precondition(
                e.processState.same(process), "a song for this player is built by Player.build")
        default:
            break
        }
        return commands.push(c)
    }

    /// Releases what the callback handed back; returns how many values. (`collect_garbage`)
    @discardableResult
    public func collectGarbage() -> Int {
        var n = 0
        while garbage.pop() != nil {
            n += 1
        }
        return n
    }

    /// The latest snapshot. (`snapshot`)
    public func snapshot() -> Snapshot {
        snapshots.buffer.pointee
    }

    /// The generation and revision of the tracks `tracks` would copy, read in place: the UI
    /// copies them only when these change. (Not in the Rust player, whose `tracks` returns a
    /// reference.)
    public func tracksStamp() -> (generation: UInt32, revision: UInt64) {
        let t = trackCopies.buffer.pointee
        return (t.generation, t.revision)
    }

    /// The current song's tracks as the callback last copied them, as a copy of their own
    /// (the slot's storage stays the triple buffer's). (`tracks`)
    public func tracks() -> Tracks {
        trackCopies.buffer.pointee.deepCopy()
    }
}

/// The callback side. (`Audio`)
public final class Audio: @unchecked Sendable {
    // Safe to send: used by one thread at a time, the audio callback's (or a test's).

    var current: Engine
    var pending: Engine?
    let commands: Consumer<Command>
    let garbage: Producer<Garbage>
    let snapshots: TripleInput<Snapshot>
    let trackCopies: TripleInput<Tracks>
    /// The generation and revision of the last tracks published.
    var tracksPublished: (generation: UInt32, revision: UInt64)?
    /// The frames of one engine call.
    public let callFrames: Int
    /// The int16 output of the last engine call, `2 * callFrames` samples.
    var buf: [Int16]
    /// The frames of `buf` already handed out.
    var pos: Int
    var frames: UInt64 = 0
    var generation: UInt32 = 0
    var outputErrors: UInt64 = 0
    /// `Snapshot.lateCalls`.
    var lateCalls: UInt64 = 0
    /// The clock the render calls are timed with, in ticks: `mach_absolute_time`, or a test's.
    var clock: @convention(c) () -> UInt64 = mach_absolute_time
    /// The clock's ticks per second, as the numerator and denominator of the timebase:
    /// `ticks * numer / denom` nanoseconds.
    let timebase: (numer: UInt64, denom: UInt64)
    /// The preview player's sample (engine `+0x428`), kept after it ends or is stopped until a
    /// new one replaces it (the callback releases nothing).
    var preview: Preview?
    /// Its position (engine `+0x42C`), frames.
    var previewPos = 0
    /// It plays (engine `+0x428` not null).
    var previewOn = false
    /// The songs `.load` brought (current or pending).
    public internal(set) var loads: UInt64 = 0
    /// `.stopAtLoopEnd`.
    var stopAtLoopEnd = false
    /// The waiting song and its id (`.next`).
    var next: (id: UInt32, song: Engine)?
    /// `Snapshot.nextStarted` and `Snapshot.nextGeneration`.
    var nextStarted: UInt32 = 0
    var nextGeneration: UInt32 = 0
    /// The current song stopped at its loop end in this generation and the waiting song is
    /// still to start: it starts at the end of a call that has room in the garbage queue.
    var nextDue: UInt32?
    /// A copy of the snapshot last published, for the callback's owner.
    public internal(set) var lastSnapshot = Snapshot()

    init(
        _ current: Engine, _ commands: Consumer<Command>, _ garbage: Producer<Garbage>,
        _ snapshots: TripleInput<Snapshot>, _ trackCopies: TripleInput<Tracks>, _ callFrames: Int
    ) {
        self.current = current
        self.commands = commands
        self.garbage = garbage
        self.snapshots = snapshots
        self.trackCopies = trackCopies
        self.callFrames = callFrames
        buf = [Int16](repeating: 0, count: 2 * callFrames)
        pos = callFrames
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        timebase = (UInt64(tb.numer), UInt64(tb.denom))
    }

    /// Fills `out` (interleaved stereo int16 at 44.1 kHz, `out.count / 2` frames) with the
    /// engine's output, running an engine call whenever the last one is used up. (`render_i16`)
    public func renderI16(_ out: UnsafeMutableBufferPointer<Int16>) {
        pull(out.count / 2) { i, l, r in
            out[2 * i] = l
            out[2 * i + 1] = r
        }
    }

    /// `renderI16` into an array.
    public func renderI16(_ out: inout [Int16]) {
        out.withUnsafeMutableBufferPointer { renderI16($0) }
    }

    /// `renderI16` as f32 (`x / 32768`, exact), into the two channels' own buffers, as an
    /// `AVAudioSourceNode` hands them out. (`render_f32`)
    public func renderF32(
        left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int
    ) {
        pull(frames) { i, l, r in
            left[i] = Float(l) / 32768
            right[i] = Float(r) / 32768
        }
    }

    /// Hands out `frames` frames, running an engine call whenever the last one is used up.
    /// (`pull`) A call that takes longer than its frames last at 44.1 kHz counts as late
    /// (`lateCalls`; no allocation and no lock).
    func pull(_ frames: Int, _ put: (Int, Int16, Int16) -> Void) {
        let start = clock()
        defer { countLate(frames, since: start) }
        var i = 0
        while i < frames {
            if pos == callFrames {
                call()
            }
            let n = min(callFrames - pos, frames - i)
            for k in 0..<n {
                let s = 2 * (pos + k)
                put(i + k, buf[s], buf[s + 1])
            }
            pos += n
            i += n
        }
    }

    /// Counts the render call of `frames` frames that started at `start` (clock ticks) as
    /// late when it took longer than the frames last at 44.1 kHz.
    func countLate(_ frames: Int, since start: UInt64) {
        let elapsed = clock() &- start
        // ticks * numer / denom > frames / 44100 s, in integers
        if elapsed &* timebase.numer &* 44_100 > UInt64(frames) &* 1_000_000_000 &* timebase.denom {
            lateCalls &+= 1
        }
    }

    /// One engine call: the queued commands, then the call's frames, then the snapshot.
    /// (`call`)
    func call() {
        drain()
        renderCall()
    }

    /// The first step of an engine call: applies the commands queued by the UI side, in order,
    /// while the next one fits the garbage queue (`roomFor`): one that does not waits, with the
    /// ones queued after it, for the UI side to collect. (`drain`)
    public func drain() {
        while let fits = commands.peek({ roomFor($0) }), fits {
            guard let c = commands.pop() else { break }
            apply(c)
        }
    }

    /// Applies a command at once, from the callback's own thread, as a queued one would be
    /// applied at the start of a call. Refused (given back) only when it does not fit the
    /// garbage queue (`roomFor`). (`apply_now`)
    @discardableResult
    public func applyNow(_ c: Command) -> Command? {
        if !roomFor(c) {
            return c
        }
        apply(c)
        return nil
    }

    /// Whether the garbage queue has room for what applying `c` now lets go of (task-225):
    ///
    /// - a command that carries no value and replaces none lets go of nothing: it always fits;
    /// - `.play` while a song is pending switches to it and lets go of the current song: one
    ///   slot;
    /// - a command that carries a value lets go of at most `garbagePerCommand`; it takes that
    ///   many free slots, and one more while a song is pending, kept for that song's Play;
    /// - `.nextClear` and `.stopAtLoopEnd(false)` drop a waiting song, if there is one.
    ///
    /// So while a song is pending one slot is always free. (`room_for`)
    public func roomFor(_ c: borrowing Command) -> Bool {
        let pendingSlot = pending != nil ? 1 : 0
        let need: Int
        switch c {
        case .play:
            need = pendingSlot
        case .deviceData, .pattern, .mod, .preview, .initSong, .initLoop, .undoInit, .load, .next:
            need = garbagePerCommand + pendingSlot
        case .nextClear where next != nil, .stopAtLoopEnd(false) where next != nil:
            // they drop the waiting song (and keep the slot of a pending song's Play)
            need = 1 + pendingSlot
        default:
            need = 0
        }
        return garbage.slots >= need
    }

    /// The garbage queue's free slots: what the callback can still hand back before the UI side
    /// collects. (`garbage_room`)
    public var garbageSlots: Int { garbage.slots }

    /// The rest of an engine call, after `drain`: renders the call's frames, mixes the preview
    /// player and publishes the snapshot (in Rust's order). A caller that renders
    /// this way does not also use `renderI16` or `renderF32`, which would hand the call out
    /// again; it reads the call's output with `withOutput`. (`render_call`)
    public func renderCall() {
        // 1. a faulting call writes nothing (`Engine.fault`): silence rather than the last call
        zero()
        let faults = faultCount()
        current.setStopAtLoopEnd(stopAtLoopEnd)
        let ends = current.frame.seq.loopEnds
        // 2. the call
        current.render(&buf, callFrames)
        if faultCount() != faults {
            zero()
        }
        // 3. the preview player, after the song (`SafeSoundCallback` step 4)
        if previewOn, let p = preview {
            let audio = p.sample.audio
            previewPos = buf.withUnsafeMutableBufferPointer { mixPreview($0, audio, previewPos) }
            if previewPos == audio.count {
                previewOn = false
            }
        }
        // 4. the loop end stopped the song in this call: the waiting song starts after it
        if current.frame.seq.loopEnds != ends && !current.playing {
            nextDue = generation
        }
        startNext()
        pos = 0
        frames += UInt64(callFrames)
        // 5. the snapshot
        publish()
    }

    /// Zeroes the output buffer in place.
    func zero() {
        for i in buf.indices {
            buf[i] = 0
        }
    }

    /// The waiting song (`.next`) starts once the current song stopped at its loop end, at the
    /// end of that call (task-354): what msg 53 does with a stopped current song (slot 6 on it,
    /// the new song current), then the play body, so the next call renders the new song from
    /// its start. A Play of the stopped song, or another song made current, cancels it. It lets
    /// go of the stopped song, and waits for a later call while the garbage queue is full.
    /// (`start_next`)
    func startNext() {
        guard let g = nextDue else { return }
        if g != generation || current.playing || next == nil {
            nextDue = nil
            return
        }
        if garbage.slots < 1 {
            return
        }
        nextDue = nil
        guard let (id, new) = next else { return }
        next = nil
        current.frame.devices.silenceAll()
        // as `.play` on a current song that is stopped
        new.play()
        makeCurrent(new)
        nextStarted = id
        nextGeneration = generation
    }

    func faultCount() -> UInt64 {
        current.fault?.calls ?? 0
    }

    /// Hands `g` back to the UI side. `drain` and `applyNow` apply a command only when
    /// `roomFor` finds a slot for each value it lets go of, so the queue is never full here; if
    /// it were, the value is leaked rather than released in the callback. (`throw`)
    func handBack(_ g: Garbage) {
        if let g = garbage.push(g) {
            switch g {
            case .engine(let e): _ = Unmanaged.passRetained(e)
            case .bytes(let b): _ = Unmanaged.passRetained(b as AnyObject)
            case .mod(let m): _ = Unmanaged.passRetained(m)
            case .preview(let p): _ = Unmanaged.passRetained(p)
            case .pool(let p): _ = Unmanaged.passRetained(p)
            }
        }
    }

    /// The song the commands address: the pending one, else the current one. (`target`)
    var target: Engine { pending ?? current }

    func apply(_ c: consuming Command) {
        switch c {
        case .play:
            if let new = pending {
                pending = nil
                switchTo(new)
            } else {
                current.play()
            }
        case .stop: target.stop()
        case .locate(let t): target.locate(t)
        case .songMode(let on): target.setSongMode(on ? 1 : 0)
        case .record(let on): target.setRecord(on ? 1 : 0)
        case .loopOn(let on): target.setLoopOn(on ? 1 : 0)
        case .stopAtLoopEnd(let on):
            stopAtLoopEnd = on
            if !on, let (_, old) = next {
                next = nil
                handBack(.engine(old))
            }
        case .loopStart(let t): target.setLoopStart(t)
        case .loopEnd(let t): target.setLoopEnd(t)
        case .tempo(let t): target.setTempo(t)
        case .shuffle(let v): target.setShuffle(v)
        case .vintage(let on): target.setVintage(on ? 1 : 0)
        case .initSong(let snapshot):
            if let old = target.keepUndo(snapshot) {
                handBack(.pool(old))
            }
            target.initSong()
        case .initLoop(let snapshot):
            if let old = target.keepUndo(snapshot) {
                handBack(.pool(old))
            }
            target.initLoop()
        case .undoInit:
            if let old = target.undoInit() {
                handBack(.pool(old))
            }
        case .param(let device, let ctrl, let value): target.setParam(device, ctrl, value)
        case .master(let v): target.frame.devices.mixer.setMaster(v)
        case .channelEnabled(let channel, let on):
            target.frame.devices.mixer.setEnabled(Int(channel), on ? 1 : 0)
        case .deviceData(let device, let payload):
            if payload.count == device.dataLen {
                target.deviceData(device, payload)
            }
            handBack(.bytes(payload))
        case .deviceParam(let device, let ctrl, let value): target.deviceParam(device, ctrl, value)
        case .mixerGlobal(let id, let value): target.mixerGlobal(id, value)
        case .mixerChannel(let channel, let field, let value):
            target.mixerChannel(channel, field, value)
        case .patternField(let device, let pattern, let field, let value):
            target.patternField(device, pattern, field, value)
        case .patternHeader(let device, let pattern, let header):
            target.patternHeader(device, pattern, header)
        case .pattern(let device, let pattern, let bytes):
            target.pattern(device, pattern, bytes)
            handBack(.bytes(bytes))
        case .stepField(let device, let pattern, let step, let field, let value):
            target.stepField(device, pattern, step, field, value)
        case .step(let device, let pattern, let step, let bytes):
            if let s = PatternShape.of(device) {
                withUnsafeBytes(of: bytes) { raw in
                    let p = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    target.step(device, pattern, step, UnsafeBufferPointer(start: p, count: s.step))
                }
            }
        case .load(let new):
            loads += 1
            activate(new)
        case .next(let id, let song):
            if let (_, old) = next {
                handBack(.engine(old))
            }
            next = (id, song)
        case .nextClear:
            if let (_, old) = next {
                next = nil
                handBack(.engine(old))
            }
        case .mod(let m):
            target.setSamples(m.samples, &m.retired)
            handBack(.mod(m))
        case .preview(let p):
            if let old = preview {
                handBack(.preview(old))
            }
            preview = p
            previewPos = 0
            previewOn = true
        case .previewStop:
            previewOn = false
        }
    }

    /// Top-level msg 53, `sub_1001BDA4`: the new song becomes the pending one (0x1001BDB6);
    /// unless the current song plays (0x1001BDC7), slot 6 runs on the current song (0x1001BDD0;
    /// of it only the delay's refill of the shared line outlives the song) and the new song
    /// becomes current (`sub_1001BD24`). (`activate`)
    func activate(_ new: Engine) {
        if let old = pending {
            pending = nil
            handBack(.engine(old))
        }
        if current.playing {
            pending = new
        } else {
            current.frame.devices.silenceAll()
            makeCurrent(new)
        }
    }

    /// Msg 35 `{1,1}` on the pending song, `sub_1001BE74`: when the current song plays it is
    /// halted (`sub_100218A0`, 0x1001BEB1) and gets slot 6 (0x1001BECB); the new song is started
    /// (0x1001BF23: the play body 0x1001F7E4) and made current (0x1001BF07). (`switch`)
    func switchTo(_ new: Engine) {
        if current.playing {
            current.halt()
            current.frame.devices.silenceAll()
        }
        new.play()
        makeCurrent(new)
    }

    /// (`make_current`)
    func makeCurrent(_ new: Engine) {
        let old = current
        current = new
        handBack(.engine(old))
        generation += 1
    }

    /// The current song (for tests and diagnostics; the UI reads the snapshot). (`current`,
    /// `current_mut`)
    public var currentSong: Engine { current }

    /// The song the commands address: the pending one, else the current one. (`newest`)
    public var newest: Engine { target }

    /// A loaded song waits for Play (the current one plays). (`has_pending`)
    public var hasPending: Bool { pending != nil }

    /// The preview player's position in frames while it plays, nil when it does not.
    /// (`preview_position`)
    public var previewPosition: Int? { previewOn ? previewPos : nil }

    /// Runs `body` on the output of the last engine call (`2 * callFrames` samples), in place.
    /// (`output`)
    public func withOutput<R>(_ body: (UnsafeBufferPointer<Int16>) -> R) -> R {
        buf.withUnsafeBufferPointer(body)
    }

    /// A copy of the output of the last engine call (allocates: for tests). (`output`)
    public var output: [Int16] {
        buf.withUnsafeBufferPointer { Array($0) }
    }

    /// A device callback output silence instead of the engine's frames. (`output_error`)
    public func outputError() {
        outputErrors += 1
    }
}
