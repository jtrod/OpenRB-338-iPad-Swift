// The lock-free queues between the UI thread and the audio callback. They stand in for the Rust player's crates: `rtrb` (the command and garbage
// queues, a single-producer single-consumer ring) and `triple_buffer` (the snapshot and the
// tracks). Everything is allocated when the queue is made; push, pop, publish and read allocate
// nothing and take no lock.

import Synchronization

/// A ring of `capacity` values shared by one producer and one consumer. (`rtrb::RingBuffer`)
final class Ring<T>: @unchecked Sendable {
    // Safe to share: the producer writes only `slots[tail]` and `tail`, the consumer only
    // `slots[head]` and `head`; a slot changes hands through the release store of its index and
    // the acquire load on the other side.
    let size: Int
    let slots: UnsafeMutablePointer<T?>
    /// The next slot to pop (the consumer's).
    let head = Atomic<Int>(0)
    /// The next slot to push (the producer's).
    let tail = Atomic<Int>(0)

    init(_ capacity: Int) {
        // one slot stays empty, so that head == tail means empty
        size = capacity + 1
        slots = .allocate(capacity: size)
        slots.initialize(repeating: nil, count: size)
    }

    deinit {
        slots.deinitialize(count: size)
        slots.deallocate()
    }

    /// The producer and consumer ends. (`rtrb::RingBuffer::new`)
    static func make(_ capacity: Int) -> (Producer<T>, Consumer<T>) {
        let r = Ring(capacity)
        return (Producer(r), Consumer(r))
    }
}

/// The producer's end. (`rtrb::Producer`)
public final class Producer<T>: @unchecked Sendable {
    // Safe to share: used by one thread at a time, the producer's (see `Ring`).
    let ring: Ring<T>

    init(_ ring: Ring<T>) {
        self.ring = ring
    }

    /// Appends `value`; gives it back when the queue is full. (`push`)
    public func push(_ value: T) -> T? {
        let t = ring.tail.load(ordering: .relaxed)
        let next = (t + 1) % ring.size
        if next == ring.head.load(ordering: .acquiring) {
            return value
        }
        ring.slots[t] = value
        ring.tail.store(next, ordering: .releasing)
        return nil
    }

    /// The values that can still be pushed. (`slots`)
    public var slots: Int {
        let t = ring.tail.load(ordering: .relaxed)
        let h = ring.head.load(ordering: .acquiring)
        return ring.size - 1 - (t - h + ring.size) % ring.size
    }
}

/// The consumer's end. (`rtrb::Consumer`)
public final class Consumer<T>: @unchecked Sendable {
    // Safe to share: used by one thread at a time, the consumer's (see `Ring`).
    let ring: Ring<T>

    init(_ ring: Ring<T>) {
        self.ring = ring
    }

    /// Takes the oldest value out, leaving its slot empty. (`pop`)
    public func pop() -> T? {
        let h = ring.head.load(ordering: .relaxed)
        if h == ring.tail.load(ordering: .acquiring) {
            return nil
        }
        let v = ring.slots[h].take()
        ring.head.store((h + 1) % ring.size, ordering: .releasing)
        return v
    }

    /// Reads the oldest value without taking it. (`peek`)
    public func peek<R>(_ f: (borrowing T) -> R) -> R? {
        let h = ring.head.load(ordering: .relaxed)
        if h == ring.tail.load(ordering: .acquiring) {
            return nil
        }
        return f(ring.slots[h]!)
    }

    /// The values waiting. (`slots`)
    public var count: Int {
        let h = ring.head.load(ordering: .relaxed)
        let t = ring.tail.load(ordering: .acquiring)
        return (t - h + ring.size) % ring.size
    }
}

/// Three copies of a value: the writer's, the reader's, and the back one, which `publish` and
/// `read` swap. One byte holds the back copy's index and a fresh bit. (`triple_buffer`)
final class Triple<T>: @unchecked Sendable {
    // Safe to share: each copy is owned by one side at a time; the back copy changes hands only
    // through `back`'s atomic exchange, acquiring and releasing.
    let copies: UnsafeMutablePointer<T>
    /// The back copy's index (bits 0..1) and whether it is newer than the reader's (bit 2).
    let back = Atomic<UInt8>(1)
    static var fresh: UInt8 { 4 }

    /// Three copies of `value`. For a value whose storage the copies would share (an array
    /// inside it), use `init(each:)`: the writer's first store into a shared copy would copy it.
    init(_ value: T) {
        copies = .allocate(capacity: 3)
        copies.initialize(repeating: value, count: 3)
    }

    /// Three copies, each made by `make`, so that no two share storage.
    init(each make: () -> T) {
        copies = .allocate(capacity: 3)
        for i in 0..<3 {
            (copies + i).initialize(to: make())
        }
    }

    deinit {
        copies.deinitialize(count: 3)
        copies.deallocate()
    }

    /// The writer's and the reader's ends. (`triple_buffer::triple_buffer`)
    static func make(_ value: T) -> (TripleInput<T>, TripleOutput<T>) {
        let t = Triple(value)
        return (TripleInput(t), TripleOutput(t))
    }

    /// `make` with each copy made by `make` (`init(each:)`).
    static func make(each make: () -> T) -> (TripleInput<T>, TripleOutput<T>) {
        let t = Triple(each: make)
        return (TripleInput(t), TripleOutput(t))
    }
}

/// The writer's end. (`triple_buffer::Input`)
public final class TripleInput<T>: @unchecked Sendable {
    // Safe to share: used by the writer's thread only (see `Triple`).
    let t: Triple<T>
    var mine: UInt8 = 0

    init(_ t: Triple<T>) {
        self.t = t
    }

    /// The writer's copy, to fill in place before `publish`. (`input_buffer_mut`)
    public var buffer: UnsafeMutablePointer<T> { t.copies + Int(mine) }

    /// Makes the writer's copy the newest: it becomes the back copy, and the old back copy the
    /// writer's. (`publish`)
    public func publish() {
        let old = t.back.exchange(mine | Triple<T>.fresh, ordering: .acquiringAndReleasing)
        mine = old & 3
    }
}

/// The reader's end. (`triple_buffer::Output`)
public final class TripleOutput<T>: @unchecked Sendable {
    // Safe to share: used by the reader's thread only (see `Triple`).
    let t: Triple<T>
    var mine: UInt8 = 2

    init(_ t: Triple<T>) {
        self.t = t
    }

    /// The newest copy published: the back copy, taken in exchange for the reader's when it is
    /// fresh. (`read`)
    public var buffer: UnsafeMutablePointer<T> {
        if t.back.load(ordering: .relaxed) & Triple<T>.fresh != 0 {
            let old = t.back.exchange(mine, ordering: .acquiringAndReleasing)
            mine = old & 3
        }
        return t.copies + Int(mine)
    }
}
