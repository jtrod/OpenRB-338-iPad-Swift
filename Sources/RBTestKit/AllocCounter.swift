// the allocation counter of the no-allocation tests, as the
// Rust repo's no_alloc.rs counts with a global allocator. Swift has no global allocator to
// replace, and the malloc zone's function pointers are signed on arm64e (a replaced one fails
// the system's pointer authentication), so the counter sets the C library's `malloc_logger`
// hook, which libmalloc calls on every allocation and free when it is set. It is not public API:
// `AllocCounter.available` is false where the symbol is missing, or under the thread sanitizer
// (whose allocator does not call it), and the tests then skip.

import Darwin

/// libmalloc's logger: `type` (stack_logging.h: 2 alloc, 4 dealloc, both for a realloc),
/// three arguments, the result, and the frames to skip.
private typealias MallocLogger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

/// The thread being counted; nil when none is.
nonisolated(unsafe) private var armedThread: pthread_t?
nonisolated(unsafe) private var allocs = 0
nonisolated(unsafe) private var frees = 0
/// Inside the hook (`backtrace` must not count itself).
nonisolated(unsafe) private var inHook = false
/// Room for the first call stacks, when `stacks` asks for them.
private let stackRoom = 16
private let stackDepth = 24
nonisolated(unsafe) private var stackWanted = 0
nonisolated(unsafe) private var stackCount = 0
nonisolated(unsafe) private let stackBuf = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(
    capacity: stackRoom * stackDepth)
nonisolated(unsafe) private var stackLens = [Int32](repeating: 0, count: stackRoom)

private let logger: MallocLogger = { type, _, _, _, _, _ in
    guard let t = armedThread, pthread_equal(t, pthread_self()) != 0, !inHook else { return }
    inHook = true
    if type & 2 != 0 { allocs += 1 }
    if type & 4 != 0 { frees += 1 }
    if stackCount < stackWanted {
        let at = stackBuf + stackCount * stackDepth
        stackLens[stackCount] = backtrace(at, Int32(stackDepth))
        stackCount += 1
    }
    inHook = false
}

/// The counts of one armed stretch.
public struct AllocCount: Equatable, Sendable, CustomStringConvertible {
    public var allocs: Int
    public var frees: Int
    /// The call stacks of the first allocations or frees, symbolized, when asked for.
    public var stacks: [[String]] = []

    public var description: String { "\(allocs) allocations, \(frees) frees" }
}

public enum AllocCounter {
    /// The hook's address, found once.
    nonisolated(unsafe) private static let slot: UnsafeMutablePointer<MallocLogger?>? = {
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else {
            return nil
        }
        let s = p.assumingMemoryBound(to: MallocLogger?.self)
        s.pointee = logger
        return s
    }()

    /// The thread sanitizer is in the process: it replaces the allocator, which then never
    /// calls `malloc_logger`.
    public static let underThreadSanitizer: Bool =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__tsan_init") != nil

    /// The hook could be set, and the allocator calls it (not under the thread sanitizer).
    public static var available: Bool { slot != nil && !underThreadSanitizer }

    /// Runs `body` on this thread with this thread counted, and returns the counts. With
    /// `stacks`, the call stacks of the first `stacks` allocations or frees too (for finding
    /// them; the symbols are made after the stretch).
    public static func count(stacks: Int = 0, _ body: () throws -> Void) rethrows -> AllocCount {
        precondition(available, "malloc_logger is not available")
        allocs = 0
        frees = 0
        stackCount = 0
        stackWanted = min(stacks, stackRoom)
        armedThread = pthread_self()
        defer { armedThread = nil }
        try body()
        armedThread = nil
        var out = AllocCount(allocs: allocs, frees: frees)
        for i in 0..<stackCount {
            let n = stackLens[i]
            guard let syms = backtrace_symbols(stackBuf + i * stackDepth, n) else { continue }
            out.stacks.append((0..<Int(n)).map { String(cString: syms[$0]!) })
            free(syms)
        }
        return out
    }
}
