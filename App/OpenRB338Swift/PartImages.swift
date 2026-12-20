// the panel's pictures. Each part is rasterized
// once from the asset catalog's vector image at its size in pixels, and kept by name and size.
// The static layers (the parts under the controls, with the plates' speckle, and the art over
// them) are drawn into one picture each. Everything here may run off the main thread.

import RBMod
import RBLibrary
import RBPanel
import UIKit

/// The rasterized parts, by name and pixel size. Shared by the main thread and the builder.
final class PartImages: @unchecked Sendable {
    // Safe to share: every access to `images` holds the lock.
    private let lock = NSLock()
    private var images: [String: CGImage] = [:]

    /// The part `name` at `w` x `h` pixels; nil when the catalog has no such part.
    func image(_ name: String, _ w: Int, _ h: Int) -> CGImage? {
        let key = "\(name)@\(w)x\(h)"
        lock.lock()
        if let i = images[key] {
            lock.unlock()
            return i
        }
        lock.unlock()
        guard let i = rasterize(name, w, h) else { return nil }
        lock.lock()
        images[key] = i
        lock.unlock()
        return i
    }

    /// Forgets every picture (a new pixel scale).
    func clear() {
        lock.lock()
        images = [:]
        lock.unlock()
    }
}

/// A bitmap renderer of `w` x `h` pixels (one pixel a point), opaque or not.
func pixelRenderer(_ w: Int, _ h: Int, opaque: Bool = false) -> UIGraphicsImageRenderer {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = opaque
    format.preferredRange = .standard
    return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format)
}

/// The catalog's part `name` drawn into `w` x `h` pixels.
func rasterize(_ name: String, _ w: Int, _ h: Int) -> CGImage? {
    guard w > 0, h > 0, let img = UIImage(named: name) else { return nil }
    return pixelRenderer(w, h).image { _ in
        img.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
    }.cgImage
}

/// Premultiplied RGBA bytes (`speckle_overlay`'s) as an image.
func rgbaImage(_ px: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
    guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
    return CGImage(
        width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}

/// The speckle of the part `name` at `scale` pixels per panel unit, `w` x `h` pixels.
func speckleImage(_ name: String, _ scale: Double, _ w: Int, _ h: Int) -> CGImage? {
    guard let p = PartSet.embedded.part(name),
        let px = speckle_overlay(Speckle.ops(name), -Double(p.bleed), -Double(p.bleed), w, h,
                                 scale)
    else { return nil }
    return rgbaImage(px, w, h)
}

/// The kit's splash and name for the 808's mod window: the open mod's, the built-in kit's at launch.
struct ModWindow {
    let splash: UIImage?
    let name: String

    init(_ kit: Kit) {
        splash = kit.splash.flatMap { UIImage(data: Data($0)) }
        name = kit.name
    }

    static let builtin = ModWindow(Kit.builtin())
}

/// The pictures the panel at `k` pixels per unit shows now, made on every core: each item's
/// part at its size, and the split parts' over-parts. Returns the plates' speckle by part name.
func warm(_ items: [DrawItem], _ k: Double, _ images: PartImages) -> [String: CGImage] {
    var jobs: [(String, Int, Int)] = []
    var seen = Set<String>()
    func add(_ name: String, _ w: Int, _ h: Int) {
        if seen.insert("\(name)@\(w)x\(h)").inserted { jobs.append((name, w, h)) }
    }
    var split: [(String, Int, Int)] = []
    for item in items {
        guard case .part(let name, _, _) = item.content else { continue }
        let (pw, ph) = pixels(item.rect, k)
        add(name, pw, ph)
        if Speckle.split.contains(name) {
            add(Speckle.over_name(name), pw, ph)
            split.append((name, pw, ph))
        }
    }
    DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
        let (name, w, h) = jobs[i]
        _ = images.image(name, w, h)
    }
    // the speckle, each part on every core (Speckle.swift)
    let t0 = Date()
    var speckles: [String: CGImage] = [:]
    for (name, w, h) in split where speckles[name] == nil {
        speckles[name] = speckleImage(name, k, w, h)
    }
    speckleTime = Date().timeIntervalSince(t0)
    return speckles
}

