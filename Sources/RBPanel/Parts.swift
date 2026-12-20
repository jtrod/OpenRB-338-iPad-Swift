// Follows the `Part` and `PartSet` of crates/orb-ui/src/art.rs: each SVG part's name, its bleed
// and the control's rectangle it is drawn for, read from its `viewBox` (`-b -b w+2b h+2b`,
// assets/ui/README.md).
//
// The SVGs themselves are in the app's asset catalog. This library carries their
// viewBoxes as `parts.tsv`, one row per SVG fixture; `LayoutTests.thePartsTableIsTheFixtures` reads every
// fixture's viewBox with `PartSet.from_svgs` and checks that the table is theirs.

import Foundation

/// A part: its name and its bleed, how far (panel units) the art reaches beyond its control's
/// rectangle on every side (shadows, halos, glows; task-179). The SVG's canvas is the
/// rectangle grown by the bleed.
public struct Part: Equatable, Sendable {
    public var name: String
    public var bleed: Float
    /// The control's rectangle (panel units) the part is drawn for.
    public var w: Float
    public var h: Float
}

/// A part set: the SVG parts the panel draws with, by name.
public struct PartSet: Sendable {
    /// Sorted by name.
    public private(set) var parts: [Part]

    /// A set of SVG files (part name, SVG text): each part's rectangle and bleed are read
    /// from its `viewBox`.
    public static func from_svgs(_ files: [(String, String)]) throws(TableError) -> PartSet {
        var boxes: [(String, Substring)] = []
        for (name, text) in files {
            guard let start = text.range(of: "viewBox=\""),
                  let end = text[start.upperBound...].firstIndex(of: "\"")
            else {
                throw TableError(description: "\(name): no viewBox")
            }
            boxes.append((name, text[start.upperBound..<end]))
        }
        return try from_view_boxes(boxes)
    }

    /// A set of parts' viewBoxes (part name, the attribute's value).
    static func from_view_boxes(_ boxes: [(String, Substring)]) throws(TableError) -> PartSet {
        var parts: [Part] = []
        parts.reserveCapacity(boxes.count)
        for (name, box) in boxes {
            var vb: [Float] = []
            for v in box.split(whereSeparator: { $0 == " " || $0 == "," }) {
                guard let f = Float(v) else {
                    throw TableError(description: "\(name): a malformed viewBox")
                }
                vb.append(f)
            }
            if vb.count != 4 {
                throw TableError(description: "\(name): a viewBox of \(vb.count) numbers")
            }
            let b = -vb[0]
            parts.append(Part(name: name, bleed: b, w: vb[2] - 2.0 * b, h: vb[3] - 2.0 * b))
        }
        parts.sort { $0.name < $1.name }
        return PartSet(parts: parts)
    }

    /// The set of a parts table (`name viewBox`, tab-separated, with a header line).
    public static func from_table(_ text: String) throws(TableError) -> PartSet {
        let boxes = text.split(separator: "\n").dropFirst().map { line -> (String, Substring) in
            let f = line.split(separator: "\t", maxSplits: 1)
            return (String(f[0]), f.count > 1 ? f[1] : "")
        }
        return try from_view_boxes(boxes)
    }

    /// The embedded set: the table of the app's SVG fixtures (`parts.tsv`).
    public static let embedded: PartSet = {
        let url = Bundle.module.url(forResource: "parts", withExtension: "tsv")!
        do {
            return try from_table(try String(contentsOf: url, encoding: .utf8))
        } catch {
            fatalError("parts.tsv: \(error)")
        }
    }()

    /// The part called `name`.
    public func part(_ name: String) -> Part? {
        var lo = 0
        var hi = parts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if parts[mid].name < name {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo < parts.count && parts[lo].name == name ? parts[lo] : nil
    }
}
