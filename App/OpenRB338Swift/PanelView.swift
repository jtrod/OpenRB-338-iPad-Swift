// the panel's view. A `UIView` hosted in
// SwiftUI draws `RBPanel`'s draw list with Core Animation layers:
// - the desk around the panel, one picture per window size;
// - the parts under the controls (with the plates' speckle) and the art over them, one picture
//   each, made off the main thread;
// - one layer per other item, kept by its key, updated only when its item changes.
// Each display-link frame syncs the link and the controller, makes the list and updates the
// layers. Every finger goes to the controller with its own identifier (the touch path).

import QuartzCore
import RBPanel
import SwiftUI
import UIKit

final class PanelUIView: UIView {
    private let host: AudioHost
    private let list = DrawList.modern
    private let images = PartImages()
    /// The mod window's version the pictures were made for.
    private var modWindowShown = 0

    private let deskLayer = CALayer()
    /// The panel, at its place in the window; its sublayers are in points.
    private let panelLayer = CALayer()
    private let underLayer = CALayer()
    private let overLayer = CALayer()
    /// One layer per item key, and the item it shows.
    private var layers: [String: CALayer] = [:]
    private var shown: [String: DrawItem] = [:]
    /// The pictures of the splash and the name, by key.
    private var specials: [String: CGImage] = [:]

    /// The panel's place in the window, and the geometry the static pictures were made for.
    private var view = RBPanel.View(origin: Pos2(0, 0), scale: 1)
    private var builtFor: (CGSize, CGFloat)?
    /// Whether the static pictures of the current geometry are in place.
    private var ready = false
    private var build = 0

    /// The debug overlay: the late calls and the frame rate, off until a
    /// three-finger tap on the logo, in every build (an iPad Air 13-inch (M4) is measured with it).
    private let overlay = UILabel()
    private var overlayFrames: UInt64 = 0
    private var overlayTime: CFTimeInterval = 0

    private var displayLink: CADisplayLink?
    /// Frames drawn, for the debug overlay's frame rate.
    private(set) var frames: UInt64 = 0
    /// No frames while the panel is covered (the portrait message) or the app is not active.
    var paused = false {
        didSet { displayLink?.isPaused = paused }
    }

