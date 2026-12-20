// the speckle table read from the SVG fixtures, and the
// spike's renders and cost.
//
// `SPECKLE_TABLE_OUT`, when set, receives the table the fixtures give (to write
// `Sources/RBPanel/Resources/speckle.tsv` once). `ART_RENDER_DIR`, when set, receives the
// spike's renders: the 808's plate and the left wood at 2x, without and with the speckle.

import Foundation
import Testing
@testable import RBPanel

/// The speckle elements of one SVG fixture, in document order.
private final class SpeckleReader: NSObject, XMLParserDelegate {
    let part: String
    var filters: [String: SpeckleFilter] = [:]
    var turbulence: [String: String] = [:]
    var filterId: String?
    /// pattern id -> (size, the filter of its rectangle)
    var patterns: [String: ((Double, Double), String?)] = [:]
    var patternId: String?
    var clips: [String: SpeckleRect] = [:]
    var clipId: String?
    /// per open element: its translation and its clip-path, if any
    var stack: [(tx: Double, ty: Double, clip: SpeckleRect?)] = [(0, 0, nil)]
    var ops: [SpeckleOp] = []

    init(_ part: String) {
        self.part = part
    }

    func num(_ a: [String: String], _ k: String, _ d: Double = 0) -> Double {
        a[k].flatMap(Double.init) ?? d
    }

    func url(_ s: String?) -> String? {
        guard let s, s.hasPrefix("url(#") else { return nil }
        return String(s.dropFirst(5).dropLast())
    }

    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?,
                qualifiedName: String?, attributes a: [String: String]) {
        var top = stack.last!
        if let t = a["transform"] {
            if t.hasPrefix("translate("), t.firstIndex(of: ")") == t.index(before: t.endIndex) {
                let v = t.dropFirst("translate(".count).dropLast()
                    .split(whereSeparator: { $0 == " " || $0 == "," }).map { Double($0)! }
                top.tx += v[0]
                top.ty += v.count > 1 ? v[1] : 0
            } else {
                // another transform: no speckle element may be under it
                top.tx = .nan
            }
        }
        if let c = url(a["clip-path"]), let r = clips[c] {
            top.clip = SpeckleRect(x: r.x + top.tx, y: r.y + top.ty, w: r.w, h: r.h, rx: r.rx)
        }
        switch e {
        case "filter":
            filterId = a["id"]
        case "feTurbulence":
            if let id = filterId {
                turbulence[id] = [a["baseFrequency"]!, a["numOctaves"] ?? "1", a["seed"] ?? "0",
                                  a["stitchTiles"] ?? "noStitch", a["type"] ?? ""]
                    .joined(separator: "|")
            }
        case "feColorMatrix":
            if let id = filterId, let t = turbulence[id] {
                let m = a["values"]!.split(separator: " ").map { Float($0)! }
                let tv = t.split(separator: "|").map(String.init)
                precondition(tv[4] == "fractalNoise", "\(part): \(tv[4])")
                let f = tv[0].split(separator: " ").map { Double($0)! }
                filters[id] = SpeckleFilter(
                    freq_x: f[0], freq_y: f.count > 1 ? f[1] : f[0], octaves: Int(tv[1])!,
                    seed: Int32(Double(tv[2])!), stitch: tv[3] == "stitch",
                    color: (m[4], m[9], m[14]), alpha: Array(m[15..<20]))
                // only the constant columns of the color rows
                precondition(m[0..<4].allSatisfy { $0 == 0 } && m[5..<9].allSatisfy { $0 == 0 }
                    && m[10..<14].allSatisfy { $0 == 0 }, "\(part): matrix")
            }
        case "pattern":
            patternId = a["id"]
            precondition(a["patternUnits"] == "userSpaceOnUse", "\(part): pattern units")
            patterns[a["id"]!] = ((num(a, "width"), num(a, "height")), nil)
        case "clipPath":
            clipId = a["id"]
        case "rect":
            if let c = clipId {
                clips[c] = SpeckleRect(x: num(a, "x"), y: num(a, "y"), w: num(a, "width"),
                                       h: num(a, "height"), rx: num(a, "rx"))
            } else if let pid = patternId {
                if let f = url(a["filter"]), filters[f] != nil {
                    patterns[pid]!.1 = f
                }
            } else {
                let rect = SpeckleRect(x: num(a, "x"), y: num(a, "y"), w: num(a, "width"),
                                       h: num(a, "height"), rx: num(a, "rx"))
                let opacity = num(a, "opacity", 1)
                let speckled = url(a["filter"]).flatMap { filters[$0] } != nil
                    || url(a["fill"]).flatMap { patterns[$0]?.1 } != nil
                #expect(!(speckled && top.tx.isNaN), "\(part): speckle under a transform")
                // Apple's renderer would paint it as a plain rectangle: the catalog hides it with
                // `fill-opacity="0"`, which that renderer honors (not `display` or `visibility`),
                // and the app draws it from the table
                #expect(!speckled || a["fill-opacity"] == "0", "\(part): a speckle element shows")
                #expect(speckled || a["fill-opacity"] != "0", "\(part): a hidden rectangle")
                if let f = url(a["filter"]), let filter = filters[f] {
                    ops.append(SpeckleOp(part: part, filter: filter, rect: rect, tx: top.tx,
                                         ty: top.ty, opacity: opacity, clip: top.clip, tile: nil))
                } else if let pid = url(a["fill"]), let (size, f) = patterns[pid],
                          let f, let filter = filters[f] {
                    ops.append(SpeckleOp(part: part, filter: filter, rect: rect, tx: top.tx,
                                         ty: top.ty, opacity: opacity, clip: top.clip,
                                         tile: size))
                }
            }
        default:
            break
        }
        stack.append(top)
    }

    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?,
                qualifiedName: String?) {
        stack.removeLast()
        switch e {
        case "filter": filterId = nil
        case "pattern": patternId = nil
        case "clipPath": clipId = nil
        default: break
        }
    }
}

