// The sequencer: the song position, the track events, the chase, the loop and the transport
// (Docs/initial_investigation.md section 5). Follows crates/orb-engine/src/seq.rs.
//
// The DLL's sequencer object sits at `song+8` (ctor `sub_1001EC50`): the position as a double at
// `+0`, the last tick at `+8`, the song-mode tick saved by pattern mode at `+0x10`, the track
// count at `+0xC` and the 32 track pointers at `+0x14` (nine are used, one per device; their
// back pointer to the song is `+0x94`). The song's global struct (`song+0x158`, `Globals`) holds
// the transport state the sequencer reads. `Sequencer.tick` is `sub_1001EF20`, which the mixer
// block `sub_10013444` runs once per block before any device renders (0x1001346A). Every device
// call made here therefore lands between two blocks: the device sees it at sample 0 of the block
// that follows.
//
// A track (ctor `sub_1001EDA0`, 0x22C bytes) is a sorted circular list (list ctor `sub_100144B0`
// at `track+0x108`: the head node is the list itself, with tick `0x7FFFFFFF`), a pointer to the
// last applied node (`+0x228`), the chase state (`+0x84`, 128 bytes), a per-controller hold mask
// (`+4`, 128 bytes) and the device id (`+0x104`). `Track`'s list is a slice of the song's `Pool`
// in list order; `next` is the index of the node after the last applied one. A second list at
// `track+0x198` holds what is being recorded (task-057, `Sequencer.recordHook`) until the merge
// `sub_1001F520` moves it into the first.
//
// The node pool. The DLL takes every list node from one pool of `poolNodes` nodes
// (`dword_10100230`, built once by `EngineOpen` → `sub_1001C7B0` → `sub_10021A10` →
// `sub_100142C0`, freed by `sub_1001EC00`), shared by every list of the process: the song ctor's
// inserts (`sub_1001F900`), msg 37 (`sub_10021010`), the record hook and the merge all go through
// `sub_10014750`, and `sub_10014434` refuses a node when one or none is free: the insert then
// stores nothing (task-082). orb gives each song one pool of that size, `Pool`: one buffer of
// `poolNodes` nodes holding the song's 18 lists back to back. A `Track` holds its lists' place in
// the pool, not the nodes.
//
// Swift: the Rust code reserves the pool's and the merge buffer's capacity so that the audio
// callback never allocates; here `Pool()` reserves it too, but nothing depends on it before the
// player (step 7). `TrackMut` borrows the pool from the sequencer for the duration of a call
// (`Sequencer.withTrackMut`). The test-only `Solo` lives in the tests.

/// `0x186A0` at 0x1001431B: the nodes of the DLL's event pool. (`POOL_NODES`)
public let poolNodes = 100_000
/// The tracks of a song, one per device. (`TRACKS`)
public let trackCount = 9
/// The lists of a song's `Pool`: list `k < 9` is track k's (`+0x108`), list `9 + k` its
/// recording (`+0x198`). (`LISTS`)
public let listCount = 2 * trackCount

/// One node of a track's list: `+0` next, `+4` tick, `+8` controller, `+9` value. (seq.rs
/// `Event`)
public struct Event: Equatable, Sendable {
    public var tick: Int32
    public var ctrl: UInt8
    public var value: UInt8

    public init(tick: Int32, ctrl: UInt8, value: UInt8) {
        self.tick = tick
        self.ctrl = ctrl
        self.value = value
    }
}

