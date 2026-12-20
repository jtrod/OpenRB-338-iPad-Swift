// the art half of interaction.rs's
// `every_part_loads_and_rasterizes_at_1x_2x_3x`, on the Mac with `NSImage`, which draws SVG
// with the renderer the asset catalog uses (CoreSVG).
//
// `ART_RENDER_DIR`, when set, receives the panel drawn from the draw list at 2x in a few states
// (`panel_demo.png`, `panel_pressed.png`, `panel_empty.png`), for a look beside the Rust repo's
// `docs/ui_spec/redesign_mockup_2x.png`. The test does not compare pixels. A split
// part is drawn as the app draws it: the part, its speckle (in the renders only), then its
// over-part.

#if canImport(AppKit)
import AppKit
import Foundation
import Testing
@testable import RBPanel

/// The part's SVG, loaded as the catalog would.
private func image(_ name: String) -> NSImage? {
    NSImage(contentsOf: Fixtures.svgURL(name))
}

/// `img` drawn into a bitmap of `w` x `h` pixels.
private func raster(_ img: NSImage, _ w: Int, _ h: Int) -> NSBitmapImageRep? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0),
        let ctx = NSGraphicsContext(bitmapImageRep: rep)
    else {
        return nil
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
    ctx.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

/// Whether any pixel of `rep` is not transparent.
private func inked(_ rep: NSBitmapImageRep) -> Bool {
    guard let data = rep.bitmapData else { return false }
    let n = rep.bytesPerRow * rep.pixelsHigh
    for i in stride(from: 3, to: n, by: 4) where data[i] != 0 {
        return true
    }
    return false
}

/// The speckle of the split part `name` at `scale`, as an image of the part's size.
func speckle_image(_ name: String, _ scale: CGFloat) -> CGImage {
    let p = PartSet.embedded.part(name)!
    let w = Int((CGFloat(p.w + 2 * p.bleed) * scale).rounded())
    let h = Int((CGFloat(p.h + 2 * p.bleed) * scale).rounded())
    let px = speckle_overlay(Speckle.ops(name), -Double(p.bleed), -Double(p.bleed), w, h,
                             Double(scale))!
    return CGImage(
        width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)!
}

/// The panel as the draw list paints it, at `scale` pixels per panel unit.
private func render(_ f: DrawFrame, _ scale: CGFloat, withSpeckle: Bool) -> NSBitmapImageRep {
    let list = DrawList.modern
    let w = Int(CGFloat(PANEL_W) * scale)
    let h = Int(CGFloat(PANEL_H) * scale)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    // panel units, y down
    cg.translateBy(x: 0, y: CGFloat(h))
    cg.scaleBy(x: scale, y: -scale)
    var cache: [String: NSImage] = [:]
    var speckles: [String: CGImage] = [:]
    for item in list.items(f) {
        guard case .part(let name, let angle, let pivot) = item.content else { continue }
        guard let img = cache[name] ?? image(name) else { continue }
        cache[name] = img
        let r = item.rect
        let px = CGFloat(r.x + r.w * pivot.x)
        let py = CGFloat(r.y + r.h * pivot.y)
        cg.saveGState()
        cg.translateBy(x: px, y: py)
        cg.rotate(by: CGFloat(angle))
        // the image upright in a y-down space
        cg.translateBy(x: CGFloat(r.x) - px, y: CGFloat(r.y + r.h) - py)
        cg.scaleBy(x: 1, y: -1)
        let rect = NSRect(x: 0, y: 0, width: CGFloat(r.w), height: CGFloat(r.h))
        img.draw(in: rect)
        if Speckle.split.contains(name) {
            // its speckle (for the renders only: slow in a debug build), then the rest of the
            // part
            if withSpeckle {
                if speckles[name] == nil {
                    speckles[name] = speckle_image(name, scale)
                }
                cg.draw(speckles[name]!, in: rect)
            }
            let over = Speckle.over_name(name)
            if let o = cache[over] ?? image(over) {
                cache[over] = o
                o.draw(in: rect)
            }
        }
        cg.restoreGState()
    }
    ctx.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

@Suite struct ArtTests {
    /// Every SVG fixture loads and rasterizes at 1x, 2x and 3x, at its own size (the viewBox
    /// with the bleed), with ink.
    @Test func every_part_loads_and_rasterizes_at_1x_2x_3x() {
        let parts = PartSet.embedded
        var checked = 0
        var empty: [String] = []
        for name in Fixtures.catalogNames() {
            guard let img = image(name) else {
                Issue.record("\(name) does not load")
                continue
            }
            // an over-part has its part's size
            let base = name.hasSuffix("_over") ? String(name.dropLast("_over".count)) : name
            if name != base {
                #expect(Speckle.split.contains(base), "\(name) is not of a split part")
            }
            if let p = parts.part(base) {
                #expect(Float(img.size.width) == p.w + 2 * p.bleed, "\(name) width")
                #expect(Float(img.size.height) == p.h + 2 * p.bleed, "\(name) height")
            } else {
                Issue.record("\(name) is not in the part table")
            }
            // a part that is only speckle (`desk_tile`: the app draws its speckle alone, as the
            // desk) is empty once its speckle is hidden
            let svg = try! String(contentsOf: Fixtures.svgURL(name), encoding: .utf8)
            let onlySpeckle = svg
                .replacingOccurrences(of: #"<defs>.*</defs>"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"<rect fill-opacity="0"[^>]*/>"#, with: "",
                                      options: .regularExpression)
                .replacingOccurrences(of: #"<svg [^>]*>|</svg>\s*"#, with: "",
                                      options: .regularExpression)
                .isEmpty
            if onlySpeckle {
                empty.append(name)
            }
            for s in [1.0, 2.0, 3.0] {
                let w = max(1, Int((img.size.width * s).rounded(.up)))
                let h = max(1, Int((img.size.height * s).rounded(.up)))
                guard let rep = raster(img, w, h) else {
                    Issue.record("\(name) at \(s)x: no bitmap")
                    continue
                }
                #expect(inked(rep) != onlySpeckle, "\(name) at \(s)x: ink \(!onlySpeckle)")
            }
            checked += 1
        }
        #expect(checked == 251 + Speckle.split.count)
        #expect(empty == ["desk_tile"])
    }

    /// The catalog holds exactly the parts the SVG fixtures are: each imageset holds its one
    /// SVG, named after it, which its Contents.json names, with the vector data kept.
    @Test func the_catalog_holds_exactly_the_svg_fixtures() throws {
        let fm = FileManager.default
        for name in Fixtures.catalogNames() {
            let dir = Fixtures.panelFolder.appendingPathComponent("\(name).imageset")
            let files = try fm.contentsOfDirectory(atPath: dir.path).sorted()
            #expect(files == ["Contents.json", "\(name).svg"], "\(name): \(files)")
            let json = try JSONSerialization.jsonObject(
                with: Data(contentsOf: dir.appendingPathComponent("Contents.json"))) as! [String: Any]
            let images = json["images"] as! [[String: Any]]
            #expect(images.count == 1 && images[0]["filename"] as? String == "\(name).svg",
                    "\(name)")
            let props = json["properties"] as? [String: Any]
            #expect(props?["preserves-vector-representation"] as? Bool == true, "\(name)")
        }
        // and nothing else in the folder but its own Contents.json
        let others = try fm.contentsOfDirectory(atPath: Fixtures.panelFolder.path)
            .filter { !$0.hasSuffix(".imageset") }
        #expect(others == ["Contents.json"])
    }

    /// The panel drawn from the draw list in a few states: every part it names draws, and the
    /// renders go to `ART_RENDER_DIR` when it is set.
    @Test func the_panel_draws_in_its_states() throws {
        let n = DrawList.modern.layout.controls.count
        var demo = Panel.demo()
        demo.transport.playing = true
        demo.playing_step808 = 3
        demo.playing_step909 = 5
        demo.playing_step303 = [2, 7]
        demo.meters = ["mixer1.meter": 200, "mixer2.meter": 120, "master.meter_l": 255,
                       "master.meter_r": 90]
        demo.gr_byte = 30
        let states: [(String, DrawFrame)] = [
            ("panel_demo", DrawFrame(panel: demo, pressed: [Bool](repeating: false, count: n),
                                     now: 10)),
            ("panel_pressed", DrawFrame(panel: demo, pressed: [Bool](repeating: true, count: n),
                                        now: 10)),
            ("panel_empty", DrawFrame(panel: Panel(), pressed: [Bool](repeating: false, count: n),
                                      now: 10)),
        ]
        let out = ProcessInfo.processInfo.environment["ART_RENDER_DIR"]
        for (name, f) in states {
            let rep = render(f, 2, withSpeckle: out != nil)
            #expect(inked(rep), "\(name)")
            if let out {
                let url = URL(fileURLWithPath: out).appendingPathComponent("\(name).png")
                try rep.representation(using: .png, properties: [:])!.write(to: url)
            }
        }
    }
}
#endif