/// The speckle ops of every fixture, part by part in name order.
private func fixtureOps() -> [SpeckleOp] {
    Fixtures.catalogNames().flatMap { name -> [SpeckleOp] in
        let r = SpeckleReader(name)
        let x = XMLParser(contentsOf: Fixtures.svgURL(name))!
        x.delegate = r
        #expect(x.parse(), "\(name)")
        let svg = try! String(contentsOf: Fixtures.svgURL(name), encoding: .utf8)
        #expect(svg.components(separatedBy: "fill-opacity=\"0\"").count - 1 == r.ops.count,
                "\(name): fill-opacity 0 on other elements")
        return r.ops
    }
}

#if canImport(AppKit)
import AppKit

/// The split part `name` drawn at `scale` as the app draws it: the part, its speckle (when
/// `speckle`), then its over-part.
private func renderPart(_ name: String, _ scale: Double, speckle: Bool) -> NSBitmapImageRep {
    let p = PartSet.embedded.part(name)!
    let w = Int((Double(p.w + 2 * p.bleed) * scale).rounded())
    let h = Int((Double(p.h + 2 * p.bleed) * scale).rounded())
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let rect = NSRect(x: 0, y: 0, width: w, height: h)
    NSImage(contentsOf: Fixtures.svgURL(name))!.draw(in: rect)
    if speckle {
        ctx.cgContext.draw(speckle_image(name, scale), in: rect)
    }
    NSImage(contentsOf: Fixtures.svgURL(Speckle.over_name(name)))!.draw(in: rect)
    ctx.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}
#endif

@Suite struct SpeckleTests {
    /// The committed table is the one the fixtures give.
    @Test func the_table_is_the_fixtures() throws {
        let ops = fixtureOps()
        if let out = ProcessInfo.processInfo.environment["SPECKLE_TABLE_OUT"] {
            try Speckle.table(ops).write(toFile: out, atomically: true, encoding: .utf8)
        }
        #expect(Speckle.embedded == ops)
        #expect(Speckle.parse(Speckle.table(ops)) == ops)
        // every drawn plate and the wood have their speckle
        let parts = Set(ops.map(\.part))
        for name in ["bg_tr808", "bg_tr909", "bg_pattern_1", "bg_mixer_1", "bg_transport",
                     "wood_left", "wood_right"] {
            #expect(parts.contains(name), "\(name)")
        }
    }