    init(host: AudioHost) {
        self.host = host
        super.init(frame: .zero)
        // every finger, not only the first (spec, "Several controls can be held
        // at once")
        isMultipleTouchEnabled = true
        backgroundColor = .black
        #if DEBUG
        host.scriptAction = { [weak self] in self?.script($0) ?? false }
        #endif
        for l in [deskLayer, panelLayer] {
            l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
            layer.addSublayer(l)
        }
        overlay.isHidden = true
        overlay.isUserInteractionEnabled = false
        overlay.numberOfLines = 0
        overlay.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        overlay.textColor = .white
        overlay.backgroundColor = UIColor(white: 0, alpha: 0.6)
        overlay.accessibilityIdentifier = "debug-overlay"
        addSubview(overlay)
        let threeFingers = UITapGestureRecognizer(target: self, action: #selector(threeFingerTap))
        threeFingers.numberOfTouchesRequired = 3
        // the touches still reach the controller (the logo is not a control)
        threeFingers.cancelsTouchesInView = false
        threeFingers.delaysTouchesBegan = false
        threeFingers.delaysTouchesEnded = false
        addGestureRecognizer(threeFingers)
        for (l, z) in [(underLayer, -1.0), (overLayer, Double(DrawLayer.over.rawValue) * 10_000)] {
            l.zPosition = z
            l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
            panelLayer.addSublayer(l)
        }
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    deinit {
        displayLink?.invalidate()
    }

    private var ppp: CGFloat { window?.screen.scale ?? traitCollection.displayScale }

    // MARK: - Geometry

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 0, size.height > 0, size.width >= size.height else { return }
        if let (s, p) = builtFor, s == size, p == ppp { return }
        defer { placeOverlay() }
        builtFor = (size, ppp)
        // the panel whole, as large as the window allows, centered (orb-ui's `View::fit`)
        view = RBPanel.View.fit(PanelRect(0, 0, Float(size.width), Float(size.height)),
                                Float(ppp))
        host.controller.scale = view.scale
        let s = CGFloat(view.scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        deskLayer.frame = bounds
        panelLayer.frame = CGRect(x: CGFloat(view.origin.x), y: CGFloat(view.origin.y),
                                  width: CGFloat(PANEL_W) * s, height: CGFloat(PANEL_H) * s)
        underLayer.frame = panelLayer.bounds
        overLayer.frame = panelLayer.bounds
        // a new size: every picture is made again
        ready = false
        for l in layers.values { l.removeFromSuperlayer() }
        layers = [:]
        shown = [:]
        specials = [:]
        CATransaction.commit()
        images.clear()
        rebuild(size)
    }

    /// Makes the desk, the static pictures and the parts' pictures off the main thread, then
    /// puts them in place.
    private func rebuild(_ size: CGSize) {
        build += 1
        let id = build
        let view = self.view
        let ppp = self.ppp
        let k = Double(view.scale) * Double(ppp)
        let list = self.list
        let images = self.images
        let items = list.items(frameNow())
        DispatchQueue.global(qos: .userInitiated).async {
            let start = Date()
            let desk = deskImage(size, ppp, view)
            let speckles = warm(items, k, images)
            let under = staticLayer(items.filter { $0.layer == .under }, k, seam: true, images,
                                    speckles)
            let over = staticLayer(items.filter { $0.layer == .over }, k, seam: false, images,
                                   speckles)
            let cost = Date().timeIntervalSince(start)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.build == id else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.deskLayer.contents = desk
                self.underLayer.contents = under
                self.overLayer.contents = over
                CATransaction.commit()
                self.ready = true
                self.host.log.info(
                    "panel pictures made in \(cost, format: .fixed(precision: 2)) s, the speckle in \(speckleTime, format: .fixed(precision: 2)) s")
                self.update()
                DispatchQueue.global(qos: .utility).async {
                    warmRest(list.parts, k, images)
                }
            }
        }
    }

    // MARK: - The frame loop

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.isPaused = paused
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        // the link collects the garbage and reads the snapshot; held buttons step on
        host.sync()
        host.controller.frame(time: CACurrentMediaTime(), anyTouches: fingersDown)
        host.sync()
        update()
        frames += 1
        updateOverlay(link.timestamp)
    }

    // MARK: - The debug overlay

    @objc private func threeFingerTap(_ g: UITapGestureRecognizer) {
        toggleOverlay((0..<g.numberOfTouches).map { g.location(ofTouch: $0, in: self) })
    }

    /// Shows or hides the overlay when every finger of the tap (view points) is on the logo.
    @discardableResult
    func toggleOverlay(_ fingers: [CGPoint]) -> Bool {
        guard let logo = list.items(frameNow()).first(where: { $0.key == "logo" })?.rect,
            !fingers.isEmpty
        else { return false }
        let onLogo = fingers.allSatisfy { pt in
            let p = view.to_panel(Pos2(Float(pt.x), Float(pt.y)))
            return p.x >= logo.x && p.x <= logo.x + logo.w && p.y >= logo.y
                && p.y <= logo.y + logo.h
        }
        guard onLogo else { return false }
        overlay.isHidden.toggle()
        overlayFrames = frames
        overlayTime = CACurrentMediaTime()
        overlay.text = " late calls \(host.lateCalls) \n -- fps "
        placeOverlay()
        return true
    }

    /// The overlay in the desk margin left of the panel, at its bottom (over the panel's
    /// corner when the window has no margin), as the Rust app's status.
    private func placeOverlay() {
        let size = overlay.sizeThatFits(CGSize(width: 200, height: 100))
        let margin = CGFloat(view.origin.x)
        let x = margin >= size.width + 8 ? (margin - size.width) / 2 : 4
        overlay.frame = CGRect(x: x, y: bounds.height - size.height - 12, width: size.width,
                               height: size.height)
    }