/// Every other part at its own size, made on every core after the panel shows, so that a
/// change of state (a lit light, a pressed button) draws at once.
func warmRest(_ parts: PartSet, _ k: Double, _ images: PartImages) {
    let jobs = parts.parts.filter {
        !Speckle.split.contains($0.name)
            && !["panel", "desk_tile", "about_plate", "bg_transport_plugin"].contains($0.name)
    }
    DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
        let p = jobs[i]
        _ = images.image(p.name, max(1, Int((Double(p.w + 2 * p.bleed) * k).rounded())),
                         max(1, Int((Double(p.h + 2 * p.bleed) * k).rounded())))
    }
}

/// The items of one static layer (`under` or `over`) composed into a picture of the panel at
/// `k` pixels per unit from their warmed pictures: a split part with its speckle and its
/// over-part, and, under everything, the panel's seam color, so that no desk shows
/// between the parts.
func staticLayer(_ items: [DrawItem], _ k: Double, seam: Bool, _ images: PartImages,
                 _ speckles: [String: CGImage]) -> CGImage? {
    let w = Int((Double(PANEL_W) * k).rounded())
    let h = Int((Double(PANEL_H) * k).rounded())
    return pixelRenderer(w, h).image { ctx in
        if seam {
            UIColor(red: 0x14 / 255.0, green: 0x18 / 255.0, blue: 0x1b / 255.0, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        for item in items {
            guard case .part(let name, _, _) = item.content else { continue }
            let r = CGRect(x: Double(item.rect.x) * k, y: Double(item.rect.y) * k,
                           width: Double(item.rect.w) * k, height: Double(item.rect.h) * k)
            let (pw, ph) = pixels(item.rect, k)
            var layers = [images.image(name, pw, ph)]
            if let s = speckles[name] {
                layers += [s, images.image(Speckle.over_name(name), pw, ph)]
            }
            for case let img? in layers {
                UIImage(cgImage: img).draw(in: r)
            }
        }
    }.cgImage
}

/// The last speckle's cost (seconds), for the log. Written by the builder before the main
/// thread reads it.
nonisolated(unsafe) var speckleTime = 0.0

/// A panel rectangle's size in pixels at `k` pixels per unit, at least one.
func pixels(_ r: PanelRect, _ k: Double) -> (Int, Int) {
    (max(1, Int((Double(r.w) * k).rounded())), max(1, Int((Double(r.h) * k).rounded())))
}

/// The kit's name in Inter at `size` panel units in `ink`, centered in a picture of the
/// rectangle's size (clipped to it), as orb-ui lays it out.
func nameImage(_ name: String, _ size: Float, _ ink: UInt32, _ w: Int, _ h: Int, _ k: Double)
    -> CGImage?
{
    let font = UIFont(name: "Inter-Regular", size: CGFloat(Double(size) * k))
        ?? .systemFont(ofSize: CGFloat(Double(size) * k))
    let color = UIColor(
        red: CGFloat((ink >> 16) & 0xff) / 255, green: CGFloat((ink >> 8) & 0xff) / 255,
        blue: CGFloat(ink & 0xff) / 255, alpha: 1)
    let text = NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: color])
    let box = text.boundingRect(with: CGSize(width: CGFloat(w), height: .greatestFiniteMagnitude),
                                options: [.usesLineFragmentOrigin], context: nil)
    return pixelRenderer(w, h).image { _ in
        text.draw(with: CGRect(x: (CGFloat(w) - box.width) / 2, y: (CGFloat(h) - box.height) / 2,
                               width: box.width, height: box.height),
                  options: [.usesLineFragmentOrigin], context: nil)
    }.cgImage
}

/// The splash picture filling `w` x `h` pixels.
func splashImage(_ splash: UIImage?, _ w: Int, _ h: Int) -> CGImage? {
    guard let splash else { return nil }
    return pixelRenderer(w, h).image { _ in
        splash.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
    }.cgImage
}