    /// The catalog splits exactly the drawn speckled parts, at their speckle: the part ends
    /// with its speckle group, its over-part has the same header and definitions and no
    /// speckle, and the parts not drawn keep their elements in one file.
    @Test func the_drawn_speckled_parts_are_split_at_their_speckle() throws {
        let names = Set(Fixtures.catalogNames())
        let overs = Set(names.filter { $0.hasSuffix("_over") })
        #expect(overs == Set(Speckle.split.map(Speckle.over_name)))
        #expect(Speckle.split.count == 18)
        for name in Speckle.split.sorted() {
            let under = try String(contentsOf: Fixtures.svgURL(name), encoding: .utf8)
            let over = try String(contentsOf: Fixtures.svgURL(Speckle.over_name(name)),
                                  encoding: .utf8)
            let header = under.range(of: "</defs>")!.upperBound
            #expect(over.hasPrefix(under[..<header]), "\(name): the over-part's header")
            #expect(under.hasSuffix("</g></g></svg>") || under.hasSuffix("</g></g></svg>\n"),
                    "\(name): the part does not end with its speckle group")
            #expect(!over.contains("fill-opacity=\"0\""), "\(name): speckle in the over-part")
            // the speckle group is the part's last element
            let group = under.range(of: "<g clip-path=")!.lowerBound
            #expect(under[group...].components(separatedBy: "<g").count - 1 == 2, "\(name)")
        }
    }

    /// The noise is resvg's, byte for byte: the output alpha of the two grain tiles and of the
    /// blots at 2x, against resvg's (`Speckle/README.md`).
    @Test func the_filters_give_resvgs_alpha() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Speckle")
        let ops = Speckle.ops("bg_pattern_1")
        func filter(_ seed: Int32) -> SpeckleFilter {
            ops.first { $0.filter.seed == seed }!.filter
        }
        let cases: [(String, SpeckleFilter, Int, Int, Double, Double)] = [
            ("grLs_2x", filter(11), 128, 128, 0, 0),
            ("grDs_2x", filter(3), 128, 128, 0, 0),
            // the region at the canvas origin, whose translation is (-32, -100) at 2x: offset
            // region less translation, (32, 100), as resvg's `apply_turbulence`
            ("blotD_2x", filter(5), 140, 230, 32, 100),
        ]
        for (name, f, w, h, ox, oy) in cases {
            let want = [UInt8](try Data(contentsOf: dir.appendingPathComponent("\(name).alpha")))
            #expect(want.count == w * h, "\(name)")
            let got = filter_region(f, w, h, ox, oy, 2)
            let differ = zip(got, want).filter { $0 != $1 }.count
            #expect(differ == 0, "\(name): \(differ) pixels differ")
        }
    }

    #if canImport(AppKit)
    /// The spike's renders, when `ART_RENDER_DIR` is set: four split parts at 2x as the app
    /// draws them, without and with the speckle, to set beside resvg's.
    @Test func the_spike_renders() throws {
        guard let out = ProcessInfo.processInfo.environment["ART_RENDER_DIR"] else { return }
        for name in ["bg_tr808", "wood_left", "bg_pattern_1", "bg_transport"] {
            for speckle in [false, true] {
                let rep = renderPart(name, 2, speckle: speckle)
                let url = URL(fileURLWithPath: out)
                    .appendingPathComponent("\(name)\(speckle ? "_speckle" : "").png")
                try rep.representation(using: .png, properties: [:])!.write(to: url)
            }
        }
    }
    #endif

    /// The cost of every drawn part's speckle at about the iPad's scale (the panel's 624 units
    /// across the iPad's 2360 pixels: 4 pixels per unit), printed in a release build (a debug
    /// build is some 50 times slower). The bound is 0.5 s on the iPad, where it is
    /// taken; on a busy Mac the wall time varies too much to assert.
    @Test func the_speckle_cost() {
        #if !DEBUG
        let scale = 4.0
        let list = Speckle.split.sorted().map { name -> (String, Double, Double, Int, Int) in
            let p = PartSet.embedded.part(name)!
            return (name, -Double(p.bleed), -Double(p.bleed),
                    Int((Double(p.w + 2 * p.bleed) * scale).rounded()),
                    Int((Double(p.h + 2 * p.bleed) * scale).rounded()))
        }
        let start = Date()
        let all = speckle_overlays(list, scale)
        let cost = Date().timeIntervalSince(start)
        #expect(all.count == Speckle.split.count)
        print("speckle: \(all.count) parts at \(scale)x in \(cost) s on"
              + " \(ProcessInfo.processInfo.activeProcessorCount) cores")
        #endif
    }
}
