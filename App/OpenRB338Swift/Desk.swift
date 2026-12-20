// the desk around the panel, after orb-ui's `backdrop.rs`
// (`paint`): in a window whose shape is not the panel's, the free space at the sides (or above
// and below) is a dark matte desk with the unit's soft cast shadow on it. Drawn once per
// window size into one picture: the desk's vertical gradient, the speckle and brushing of
// `desk_tile` repeated at one pixel per point, the darkening toward the window's edges, and
// the shadows.

import RBPanel
import UIKit

/// The desk's gradient, top and bottom. (`DESK_TOP`, `DESK_BOTTOM`)
private let DESK_TOP = UIColor(red: 0x1d / 255.0, green: 0x20 / 255.0, blue: 0x23 / 255.0, alpha: 1)
private let DESK_BOTTOM = UIColor(red: 0x13 / 255.0, green: 0x15 / 255.0, blue: 0x17 / 255.0, alpha: 1)
/// The side of the desk's tile in points. (`TILE`)
private let TILE = 256

/// The desk's tile: `desk_tile`'s speckle and brushing (it is only speckle), at one pixel per
/// point, made once.
private let deskTile: CGImage? = {
    guard let px = speckle_overlay(Speckle.ops("desk_tile"), 0, 0, TILE, TILE, 1) else {
        return nil
    }
    return rgbaImage(px, TILE, TILE)
}()

/// The desk over a window of `size` points at `ppp` pixels per point, around the panel at
/// `view`. (`backdrop::paint`)
func deskImage(_ size: CGSize, _ ppp: CGFloat, _ view: RBPanel.View) -> CGImage? {
    let w = Int((size.width * ppp).rounded())
    let h = Int((size.height * ppp).rounded())
    guard w > 0, h > 0 else { return nil }
    let s = CGFloat(view.scale)
    let unit = CGRect(x: CGFloat(view.origin.x), y: CGFloat(view.origin.y),
                      width: CGFloat(PANEL_W) * s, height: CGFloat(PANEL_H) * s)
    let wide = unit.width < size.width - 0.5
    let tall = unit.height < size.height - 0.5
    return pixelRenderer(w, h, opaque: true).image { r in
        let cg = r.cgContext
        cg.scaleBy(x: ppp, y: ppp)
        let all = CGRect(origin: .zero, size: size)
        // the gradient, top to bottom
        let gradient = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [DESK_TOP.cgColor, DESK_BOTTOM.cgColor] as CFArray, locations: [0, 1])!
        cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height),
                              options: [])
        // the tile, only where the desk shows, at one pixel per point
        if wide || tall, let tile = deskTile {
            let img = UIImage(cgImage: tile)
            var y: CGFloat = 0
            while y < size.height {
                var x: CGFloat = 0
                while x < size.width {
                    img.draw(in: CGRect(x: x, y: y, width: CGFloat(TILE), height: CGFloat(TILE)))
                    x += CGFloat(TILE)
                }
                y += CGFloat(TILE)
            }
        }
        if let v = vignette() {
            cg.interpolationQuality = .high
            UIImage(cgImage: v).draw(in: all)
        }
        // the shadows: a band of 12 panel pixels from 5 left of the unit at 55 % and one of 20
        // from 8 inside its right edge at 85 %, blurred with a deviation of 5
        let ph = CGFloat(PANEL_H)
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: unit.minX + x * s, y: unit.minY + y * s, width: w * s, height: h * s)
        }
        if wide {
            blurredRect(cg, rect(-5, 0, 12, ph), 5 * s, 0.55, ppp)
            blurredRect(cg, rect(616, 0, 20, ph), 5 * s, 0.85, ppp)
        }
        if tall {
            blurredRect(cg, rect(0, -5, CGFloat(PANEL_W), 12), 5 * s, 0.55, ppp)
            blurredRect(cg, rect(0, ph - 8, CGFloat(PANEL_W), 20), 5 * s, 0.85, ppp)
        }
    }.cgImage
}

/// The window's edges darkened: the radial gradient over the whole area (an ellipse of 0.75
/// of its width and height), clear to 62 % of the radius, then to 50 % black, on orb-ui's
/// 16 x 16 grid, drawn stretched. (`vignette`)
private func vignette() -> CGImage? {
    let n = 17
    var px = [UInt8](repeating: 0, count: n * n * 4)
    for j in 0..<n {
        for i in 0..<n {
            let (u, v) = (Float(i) / 16, Float(j) / 16)
            let t = ((u - 0.5) * (u - 0.5) + (v - 0.5) * (v - 0.5)).squareRoot() / 0.75
            let a = t < 0.62 ? 0 : 0.5 * min((t - 0.62) / 0.38, 1)
            px[(j * n + i) * 4 + 3] = UInt8((a * 255).rounded())
        }
    }
    return rgbaImage(px, n, n)
}

/// The error function (Abramowitz and Stegun 7.1.26, error below 1.5e-7). (`erf`)
private func erf(_ x: CGFloat) -> CGFloat {
    let t = 1 / (1 + 0.327_591_1 * abs(x))
    let p = ((((1.061_405_4 * t - 1.453_152_1) * t + 1.421_413_8) * t - 0.284_496_74) * t
        + 0.254_829_6) * t
    let y = 1 - p * exp(-x * x)
    return x < 0 ? -y : y
}

/// How much of a band from `a` to `b` a Gaussian blur of deviation `sigma` leaves at `x`.
/// (`band`)
private func band(_ x: CGFloat, _ a: CGFloat, _ b: CGFloat, _ sigma: CGFloat) -> CGFloat {
    let k = 2.0.squareRoot() * sigma
    return 0.5 * (erf((x - a) / k) - erf((x - b) / k))
}

/// A black rectangle `r` blurred with a Gaussian of deviation `sigma` at `opacity` (points),
/// drawn pixel by pixel over the rectangle grown by three deviations. (`blurred_rect`)
private func blurredRect(_ cg: CGContext, _ r: CGRect, _ sigma: CGFloat, _ opacity: CGFloat,
                         _ ppp: CGFloat) {
    guard sigma > 0 else { return }
    let area = r.insetBy(dx: -3 * sigma, dy: -3 * sigma)
    let w = max(1, Int((area.width * ppp).rounded(.up)))
    let h = max(1, Int((area.height * ppp).rounded(.up)))
    let xs = (0..<w).map { band(area.minX + (CGFloat($0) + 0.5) / ppp, r.minX, r.maxX, sigma) }
    var px = [UInt8](repeating: 0, count: w * h * 4)
    for j in 0..<h {
        let fy = band(area.minY + (CGFloat(j) + 0.5) / ppp, r.minY, r.maxY, sigma)
        for i in 0..<w {
            let a = opacity * fy * xs[i]
            px[(j * w + i) * 4 + 3] = UInt8(max(0, min(255, (a * 255).rounded())))
        }
    }
    if let img = rgbaImage(px, w, h) {
        UIImage(cgImage: img).draw(
            in: CGRect(x: area.minX, y: area.minY, width: CGFloat(w) / ppp,
                       height: CGFloat(h) / ppp))
    }
}
