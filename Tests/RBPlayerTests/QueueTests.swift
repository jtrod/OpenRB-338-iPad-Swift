// the queues that stand in for rtrb and triple_buffer. No
// Rust test to port: the Rust player relies on those crates' own tests.

import Foundation
import Testing
@testable import RBPlayer

@Suite struct QueueTests {
    @Test func theRingKeepsOrderFillsAndWraps() {
        let (p, c) = Ring<Int>.make(3)
        #expect(p.slots == 3 && c.count == 0 && c.pop() == nil && c.peek { $0 } == nil)
        for round in 0..<5 {
            #expect(p.push(10 * round) == nil)
            #expect(p.push(10 * round + 1) == nil)
            #expect(p.push(10 * round + 2) == nil)
            // full: the value comes back
            #expect(p.push(99) == 99)
            #expect(p.slots == 0 && c.count == 3)
            #expect(c.peek { $0 } == 10 * round)
            #expect(c.pop() == 10 * round)
            #expect(p.slots == 1)
            #expect(c.pop() == 10 * round + 1)
            #expect(c.pop() == 10 * round + 2)
            #expect(c.pop() == nil && p.slots == 3)
        }
    }

    @Test func aPoppedObjectIsHandedOverNotKept() {
        final class Box {}
        let (p, c) = Ring<Box>.make(2)
        weak var w: Box?
        do {
            let b = Box()
            w = b
            #expect(p.push(b) == nil)
        }
        #expect(w != nil)
        var got = c.pop()
        #expect(got != nil)
        got = nil
        // the slot let go of it: the popped value was the only reference left
        #expect(w == nil)
    }

    @Test func theTripleBufferGivesTheNewest() {
        let (i, o) = Triple<Int>.make(0)
        #expect(o.buffer.pointee == 0)
        i.buffer.pointee = 1
        i.publish()
        i.buffer.pointee = 2
        i.publish()
        #expect(o.buffer.pointee == 2)
        // nothing new: the same copy
        #expect(o.buffer.pointee == 2)
        i.buffer.pointee = 3
        // not published yet
        #expect(o.buffer.pointee == 2)
        i.publish()
        #expect(o.buffer.pointee == 3)
    }

    @Test func theRingAcrossTwoThreads() {
        let (p, c) = Ring<Int>.make(16)
        let n = 200_000
        let done = DispatchSemaphore(value: 0)
        Thread {
            var k = 0
            while k < n {
                if p.push(k) == nil { k += 1 }
            }
            done.signal()
        }.start()
        var want = 0
        while want < n {
            if let v = c.pop() {
                #expect(v == want)
                if v != want { break }
                want += 1
            }
        }
        done.wait()
        #expect(want == n)
    }

    @Test func theTripleBufferAcrossTwoThreads() {
        // each published value is a pair that must never be seen torn
        let (i, o) = Triple<(Int, Int)>.make((0, 0))
        let n = 200_000
        let done = DispatchSemaphore(value: 0)
        Thread {
            for k in 1...n {
                i.buffer.pointee = (k, -k)
                i.publish()
            }
            done.signal()
        }.start()
        var last = 0
        while last < n {
            let v = o.buffer.pointee
            #expect(v.0 == -v.1 && v.0 >= last)
            if v.0 != -v.1 || v.0 < last { break }
            last = v.0
        }
        done.wait()
        #expect(last == n)
    }
}