    /// Once a second: the frames drawn in it, and the late calls so far.
    private func updateOverlay(_ now: CFTimeInterval) {
        guard !overlay.isHidden, now - overlayTime >= 1 else { return }
        let fps = Double(frames - overlayFrames) / (now - overlayTime)
        overlay.text = " late calls \(host.lateCalls) \n \(Int(fps.rounded())) fps "
        placeOverlay()
        overlayFrames = frames
        overlayTime = now
    }

    private func frameNow() -> DrawFrame {
        DrawFrame(panel: host.controller.panel, pressed: host.controller.pressed,
                  now: CACurrentMediaTime())
    }

    /// The layers of the items that changed since the last frame.
    private func update() {
        guard ready else { return }
        if modWindowShown != host.modWindowVersion {
            // another mod: its splash and name are made again
            modWindowShown = host.modWindowVersion
            specials = [:]
            for (key, item) in shown {
                switch item.content {
                case .splash, .modName: shown[key] = nil
                default: break
                }
            }
        }
        let items = list.items(frameNow())
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var seen = Set<String>()
        for (i, item) in items.enumerated() where item.layer != .under && item.layer != .over {
            seen.insert(item.key)
            if shown[item.key] == item { continue }
            let l: CALayer
            if let known = layers[item.key] {
                l = known
            } else {
                l = CALayer()
                l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(),
                             "transform": NSNull(), "hidden": NSNull(), "anchorPoint": NSNull()]
                panelLayer.addSublayer(l)
                layers[item.key] = l
            }
            l.zPosition = Double(item.layer.rawValue) * 10_000 + Double(i)
            show(item, in: l)
            l.isHidden = false
            shown[item.key] = item
        }
        // the items not drawn this frame (a mark not selected, a part named `-`)
        for (key, l) in layers where !seen.contains(key) && !l.isHidden {
            l.isHidden = true
            shown[key] = nil
        }
        CATransaction.commit()
    }

    /// Puts `item` in its layer: its picture, its place and its rotation.
    private func show(_ item: DrawItem, in l: CALayer) {
        let s = CGFloat(view.scale)
        let k = Double(view.scale) * Double(ppp)
        let r = item.rect
        let (pw, ph) = pixels(r, k)
        let size = CGSize(width: CGFloat(r.w) * s, height: CGFloat(r.h) * s)
        var pivot = CGPoint(x: 0.5, y: 0.5)
        var angle: CGFloat = 0
        switch item.content {
        case .part(let name, let a, let p):
            l.contents = images.image(name, pw, ph)
            pivot = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
            angle = CGFloat(a)
        case .splash:
            let key = "\(item.key)@\(pw)x\(ph)"
            if specials[key] == nil { specials[key] = splashImage(host.modWindow.splash, pw, ph) }
            l.contents = specials[key]
        case .modName(let fontSize, let ink):
            let key = "\(item.key)@\(pw)x\(ph)"
            if specials[key] == nil {
                specials[key] = nameImage(host.modWindow.name, fontSize, ink, pw, ph, k)
            }
            l.contents = specials[key]
        }
        l.transform = CATransform3DIdentity
        l.bounds = CGRect(origin: .zero, size: size)
        l.anchorPoint = pivot
        l.position = CGPoint(x: CGFloat(r.x) * s + pivot.x * size.width,
                             y: CGFloat(r.y) * s + pivot.y * size.height)
        if angle != 0 {
            // clockwise in the panel's y-down space, as UIKit's
            l.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
        }
    }

    // MARK: - Touches: each finger's id, phase and point in panel units

    /// The id of each finger on the view, from its began to its ended or cancelled.
    private var touchIds: [ObjectIdentifier: UInt64] = [:]
    private var nextTouchId: UInt64 = 1
    #if DEBUG
    /// The script's fingers down (they have no `UITouch`).
    private var scriptFingers = 0
    #endif

    /// Whether a finger is down: without one, the controller lets go of every grab.
    private var fingersDown: Bool {
        #if DEBUG
        if scriptFingers > 0 { return true }
        #endif
        return !touchIds.isEmpty
    }

    private func send(_ touches: Set<UITouch>, _ phase: TouchPhase) {
        for touch in touches {
            let key = ObjectIdentifier(touch)
            let id: UInt64
            if let known = touchIds[key] {
                id = known
            } else {
                id = nextTouchId
                nextTouchId += 1
                touchIds[key] = id
            }
            forward(id, phase, touch.location(in: self))
            if phase == .end || phase == .cancel {
                touchIds[key] = nil
            }
        }
        // the commands go at once
        host.sync()
    }

    /// One finger's event at `pos` (view points) to the controller, in panel units.
    private func forward(_ id: UInt64, _ phase: TouchPhase, _ pos: CGPoint) {
        let screen = bounds
        let p = view.to_panel(Pos2(Float(pos.x), Float(pos.y)))
        // where the system's swipes start (`touch.rs`'s EDGE, in points)
        let edge = CGFloat(EDGE)
        let nearEdge = pos.x - screen.minX < edge || screen.maxX - pos.x < edge
            || pos.y - screen.minY < edge || screen.maxY - pos.y < edge
        host.controller.touch(id, phase, p, nearEdge: nearEdge, time: CACurrentMediaTime())
    }

    #if DEBUG
    /// The script's touches, through the same path as a finger's (the Rust app's script):
    /// `tap:<x>,<y>` (a finger down and up at view points) and `drag:<x>,<y>,<dy>` (down at
    /// x,y, moved by dy points in four steps, up), `tap3:<x>,<y>` (the three-finger tap's
    /// handler).
    func script(_ action: String) -> Bool {
        func touch(_ id: UInt64, _ phase: TouchPhase, _ x: Float, _ y: Float) {
            if phase == .start { scriptFingers += 1 }
            if phase == .end { scriptFingers -= 1 }
            forward(id, phase, CGPoint(x: CGFloat(x), y: CGFloat(y)))
            host.sync()
        }
        if action.hasPrefix("tap:") {
            let xy = action.dropFirst(4).split(separator: ",").compactMap { Float($0) }
            guard xy.count == 2 else { return false }
            touch(1_000_000, .start, xy[0], xy[1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                touch(1_000_000, .end, xy[0], xy[1])
            }
            return true
        }
        if action.hasPrefix("tap3:") {
            // the three-finger tap's handler, with three points 6 apart around x,y (the
            // simulator cannot make a three-finger tap)
            let xy = action.dropFirst(5).split(separator: ",").compactMap { Double($0) }
            guard xy.count == 2 else { return false }
            let pts = [-6.0, 0, 6].map { CGPoint(x: xy[0] + $0, y: xy[1]) }
            host.log.info("tap3 on the logo: \(self.toggleOverlay(pts))")
            return true
        }
        if action.hasPrefix("drag:") {
            let v = action.dropFirst(5).split(separator: ",").compactMap { Float($0) }
            guard v.count == 3 else { return false }
            let id: UInt64 = 1_000_001
            touch(id, .start, v[0], v[1])
            for k in 1...4 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 * Double(k)) {
                    touch(id, .move, v[0], v[1] + v[2] * Float(k) / 4)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                touch(id, .end, v[0], v[1] + v[2])
            }
            return true
        }
        return false
    }
    #endif

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, .start)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, .move)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, .end)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(touches, .cancel)
    }
}

struct PanelView: UIViewRepresentable {
    let host: AudioHost
    var paused = false

    func makeUIView(context: Context) -> PanelUIView { PanelUIView(host: host) }
    func updateUIView(_ uiView: PanelUIView, context: Context) {
        if uiView.paused != paused { uiView.paused = paused }
    }
}
