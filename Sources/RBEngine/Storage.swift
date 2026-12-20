// what keeps the engine's stored arrays in storage of their
// own, so that the audio callback never copies one. Not in the Rust code, whose fixed arrays are
// values: a Swift array shares its storage after an assignment, and with an array literal or a
// `static let` (in a release build a constant literal is a static object), and its first write
// then copies it, which is an allocation in the callback.

/// `a` in storage of its own, for a stored array's first value.
func fresh<T>(_ a: [T]) -> [T] {
    a.withUnsafeBufferPointer { Array($0) }
}

/// `dst = src` element by element, into `dst`'s own storage: Rust's array assignment (the two
/// have the same length), without the shared storage a Swift array assignment leaves.
@inline(__always)
func copyInto<T>(_ dst: inout [T], _ src: [T]) {
    precondition(dst.count == src.count, "copyInto: \(dst.count) elements from \(src.count)")
    for i in src.indices {
        dst[i] = src[i]
    }
}

/// `copyInto` from a slice: Rust's `copy_from_slice`.
@inline(__always)
func copyInto<T>(_ dst: inout [T], _ src: ArraySlice<T>) {
    precondition(dst.count == src.count, "copyInto: \(dst.count) elements from \(src.count)")
    var j = src.startIndex
    for i in dst.indices {
        dst[i] = src[j]
        j += 1
    }
}