/// The first index of `a[range]` whose element fails `pred`, given that `pred` holds for a
/// prefix of it (Rust's `partition_point`), as an index of `a`.
@inline(__always)
func partitionPoint(_ a: [Event], _ range: Range<Int>, _ pred: (Event) -> Bool) -> Int {
    var lo = range.lowerBound
    var hi = range.upperBound
    while lo < hi {
        let mid = lo + (hi - lo) / 2
        if pred(a[mid]) {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return lo
}

/// A song's node pool (the file's header): its `listCount` lists, each in list order, back to
/// back in one buffer. `list(k)` is list k. The tracks' lists come first, so a recorded node
/// moves only the recording lists after it. (seq.rs `Pool`)
/// A `Pool` in a box of its own (Rust's `Box<Pool>`): the undo snapshot of an Initialize
/// command, made with its room off the audio thread, which the engine writes and swaps in place.
public final class PoolBox: @unchecked Sendable {
    public var pool: Pool

    /// An empty pool with the room of every node a song can have.
    public init() {
        pool = Pool()
    }
}

public struct Pool: Equatable, Sendable {
    /// The nodes of every list.
    var nodes: [Event]
    /// The end of each list in `nodes`; list k starts where list k-1 ends.
    var ends: [Int]

    /// An empty pool with the capacity of `poolNodes` nodes.
    public init() {
        nodes = []
        nodes.reserveCapacity(poolNodes)
        ends = [Int](repeating: 0, count: listCount)
    }

    /// Swift only: an empty pool with no capacity reserved, which stands in for the sequencer's
    /// pool while a `TrackMut` borrows it.
    init(placeholder: ()) {
        nodes = []
        ends = [Int](repeating: 0, count: listCount)
    }

    /// A pool whose list k holds `lists[k]` (the lists past `lists.count` empty), with the
    /// capacity of `Pool()`. Traps if there are more than `listCount` lists.
    public static func fromLists(_ lists: [[Event]]) -> Pool {
        var p = Pool()
        var k = 0
        for l in lists {
            precondition(k < listCount, "more than \(listCount) lists")
            p.nodes += l
            p.ends[k] = p.nodes.count
            k += 1
        }
        let end = p.nodes.count
        for i in k..<listCount {
            p.ends[i] = end
        }
        return p
    }

    func start(_ k: Int) -> Int {
        k == 0 ? 0 : ends[k - 1]
    }

    /// List k.
    public func list(_ k: Int) -> ArraySlice<Event> {
        nodes[start(k)..<ends[k]]
    }

    /// The nodes of all lists.
    public var used: Int { nodes.count }

    /// The nodes free (`[pool+4]`, what `sub_10014434` reads).
    public var free: Int { max(poolNodes - nodes.count, 0) }

    /// Swift only: makes the node buffer this pool's own with the capacity of `poolNodes`. A
    /// copy of a pool shares its buffer until one of them writes, and Swift's copy on write
    /// sizes the new buffer to the nodes in use, so every write goes through here first: the
    /// copy that writes takes the whole capacity at once, as the Rust clone keeps it, and no
    /// later insert grows it. A no-op on a buffer of its own.
    @inline(__always)
    mutating func reserve() {
        nodes.reserveCapacity(poolNodes)
    }

    /// Node `e` at index `at` of list k.
    mutating func insert(_ k: Int, _ at: Int, _ e: Event) {
        reserve()
        let g = start(k) + at
        nodes.insert(e, at: g)
        for i in k..<listCount {
            ends[i] += 1
        }
    }

    /// Removes the node at index `at` of list k.
    mutating func remove(_ k: Int, _ at: Int) {
        reserve()
        let g = start(k) + at
        nodes.remove(at: g)
        for i in k..<listCount {
            ends[i] -= 1
        }
    }

    /// Keeps the nodes of list k for which `keep(node)` holds, in their order, and returns how
    /// many nodes before index `before` it removed. One pass.
    mutating func retain(_ k: Int, _ before: Int, _ keep: (Event) -> Bool) -> Int {
        reserve()
        let (s, e) = (start(k), ends[k])
        var w = s
        var goneBefore = 0
        for r in s..<e {
            if keep(nodes[r]) {
                nodes[w] = nodes[r]
                w += 1
            } else if r - s < before {
                goneBefore += 1
            }
        }
        let n = e - w
        nodes.removeSubrange(w..<e)
        for i in k..<listCount {
            ends[i] -= n
        }
        return goneBefore
    }

    /// This pool becomes a copy of `src`, every list (the recordings too) (the snapshot of orb's
    /// Undo of the Initialize commands, task-306).
    public mutating func copyFrom(_ src: Pool) {
        reserve()
        nodes.removeAll(keepingCapacity: true)
        nodes += src.nodes
        // (element by element: an assignment would share the list ends, and the next insert
        // would copy them in the audio callback)
        copyInto(&ends, src.ends)
    }

    /// Empties list k.
    mutating func clear(_ k: Int) {
        reserve()
        let (s, e) = (start(k), ends[k])
        nodes.removeSubrange(s..<e)
        for i in k..<listCount {
            ends[i] -= e - s
        }
    }

    /// This pool becomes a copy of `src`'s track lists (0..9), with empty recording lists.
    public mutating func copyTracksFrom(_ src: Pool) {
        reserve()
        let n = src.ends[trackCount - 1]
        nodes.removeAll(keepingCapacity: true)
        nodes += src.nodes[0..<n]
        for i in 0..<trackCount {
            ends[i] = src.ends[i]
        }
        for i in trackCount..<listCount {
            ends[i] = n
        }
    }
}

/// `dbl_10153808`: the position step per block per BPM*1000, `64*192 / (60*44100*1000)`.
/// (`TEMPO_STEP`)
public let tempoStep = Double(bitPattern: 0x3ED3_7A72_81B2_2126)  // 4.6439909297052154e-06
/// `dbl_10153810`: the song ends when the position passes this (999 bars minus a tick).
/// (`SONG_END`)
public let songEnd = Double(bitPattern: 0x4127_69FE_0000_0000)  // 767231.0
/// `sub_10014750` drops an event whose quantised tick is above this (`cmp eax, 0BB4FFh`).
/// (`LAST_EVENT_TICK`)
public let lastEventTick: Int32 = 767_231
/// Ticks per bar: stop relocates to `768 * (tick / 768)` (`sub_1001E100`). (`BAR`)
let bar = Int32(ticksPerBar)
/// The shuffle period: one 8th note (`mov edx, 60h` at 0x1001F3E8). (`SHUFFLE_PERIOD`)
let shufflePeriod: Int32 = 96
/// The shuffle amount's divisor (`mov ecx, 6` at 0x1001F3D7). (`SHUFFLE_DIV`)
let shuffleDiv: Int32 = 6

/// `trunc(pos)`: `fistp qword` under a truncating control word, of which the low dword is used
/// (0x1001EF88, `sub_1001F870`). (seq.rs `trunc`)
public func trunc(_ pos: Double) -> Int32 {
    Int32(truncatingIfNeeded: asI64(pos))
}

/// The shuffled tick of 0x1001F3D0..0x1001F429: `96*(t/96) + max(0, t%96 - shuffle/6)`, with
/// `idiv`'s truncating division. Only the second 16th of each 8th moves, by up to 21 ticks.
/// (seq.rs `shuffled`)
public func shuffled(_ tick: Int32, _ shuffle: UInt8) -> Int32 {
    let s = Int32(shuffle) / shuffleDiv
    let r = max(tick % shufflePeriod - s, 0)
    return shufflePeriod * (tick / shufflePeriod) + r
}

/// The new nodes a merge holds before it moves them into the track's list in one pass
/// (`Track.merge`); a merge of more moves them in chunks of this many. (`MERGE_CHUNK`)
public let mergeChunk = 4096

/// Where `Track.find` found a node. (seq.rs `Found`)
enum Found {
    /// In the merge's buffer, at this index.
    case pending(Int)
    /// In the pool, at this index of `nodes`.
    case node(Int)
}

/// One track: the events of one device. Its two lists are in the song's `Pool`: list
/// `device.id` and its recording, list `9 + device.id`. (seq.rs `Track`)
public struct Track: Equatable, Sendable {
    /// `+0x104`: the device whose set-param (slot 11) the events go to.
    public var device: Device
    /// Its list in the pool (after the head, in list order); the recording list is
    /// `trackCount + list`.
    var list: Int
    /// The index of the node after the one `+0x228` points at (0 when it points at the head).
    var nextIndex: Int
    /// `+4`: a controller whose byte is set is skipped by the clock's apply loops (not by the
    /// chase). Zero from the ctor; set by the record hook (0x10021402) for the controller it
    /// records and cleared for all by the merge (`sub_1001F520`, 0x1001F767), so a controller
    /// moved by hand while recording keeps its value against the track until the next merge.
    public var hold: [Bool]
    /// List `+0xD`: each controller's quantisation in 24-tick units, 1 from the list ctor. The
    /// recording list's (`+0x198`) stays 1 (the 303's slot 7, `sub_10021560`, sets only the
    /// first list's).
    var quant: [UInt8]

    /// The track of `device`, whose lists are lists `device.id` and `9 + device.id` of the
    /// song's pool.
    public init(_ device: Device) {
        self.device = device
        list = Int(device.id)
        nextIndex = 0
        hold = [Bool](repeating: false, count: 128)
        quant = [UInt8](repeating: 1, count: 128)
    }

    /// The track's list in `pool`.
    public func events(_ pool: Pool) -> ArraySlice<Event> {
        pool.list(list)
    }

    /// The recording list (`+0x198`) in `pool`: what the record hook took since the last merge.
    public func recorded(_ pool: Pool) -> ArraySlice<Event> {
        pool.list(rec)
    }

    /// The recording list's index in the pool.
    var rec: Int { trackCount + list }

    /// The index of the next event the clock applies.
    public var next: Int { nextIndex }

    /// `sub_100146E4`: the tick rounded up to a multiple of `24*q`. q is 1 from the list ctor, so
    /// a loaded tick, already a multiple of 24, is unchanged, except on the 303 tracks, whose
    /// controllers 0 and 1 have q = 32 (a bar) from the 303's slot 7 (`Track.setQuant`).
    func quantise(_ tick: Int32, _ ctrl: UInt8) -> Int32 {
        roundUp(tick, quantOf(quant, ctrl))
    }

    /// `sub_10014600(list, ctrl, q)`: controller `ctrl`'s quantisation becomes `q` 24-tick units
    /// (the 303's slot 7 sets 32 for controllers 0 and 1).
    public mutating func setQuant(_ ctrl: UInt8, _ q: UInt8) {
        quant[Int(ctrl) & 127] = q
    }

    /// `sub_10014750`, the insert of song msg 37 (`sub_10021010`): the tick is quantised and an
    /// event above `lastEventTick` is dropped. The new node goes before the first node whose tick
    /// is not below it, unless a node of the same tick has the same controller, whose value is
    /// then replaced. So events of one tick end up in reverse arrival order. Returns whether the
    /// event was kept. The node is taken from `pool` without the free check (the tests' inserts;
    /// every other path goes through the checked `TrackMut.insert` and `Sequencer.addEvents`).
    @discardableResult
    public mutating func insert(_ pool: inout Pool, _ tick: Int32, _ ctrl: UInt8, _ value: UInt8) -> Bool {
        insertTo(&pool, tick, ctrl, value, false)
    }

    /// `Track.insert` taking a node only while the pool has more than one free.
    @discardableResult
    mutating func insertPooled(_ pool: inout Pool, _ tick: Int32, _ ctrl: UInt8, _ value: UInt8) -> Bool {
        insertTo(&pool, tick, ctrl, value, true)
    }

    mutating func insertTo(_ pool: inout Pool, _ tick: Int32, _ ctrl: UInt8, _ value: UInt8, _ pooled: Bool) -> Bool {
        switch insertInto(&pool, list, quant, tick, ctrl, value, pooled) {
        case .at(let at):
            // a node inserted before the applied one moves it; one right after it becomes its
            // next
            if at < nextIndex {
                nextIndex += 1
            }
            return true
        case .replaced:
            return true
        case .dropped:
            return false
        }
    }

    /// The list part of the record hook `sub_10021340` (0x100213EF..0x10021506), for a
    /// controller below 128: the hold byte is set; the tick of the position, `trunc(pos)`, is
    /// rounded to the controller's quantisation of the first list, **up** while playing
    /// (`sub_100146E0` → `sub_100146E4`) and **down** when stopped (`sub_10014720`); with the
    /// loop on, a tick equal to the loop end becomes the loop start; then it is inserted into the
    /// recording list (`sub_10014750` on `+0x198`, whose own quantisation is 1).
    mutating func record(
        _ pool: inout Pool, _ now: Int32, _ playing: Bool, _ wrap: (Int32, Int32)?, _ ctrl: UInt8,
        _ value: UInt8
    ) {
        hold[Int(ctrl) & 127] = true
        let unit = quantOf(quant, ctrl)
        var t = playing ? roundUp(now, unit) : roundDown(now, unit)
        // 0x100214B9: loop on and t == loop end (+0x10) → loop start (+0xC)
        if let (start, end) = wrap, t == end {
            t = start
        }
        _ = insertInto(&pool, rec, unitQuant, t, ctrl, value, true)
    }

    /// `sub_1001F520(track, t)`, the merge of the recording into the track:
    /// - the first list is walked while its tick is at most `t`; every recorded node whose tick
    ///   is at most the walked node's marks its controller; the walked node's value is the
    ///   controller's value so far, and a walked node of a marked controller is removed
    ///   (`sub_10014B30`) unless its tick is 0; the recorded nodes up to `t` mark theirs too
    ///   (0x1001F649);
    /// - every marked controller `c`, ascending, gets its value so far back at `round_up(t + 1)`
    ///   of its quantisation unless the track has a node of `c` there (`sub_10014840`): after the
    ///   recorded span the controller returns to the track's automation (0xFF, the value of a
    ///   controller with no node up to `t`, goes in as it is);
    /// - every recorded node up to `t` is inserted into the first list (a node of the same tick
    ///   and controller takes its value);
    /// - the whole recording list is freed, the nodes above `t` too (`sub_100149A0`, OB-18), and
    ///   the hold mask is cleared (0x1001F767).
    ///
    /// The applied pointer `+0x228` is not touched: when its own node is removed it dangles in
    /// the DLL (OB-19); here it moves to the node before. Every caller but record off in pattern
    /// mode chases right after, which sets it again.
    ///
    /// How orb does it (task-084): the result is the DLL's insert by insert, node for node, but
    /// the pool's nodes after the list move a few times per track, not once per node. The walk
    /// keeps its nodes in one pass and frees the removed ones at once; the returns and the
    /// recorded nodes go through `Track.add`, which applies `sub_10014750`'s rules against the
    /// list and the new nodes held in `buf`; `Track.flush` then moves them into the list.
    mutating func merge(_ pool: inout Pool, _ buf: inout [Event], _ t: Int32) {
        var marked = [Bool](repeating: false, count: 128)
        var value = [UInt8](repeating: 0xFF, count: 128)
        merge(&pool, &buf, t, &marked, &value)
    }

    /// `merge` with its two 128-entry rows (the marked controllers and their values) in storage
    /// the sequencer keeps, so that the audio callback allocates nothing.
    mutating func merge(
        _ pool: inout Pool, _ buf: inout [Event], _ t: Int32, _ marked: inout [Bool],
        _ value: inout [UInt8]
    ) {
        let (ev, rec) = (list, self.rec)
        pool.reserve()
        if pool.list(rec).isEmpty {
            // nothing marked, removed or inserted
            for c in hold.indices { hold[c] = false }
            return
        }
        for c in 0..<128 {
            marked[c] = false
            value[c] = 0xFF
        }
        let (s, end) = (pool.start(ev), pool.ends[ev])
        let (rs, rn) = (pool.start(rec), pool.list(rec).count)
        // the applied node's index before the walk: a removed node before it moves it back
        let applied = s + nextIndex
        var r = 0
        var (i, w) = (s, s)
        while i < end && t >= pool.nodes[i].tick {
            let m = pool.nodes[i]
            while r < rn && pool.nodes[rs + r].tick <= m.tick {
                marked[Int(pool.nodes[rs + r].ctrl) & 127] = true
                r += 1
            }
            let c = Int(m.ctrl) & 127
            value[c] = m.value
            if marked[c] && m.tick != 0 {
                // the node goes back to the pool
                if i < applied {
                    nextIndex -= 1
                }
            } else {
                pool.nodes[w] = m
                w += 1
            }
            i += 1
        }
        if w < i {
            pool.nodes.removeSubrange(w..<i)
            for k in ev..<listCount {
                pool.ends[k] -= i - w
            }
        }
        // (indexes into the nodes, not a slice: a slice alive at the inserts below would share
        // the nodes' storage, and the inserts would copy it in the audio callback)
        let rbase = pool.start(rec)
        let rcount = pool.ends[rec] - rbase
        while r < rcount && t >= pool.nodes[rbase + r].tick {
            marked[Int(pool.nodes[rbase + r].ctrl) & 127] = true
            r += 1
        }
        buf.removeAll(keepingCapacity: true)
        // 0x1001F675: the return to the automation, controllers ascending
        for c in 0..<128 {
            if !marked[c] {
                continue
            }
            let back = quantise(t &+ 1, UInt8(c))
            if find(pool, buf, back, UInt8(c)) == nil {
                add(&pool, &buf, back, UInt8(c), value[c])
            }
        }
        // 0x1001F722: the recorded nodes up to t, in list order; their nodes stay taken until the
        // whole recording list is freed after them
        for k in 0..<r {
            let e = pool.nodes[pool.start(rec) + k]
            add(&pool, &buf, e.tick, e.ctrl, e.value)
        }
        flush(&pool, &buf)
        pool.clear(rec)
        for c in hold.indices { hold[c] = false }
    }

    /// The node of tick `t` and controller `ctrl` in the list as the merge has it so far: the
    /// new nodes in `buf` first (of one tick they go before the list's), then the list's.
    func find(_ pool: Pool, _ buf: [Event], _ t: Int32, _ ctrl: UInt8) -> Found? {
        func ofTick(_ a: [Event], _ range: Range<Int>) -> Int? {
            var at = partitionPoint(a, range) { t > $0.tick }
            while at < range.upperBound && a[at].tick == t {
                if a[at].ctrl == ctrl {
                    return at
                }
                at += 1
            }
            return nil
        }
        if let j = ofTick(buf, 0..<buf.count) {
            return .pending(j)
        }
        return ofTick(pool.nodes, pool.start(list)..<pool.ends[list]).map { .node($0) }
    }

    /// `Track.insertPooled` during a merge: a new node goes into `buf` (before the nodes of its
    /// tick, as `sub_10014750` puts it before the list's), its pool node counted as taken; a full
    /// `buf` is flushed first.
    mutating func add(_ pool: inout Pool, _ buf: inout [Event], _ tick: Int32, _ ctrl: UInt8, _ value: UInt8) {
        let t = roundUp(tick, quantOf(quant, ctrl))
        if t > lastEventTick {
            return
        }
        switch find(pool, buf, t, ctrl) {
        case .pending(let j):
            buf[j].value = value
        case .node(let j):
            pool.nodes[j].value = value
        case nil:
            // 0x1001443A: cmp [pool+4], 1; jle (no node), the held nodes taken
            if max(poolNodes - (pool.nodes.count + buf.count), 0) <= 1 {
                return
            }
            if buf.count == mergeChunk {
                flush(&pool, &buf)
            }
            let at = partitionPoint(buf, 0..<buf.count) { t > $0.tick }
            buf.insert(Event(tick: t, ctrl: ctrl, value: value), at: at)
        }
    }

    /// Moves the new nodes of `buf` into the list: the pool's nodes after the list move once,
    /// then the list and `buf` merge from the back, a new node before the list's nodes of its
    /// tick. The applied node keeps its place: the new nodes of a tick up to its tick go before it
    /// (`sub_10014750` puts a node before the first of a tick not below it).
    mutating func flush(_ pool: inout Pool, _ buf: inout [Event]) {
        let n = buf.count
        if n == 0 {
            return
        }
        let (s, e, used) = (pool.start(list), pool.ends[list], pool.nodes.count)
        if nextIndex > 0 {
            let p = pool.nodes[s + nextIndex - 1].tick
            nextIndex += partitionPoint(buf, 0..<n) { $0.tick <= p }
        }
        pool.reserve()
        pool.nodes.append(contentsOf: repeatElement(Event(tick: 0, ctrl: 0, value: 0), count: n))
        // copy_within(e..used, e + n), from the back
        var k = used
        while k > e {
            k -= 1
            pool.nodes[k + n] = pool.nodes[k]
        }
        var (i, j, w) = (e, n, e + n)
        while j > 0 {
            w -= 1
            if i > s && pool.nodes[i - 1].tick >= buf[j - 1].tick {
                i -= 1
                pool.nodes[w] = pool.nodes[i]
            } else {
                j -= 1
                pool.nodes[w] = buf[j]
            }
        }
        for k in list..<listCount {
            pool.ends[k] += n
        }
        buf.removeAll(keepingCapacity: true)
    }

    /// The chase `sub_100151F0(list, state, p)`: the value of the last event at or before `p` for
    /// each controller (0xFF for none), and the applied pointer moved to that event.
    public mutating func chase(_ pool: Pool, _ p: Int32) -> [UInt8] {
        var state = [UInt8](repeating: 0xFF, count: 128)
        chase(pool, p, &state)
        return state
    }

    /// `chase` into `state` (128 bytes), which the sequencer keeps, so that the audio callback
    /// allocates nothing.
    mutating func chase(_ pool: Pool, _ p: Int32, _ state: inout [UInt8]) {
        nextIndex = stateAt(pool, p, &state)
    }

    /// `sub_100151F0` into a buffer of its own, the applied pointer untouched: the state at `p`
    /// and the index of the first node after `p`.
    func stateAt(_ pool: Pool, _ p: Int32) -> ([UInt8], Int) {
        var state = [UInt8](repeating: 0xFF, count: 128)
        let i = stateAt(pool, p, &state)
        return (state, i)
    }

    /// `stateAt` into `state` (128 bytes): returns the index of the first node after `p`.
    func stateAt(_ pool: Pool, _ p: Int32, _ state: inout [UInt8]) -> Int {
        let events = self.events(pool)
        let base = events.startIndex
        for c in state.indices {
            state[c] = 0xFF
        }
        var i = 0
        while i < events.count && p >= events[base + i].tick {
            let e = events[base + i]
            state[Int(e.ctrl) & 127] = e.value
            i += 1
        }
        return i
    }

    /// `sub_10014910(list, start, end)`: every node with `start <= tick < end` is unlinked and
    /// freed, except the nodes at tick 0 (the walk steps over a node whose tick is 0,
    /// 0x10014945). The applied pointer is not touched in the DLL (it dangles when its node goes;
    /// every caller chases right after in song mode, `sub_1001FDC0`); here it moves back over
    /// the removed nodes before it.
    mutating func removeRange(_ pool: inout Pool, _ start: Int32, _ end: Int32) {
        let gone = pool.retain(list, nextIndex) { e in
            e.tick == 0 || e.tick < start || e.tick >= end
        }
        nextIndex -= gone
    }

    /// `sub_10020350(track, t)`: the track's state at `t` (`sub_100151F0` into a local buffer) is
    /// inserted at `t` (`sub_10015240`: for each controller 0..127 that has a value, the tick
    /// quantised by `sub_100146E4`, dropped above `lastEventTick`, a node of the same tick and
    /// controller taking the value, else a new node from the pool before the tick's first node);
    /// with record on (`record`, global byte 2, 0x100203D7) the same state goes into the
    /// recording list too (`+0x198`, quantisation 1), after the first list's.
    mutating func insertState(_ pool: inout Pool, _ t: Int32, _ record: Bool) {
        var state = [UInt8](repeating: 0xFF, count: 128)
        insertState(&pool, t, record, &state)
    }

    /// `insertState` with the state in `state` (128 bytes), which the sequencer keeps, so that
    /// the audio callback allocates nothing.
    mutating func insertState(_ pool: inout Pool, _ t: Int32, _ record: Bool, _ state: inout [UInt8]) {
        _ = stateAt(pool, t, &state)
        for c in 0..<128 where state[c] != 0xFF {
            insertPooled(&pool, t, UInt8(c), state[c])
        }
        if record {
            for c in 0..<128 where state[c] != 0xFF {
                _ = insertInto(&pool, rec, unitQuant, t, UInt8(c), state[c], true)
            }
        }
    }

    /// The clock's apply loop (0x1001F2C6, 0x1001F032, 0x1001FADB): every event after the
    /// applied one with `tick <= t`, in list order, skipping held controllers.
    public mutating func advance(_ pool: Pool, _ t: Int32, _ apply: (Event) -> Void) {
        let s = pool.start(list)
        let count = pool.ends[list] - s
        while nextIndex < count && t >= pool.nodes[s + nextIndex].tick {
            let e = pool.nodes[s + nextIndex]
            if !hold[Int(e.ctrl) & 127] {
                apply(e)
            }
            nextIndex += 1
        }
    }

    /// `sub_100149F0`, run on every track by stop: an event whose value equals the previous
    /// value of its controller (0xFF before the first) is removed, unless it is at tick 0.
    public mutating func prune(_ pool: inout Pool) {
        var last = [UInt8](repeating: 0xFF, count: 128)
        prune(&pool, &last)
    }

    /// `prune` with the last values in `last` (128 bytes), which the sequencer keeps, so that the
    /// audio callback allocates nothing.
    mutating func prune(_ pool: inout Pool, _ last: inout [UInt8]) {
        for c in 0..<128 {
            last[c] = 0xFF
        }
        var i = 0
        while i < pool.list(list).count {
            let e = pool.nodes[pool.start(list) + i]
            let c = Int(e.ctrl) & 127
            if e.value != last[c] {
                last[c] = e.value
                i += 1
            } else if e.tick != 0 {
                pool.remove(list, i)
                // the DLL frees the node; the applied pointer then moves back to its predecessor
                if i < nextIndex {
                    nextIndex -= 1
                }
            } else {
                i += 1
            }
        }
    }
}

/// The recording list's quantisation: 1 for every controller.
let unitQuant = [UInt8](repeating: 1, count: 128)

/// A track with the song's pool: what a device's slots 7 and 8 get from the song ctor and from
/// song msgs 28 and 29 (`SongDevice.initTrack`, `SongDevice.insertPattern`). (seq.rs
/// `TrackMut`)
public struct TrackMut {
    public var track: Track
    public var pool: Pool

    /// Slot 8's insert, `sub_1001F900` → `sub_10014750`: `Track.insert` taking a node only while
    /// the pool has more than one free (`sub_10014434`; on the song ctor's empty pool the check
    /// always passes).
    @discardableResult
    public mutating func insert(_ tick: Int32, _ ctrl: UInt8, _ value: UInt8) -> Bool {
        track.insertPooled(&pool, tick, ctrl, value)
    }

    /// `Track.setQuant`.
    public mutating func setQuant(_ ctrl: UInt8, _ q: UInt8) {
        track.setQuant(ctrl, q)
    }

    /// `Track.events`.
    public var events: ArraySlice<Event> {
        track.events(pool)
    }
}

/// What `insertInto` did. (seq.rs `Inserted`)
enum Inserted: Equatable {
    /// A new node at this index.
    case at(Int)
    /// A node of the same tick and controller took the value.
    case replaced
    /// Above `lastEventTick`, or no node free in the pool.
    case dropped
}

/// `sub_10014750` on list `k` of the pool, of quantisation `quant`: the tick rounded up to a
/// multiple of `24*q` (`sub_100146E4`), dropped above `lastEventTick`; a node of the same tick
/// and controller takes the value, else a new node (`pooled`: when the pool has more than one
/// free, `sub_10014434`) goes before the first node whose tick is not below it. (seq.rs
/// `insert_into`)
func insertInto(
    _ pool: inout Pool, _ k: Int, _ quant: [UInt8], _ tick: Int32, _ ctrl: UInt8, _ value: UInt8,
    _ pooled: Bool
) -> Inserted {
    let t = roundUp(tick, quantOf(quant, ctrl))
    if t > lastEventTick {
        return .dropped
    }
    let (s, e) = (pool.start(k), pool.ends[k])
    let g = partitionPoint(pool.nodes, s..<e) { t > $0.tick }
    var j = g
    while j < e && pool.nodes[j].tick == t {
        if pool.nodes[j].ctrl == ctrl {
            pool.nodes[j].value = value
            return .replaced
        }
        j += 1
    }
    // 0x1001443A: cmp [pool+4], 1; jle (no node)
    if pooled && pool.free <= 1 {
        return .dropped
    }
    let at = g - s
    pool.insert(k, at, Event(tick: t, ctrl: ctrl, value: value))
    return .at(at)
}

/// The quantisation unit of `ctrl`: `24*q` ticks. A controller above 127 reads past the 128-byte
/// array in the DLL; no message the panel sends records one, and 1 stands in. (seq.rs
/// `quant_of`)
func quantOf(_ quant: [UInt8], _ ctrl: UInt8) -> Int32 {
    24 * Int32(Int(ctrl) < quant.count ? quant[Int(ctrl)] : 1)
}

/// `sub_100146E4`: up to a multiple of `unit` (`lea ebx, [edx+eax*8-1]; cdq; idiv; imul`).
/// (seq.rs `round_up`)
func roundUp(_ tick: Int32, _ unit: Int32) -> Int32 {
    (tick &+ unit &- 1) / unit * unit
}

/// `sub_10014720`: down to a multiple of `unit` (`cdq; idiv; imul`, truncating). (seq.rs
/// `round_down`)
func roundDown(_ tick: Int32, _ unit: Int32) -> Int32 {
    tick / unit * unit
}

/// The song's sequencer and transport state. (seq.rs `Sequencer`)
/// Not in the original: the rows the chase and the merge work in, and the pool that stands in
/// while a `TrackMut` borrows the sequencer's, kept so that the audio callback allocates nothing. Scratch: two sequencers compare equal whatever it holds.
struct Scratch: Equatable {
    /// The state `chaseAll` chases into.
    var chase = [UInt8](repeating: 0xFF, count: 128)
    /// The merge's marked controllers and their values.
    var marked = [Bool](repeating: false, count: 128)
    var value = [UInt8](repeating: 0xFF, count: 128)
    /// `withTrackMut`'s placeholder.
    var placeholder = Pool(placeholder: ())

    static func == (_: Scratch, _: Scratch) -> Bool { true }
}

public struct Sequencer: Equatable {
    /// `seq+0`: the position in ticks.
    public var pos: Double = 0
    /// `seq+8`: the tick of the last block that did work.
    public var lastTick: Int32 = 0
    /// `seq+0x10`: the song-mode tick saved when pattern mode was entered.
    public var savedTick: Int32 = 0
    /// The tracks of devices 0..8 (`sub_1001EEF0(i, i, n)` in the song ctor).
    public var tracks: [Track] = Device.all.map { Track($0) }
    /// The nodes of the tracks' lists (`dword_10100230`, the file's header).
    public var pool = Pool()
    /// `song+0x158`: song mode, play, record, loop, tempo, loop points, shuffle. The sound-model
    /// byte (`+0x16D`) is the frame's `vintage`.
    public var globals: Globals
    /// Not in the original: counts the changes of the tracks' event lists after the song ctor (a
    /// msg 37 batch, a merge, a stop's prune), so that a reader knows when to copy them.
    public var revision: UInt64 = 0
    /// Not in the original: the merges that moved recorded events into the tracks.
    public var merges: UInt64 = 0
    /// Not in the original (task-347): the song stops where it would wrap at the loop end (the
    /// web page's radio mode) instead of going on from the loop start. Off by default; not part
    /// of the song.
    public var stopAtLoopEnd = false
    /// Not in the original (task-347): the loop ends `stopAtLoopEnd` stopped the song at,
    /// counted.
    public var loopEnds: UInt32 = 0
    /// Not in the original: the merge's new nodes (`MergeBuf`), scratch space, not state.
    var buf: [Event] = []
    /// Not in the original: the chase's and the merge's rows.
    var scratch = Scratch()

    /// The ctors' values: `sub_1001EC50` (position, ticks 0) and the global struct's
    /// `sub_10018AC0` (tempo 120000, loop end 768, shuffle 64, byte 22 = 1, the rest 0).
    public init() {
        globals = Globals(
            songMode: 0, play: 0, byte2: 0, loopOn: 0, tempo: 120_000, locate: 0, loopStart: 0,
            loopEnd: 768, shuffle: 64, vintage: 0, byte22: 1)
        buf.reserveCapacity(mergeChunk)
    }

    /// The merge buffer is scratch space, not state (`MergeBuf`'s `PartialEq`).
    public static func == (a: Sequencer, b: Sequencer) -> Bool {
        a.pos == b.pos && a.lastTick == b.lastTick && a.savedTick == b.savedTick
            && a.tracks == b.tracks && a.pool == b.pool && a.globals == b.globals
            && a.revision == b.revision && a.merges == b.merges
            && a.stopAtLoopEnd == b.stopAtLoopEnd && a.loopEnds == b.loopEnds
    }

    var songMode: Bool { globals.songMode != 0 }

    var playing: Bool { globals.play != 0 }

    /// The tick of the position (`sub_1001F870`).
    public var tickPos: Int32 { trunc(pos) }

    /// Track `i`'s list.
    public func events(_ i: Int) -> ArraySlice<Event> {
        tracks[i].events(pool)
    }

    /// Track `i`'s recording list.
    public func recorded(_ i: Int) -> ArraySlice<Event> {
        tracks[i].recorded(pool)
    }

    /// Track `i` with the pool, to insert into (`track_mut`): the pool is lent to `body` and
    /// comes back after it.
    public mutating func withTrackMut<R>(_ i: Int, _ body: (inout TrackMut) -> R) -> R {
        // the stored placeholder: a new one would allocate its list ends
        var tm = TrackMut(track: tracks[i], pool: scratch.placeholder)
        swap(&tm.pool, &pool)
        let r = body(&tm)
        swap(&tm.pool, &pool)
        tracks[i] = tm.track
        return r
    }

    /// Chases every track to `p` and applies each controller that has a value, ascending, to its
    /// device (the loop at 0x1001FA2C; `sub_10012B40` finds the device by id).
    mutating func chaseAll(_ p: Int32, _ devices: Devices) {
        for i in tracks.indices {
            tracks[i].chase(pool, p, &scratch.chase)
            let d = devices.device(tracks[i].device)
            for c in 0..<128 {
                let v = scratch.chase[c]
                if v != 0xFF {
                    d.setParam(UInt8(c), v)
                }
            }
        }
    }

    /// The apply loop over every track, in track order.
    mutating func advanceAll(_ t: Int32, _ devices: Devices) {
        for i in tracks.indices {
            let d = devices.device(tracks[i].device)
            tracks[i].advance(pool, t) { e in d.setParam(e.ctrl, e.value) }
        }
    }

    /// `sub_1001EF20`, the clock, once per block before the devices render:
    /// ```text
    /// if !play: return
    /// inc = tempo * TEMPO_STEP; pos = pos + inc; t = trunc(pos)
    /// if t > lastTick:
    ///     if song mode:
    ///         if loop on and loopEnd <= pos and !(loopEnd <= pos - inc):
    ///             apply events up to loopEnd - 1
    ///             pos = pos + (loopStart - loopEnd); t = trunc(pos)
    ///             chase to loopStart, relocate every device to loopStart
    ///         apply events up to t
    ///         if pos > 767231: song end (stop, locate 0), return
    ///     every device: step(t, shuffled(t), tempo)
    /// lastTick = t
    /// ```
    /// The tempo of the position step is the current song's (`sub_1001BCC0` without MIDI sync),
    /// which is this song's whenever it renders. Returns whether it reached the step loop, whose
    /// tempo argument it stores in a local at 0x1001F3B3 (`esp+0x34`, the address of
    /// `Frame.stackWord`).
    ///
    /// A step that divides by zero (`Fault.patternZeroLength`) throws: the original's exception
    /// leaves the clock before the last tick is stored (0x1001F479), with the position and the
    /// track events already advanced, so the next block steps again.
    public mutating func tick(_ devices: Devices) throws(Fault) -> Bool {
        if !playing {
            return false
        }
        let tempo = Int32(bitPattern: globals.tempo)
        // 0x1001EF51: fild tempo; fmul; fld pos; fadd st, st(1)
        let inc = Double(tempo) * tempoStep
        pos += inc
        var t = trunc(pos)
        if t > lastTick {
            if songMode {
                let le = Int32(bitPattern: globals.loopEnd)
                // 0x1001EFD6: loopEnd <= pos; 0x1001EFF3: loopEnd > pos - inc
                if globals.loopOn != 0 && Double(le) <= pos && Double(le) > pos - inc {
                    advanceAll(le &- 1, devices)
                    // 0x1001F0C7: with record on, every track's recording is merged up to
                    // loopEnd - 1 (`sub_1001F520`, 0x1001F0FD)
                    if globals.byte2 != 0 {
                        mergeAll(le &- 1)
                    }
                    if stopAtLoopEnd {
                        // not in the original (task-347): the song ends here, at the block that
                        // would wrap, after the same record merge: stopped (the devices let go)
                        // and located to the loop start, so that a Play plays the loop again
                        loopEnds = loopEnds &+ 1
                        halt(devices)
                        locate(Int32(bitPattern: globals.loopStart), devices)
                        return false
                    }
                    let ls = Int32(bitPattern: globals.loopStart)
                    // 0x1001F135: fld pos; fild (start - end); faddp
                    pos += Double(ls &- le)
                    t = trunc(pos)
                    // 0x1001F182 tests song mode again, which holds here
                    chaseAll(ls, devices)
                    let tt = t
                    devices.forEach { $0.relocate(ls, tt) }
                }
                advanceAll(t, devices)
                // 0x1001F35F: pos > 767231
                if pos > RBEngine.songEnd {
                    songEnd(devices)
                    return false
                }
            }
            let sp = shuffled(t, globals.shuffle)
            let tempo = Int32(bitPattern: globals.tempo)
            try devices.stepAll(t, sp, tempo)
            // 0x1001F479
            lastTick = t
            return true
        }
        lastTick = t
        return false
    }

    /// 0x1001F484: record off (`sub_10021194(0)`, with its merge and chase), the host is told
    /// (msg 35 `{2,0}` and `{1,0}`), stop (`sub_100218A0`, without the bar locate) and locate
    /// to 0.
    mutating func songEnd(_ devices: Devices) {
        setRecord(0, devices)
        halt(devices)
        locate(0, devices)
    }

    /// `sub_1001F984`, locate (song msg 35 `{8,p}`, msg 32): a negative tick becomes 0; in song
    /// mode every track is chased to it (with record on, stopped and a later tick, the events up
    /// to it are applied instead); then the position and the last tick become it and every
    /// device is relocated (slot 2).
    public mutating func locate(_ p: Int32, _ devices: Devices) {
        let p = max(p, 0)
        if globals.byte2 != 0 && !playing && p > tickPos {
            advanceAll(p, devices)
        } else if songMode {
            chaseAll(p, devices)
        }
        pos = Double(p)
        devices.forEach { $0.relocate(p, p) }
        lastTick = p
    }

    /// `sub_1001F8B0`, the position alone (`fild [esp+arg_0]; fstp qword ptr [ecx]`): no chase,
    /// no relocate, the last tick kept. The TopHat host sync (`sub_1001C2F4`, 0x1001C38F) sets
    /// the position so to the host's tick in each audio call while the host does not jump
    /// (Docs/plugin.md section 8). The original stores an integer tick; orb's plugin passes the
    /// host's fractional tick.
    public mutating func setPos(_ pos: Double) {
        self.pos = pos
    }

    /// Slot 2 (relocate) on one device, at the current tick, as a locate does to every device
    /// (`sub_1001F984`): the device's pending pattern and on/off switch take effect at once. Not
    /// a path of the original's: the plugin's pattern selection by notes (task-198).
    public func relocateDevice(_ d: Device, _ devices: Devices) {
        let p = tickPos
        devices.device(d).relocate(p, p)
    }

    /// `sub_100218A0`: when playing, clear the play flag and stop every device (slot 4); prune
    /// every track; in song mode chase every track to the current tick.
    public mutating func halt(_ devices: Devices) {
        if playing {
            globals.play = 0
            devices.forEach { $0.stop() }
        }
        for i in tracks.indices {
            tracks[i].prune(&pool, &scratch.chase)
        }
        revision += 1
        if songMode {
            chaseAll(tickPos, devices)
        }
    }

    /// Song msg 35 `{1,0}`, `sub_1001E100` (no ReWire, no MIDI sync): `sub_100218A0`, then
    /// locate to the start of the current bar.
    public mutating func stop(_ devices: Devices) {
        halt(devices)
        let t = tickPos
        locate(bar * (t / bar), devices)
    }

    /// Song msg 35 `{1,1}`, `sub_1001BE74` → 0x1001F7E4: when stopped, set the play flag and
    /// start every device (slot 3). The position is not touched.
    public mutating func play(_ devices: Devices) {
        if !playing {
            globals.play = 1
            let now = tickPos
            devices.forEach { $0.start(now) }
        }
    }

    /// Song msg 35 `{0,m}`, `sub_1001FBE0`: on a change, store the byte and tell every device
    /// (slot 9, `sub_10013FB0`); then song mode locates to the saved tick, pattern mode
    /// relocates every device to 0 and saves the current tick.
    public mutating func setSongMode(_ mode: UInt8, _ devices: Devices) {
        if globals.songMode != mode {
            globals.songMode = mode
            devices.forEach { $0.setSongMode(mode != 0) }
        }
        if mode != 0 {
            locate(savedTick, devices)
        } else {
            let now = tickPos
            devices.forEach { $0.relocate(0, now) }
            savedTick = tickPos
        }
    }

    /// Song msg 35 `{2,v}` (and msg 36's byte 2, and the song end), `sub_10021194`: turning
    /// record off (`v == 0`) while it is on merges every track's recording up to the current
    /// tick (`sub_1001F520`, 0x10021206) and, in song mode, chases every track to that tick
    /// (0x10021294); then the byte is stored as it is.
    public mutating func setRecord(_ v: UInt8, _ devices: Devices) {
        if globals.byte2 != 0 && v == 0 {
            let t = tickPos
            mergeAll(t)
            if songMode {
                chaseAll(t, devices)
            }
        }
        globals.byte2 = v
    }

    /// `sub_1001FD70`, song msg 28's first step: every node of every track is removed except
    /// those at tick 0 (`sub_10014910(0, 0x7FFFFFFF)` on each track's first list; the recording
    /// lists are not touched).
    public mutating func clearTracks() {
        for i in tracks.indices {
            tracks[i].removeRange(&pool, 0, Int32.max)
        }
        revision += 1
    }

    /// Song msg 29's first steps (0x1001244A..0x1001247E): `sub_10021520(end)` inserts each
    /// track's state at `end` there (`sub_10020350`, into the recording list too with record
    /// on), then `sub_100208A0(start, end)` removes every node of `start <= tick < end` but those
    /// at tick 0 from every track (`sub_10014910`). So after the range the song goes on as it
    /// did.
    public mutating func clearRange(_ start: Int32, _ end: Int32) {
        let record = globals.byte2 != 0
        for i in tracks.indices {
            tracks[i].insertState(&pool, end, record, &scratch.chase)
        }
        for i in tracks.indices {
            tracks[i].removeRange(&pool, start, end)
        }
        revision += 1
    }

    /// `sub_1001FDC0(seq, trunc(pos))`, the last step of song msgs 28 and 29: in song mode every
    /// track is chased to the current tick and each controller that has a value is applied,
    /// ascending (`sub_10012B40`), as a locate's chase; the position, the last tick and the
    /// devices' relocate are not touched. Nothing in pattern mode.
    public mutating func refresh(_ devices: Devices) {
        if songMode {
            chaseAll(tickPos, devices)
        }
    }

    /// Not in the original: orb's Undo of Edit's Initialize commands (task-306). Every list
    /// becomes `pool`'s (`pool` gets the lists as they were), each track's applied pointer goes
    /// to the first node after the current tick, and `Sequencer.refresh` applies the restored
    /// tracks as the command's own last step does.
    public mutating func swapPool(_ pool: inout Pool, _ devices: Devices) {
        swap(&self.pool, &pool)
        let t = tickPos
        for i in tracks.indices {
            // into the stored row (the audio callback runs it)
            tracks[i].nextIndex = tracks[i].stateAt(self.pool, t, &scratch.chase)
        }
        revision += 1
        refresh(devices)
    }

    /// The nodes this song's pool has free.
    public var freeNodes: Int { pool.free }

    /// `sub_1001F520` on every track, in track order.
    mutating func mergeAll(_ t: Int32) {
        if (0..<trackCount).contains(where: { !recorded($0).isEmpty }) {
            merges += 1
        }
        for i in tracks.indices {
            tracks[i].merge(&pool, &buf, t, &scratch.marked, &scratch.value)
        }
        revision += 1
    }

    /// The record hook `sub_10012BC0` → `sub_10021340`, which the panel's controller messages
    /// call after their store: only in song mode with record on (globals bytes 0 and 2,
    /// 0x10021352, 0x10021367), device `d`'s track records `ctrl` = `value` at the current tick
    /// (`Track.record`'s rounding and loop rule).
    ///
    /// Not modelled: the warning the DLL sends the host when its pool has 99, 50 or fewer than 10
    /// nodes free (top-level msg 79, `sub_1001D440`, 0x10021378), and a controller above 127,
    /// which no panel message records.
    public mutating func recordHook(_ d: Device, _ ctrl: UInt8, _ value: UInt8) {
        if !songMode || globals.byte2 == 0 || ctrl > 127 {
            return
        }
        let now = tickPos
        let playing = self.playing
        let g = globals
        let wrap: (Int32, Int32)? =
            g.loopOn != 0 ? (Int32(bitPattern: g.loopStart), Int32(bitPattern: g.loopEnd)) : nil
        // 0x100213BF: the track whose device id (+0x104) is d's
        if let i = tracks.firstIndex(where: { $0.device == d }) {
            tracks[i].record(&pool, now, playing, wrap, ctrl, value)
        }
    }

    /// Song msg 35 `{3,v}` (`sub_10021110`).
    public mutating func setLoopOn(_ v: UInt8) {
        globals.loopOn = v
    }

    /// Song msg 35 `{4,v}` (`sub_1001FCD0`), BPM*1000.
    public mutating func setTempo(_ v: UInt32) {
        globals.tempo = v
    }

    /// Song msg 35 `{12,v}` (`sub_10021130`).
    public mutating func setLoopStart(_ v: UInt32) {
        globals.loopStart = v
    }

    /// Song msg 35 `{16,v}` (`sub_10021150`).
    public mutating func setLoopEnd(_ v: UInt32) {
        globals.loopEnd = v
    }

    /// Song msg 35 `{20,v}` (`sub_10021170`).
    public mutating func setShuffle(_ v: UInt8) {
        globals.shuffle = v
    }

    /// Song msg 37 (`sub_10021010`): each event of a batch is inserted into its track, from the
    /// node pool. A batch of more events than the pool has free nodes (`last - first` at
    /// 0x10021042 against `sub_1000DEE0`, `cmp ebx, eax; ja` at 0x1002105B, unsigned) is refused
    /// whole: nothing is inserted and the reply is `['K', 22]` (`sub_1001DE00`, 0x100210ED)
    /// instead of `['I']` (`sub_1001DF80`, 0x100210CA). Returns whether the batch was taken. A
    /// taken batch can still lose its last event: with as many events as free nodes, the last
    /// insert finds one node free and stores nothing (`sub_10014434`).
    public mutating func addEvents(_ track: Int, _ events: ArraySlice<TrackEvent>) -> Bool {
        if events.count > pool.free {
            return false
        }
        for e in events {
            tracks[track].insertPooled(&pool, Int32(bitPattern: e.tick), e.ctrl, e.value)
        }
        revision += 1
        return true
    }
}
