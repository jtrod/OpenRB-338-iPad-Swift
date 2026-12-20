// the app's audio, ported from the Rust app's
// `ios/OpenRB338/AudioHost.swift` onto `RBPlayer`'s `Output` in place of the Rust render
// function. The panel's side (the controller, the link and the startup song) is made here too,
// as the Rust host makes `orb_app_new`.
//
// The output runs while the app is in the foreground, since the panel's own Play and its
// controls need it at any moment. In the background it keeps running only while a song plays:
// it is released at once when the app leaves stopped, and a moment after a song stops there
// (spec, "Playback continues in the background").

import AVFAudio
import Observation
import RBEngine
import RBLibrary
import RBMod
import RBPanel
import RBPlayer
import UIKit
import os

@Observable
final class AudioHost {
    /// What the debug line shows.
    private(set) var status = "stopped"
    /// The render calls that took longer than their frames last, from the snapshot.
    @ObservationIgnored private(set) var lateCalls: UInt64 = 0

    /// The panel: its model and its gestures, wired to the player through the link.
    let controller = Controller()
    let link: Link
    /// The open song and its document: every sync of the
    /// panel and every change of the song or the kit goes through it, so its `note_edits` sees
    /// each edit before the link sends it.
    let session: SongSession
    private let output: Output
    private var configurationObserver: NSObjectProtocol?
    /// The main thread's tick. A timer, not a display link: it keeps firing in the background
    /// while the audio session is active, so a song that stops there is still noticed.
    private var timer: DispatchSourceTimer?
    private(set) var playing = false
    private var inBackground = false
    /// When the song was first seen stopped while the output runs.
    private var stoppedSince: Date?
    /// No new start of the output before this (after a refusal, or while the system holds
    /// the session for a call).
    private var retryAt = Date.distantPast
    /// Ticks since the last debug log line.
    private var ticksSinceLog = 0
    #if DEBUG
    /// Script actions handled by the panel's view (its touches); returns whether it handled
    /// one.
    @ObservationIgnored var scriptAction: ((String) -> Bool)?
    #endif
    /// The 808's mod window: the open mod's splash and name, and a
    /// count the panel's view compares to make its pictures again.
    @ObservationIgnored private(set) var modWindow = ModWindow.builtin
    @ObservationIgnored private(set) var modWindowVersion = 0
    /// Called at the end of every tick.
    @ObservationIgnored var onTick: (() -> Void)?
    let log = Logger(subsystem: "local.openrb338swift.ipad", category: "audio")

    init() {
        // the new song on the built-in kit, with OpenRB-338's template in A1 (Template.swift),
        // as OpenRB-338 starts (a design decision; before, the silent empty
        // song of)
        let kit = try? Standard.builtinSamples()
        let (link, audio) = Link.make(Tables(), kit)
        self.link = link
        session = SongSession(link: link)
        controller.link = link
        session.new_song(kit, &controller.panel)
        output = Output(audio)
        let center = NotificationCenter.default
        if #available(iOS 27, *) {
            center.addObserver(
                self, selector: #selector(sessionInactive(_:)),
                name: AVAudioSession.didBecomeInactiveNotification, object: nil)
        } else {
            center.addObserver(
                self, selector: #selector(interrupted(_:)),
                name: AVAudioSession.interruptionNotification, object: nil)
        }
        center.addObserver(
            self, selector: #selector(routeChanged(_:)),
            name: AVAudioSession.routeChangeNotification, object: nil)
        center.addObserver(
            self, selector: #selector(enteredBackground(_:)),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(
            self, selector: #selector(enteringForeground(_:)),
            name: UIApplication.willEnterForegroundNotification, object: nil)
        configurationObserver = output.onConfigurationChange { [weak self] in
            // the engine stopped itself for a new route, rate or a media-services reset: the
            // next tick starts it again
            MainActor.assumeIsolated {
                self?.log.info("engine configuration changed")
                self?.retryAt = .distantPast
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
        _ = startOutput()
    }

    deinit {
        timer?.cancel()
        output.stop()
    }

    // MARK: - The panel's transport

    /// Play or Stop, as the panel's buttons do (through the model's events and the link).
    func press(_ id: String) {
        controller.panel.events.append(.press(id: id))
        sync()
    }

    /// One turn of the panel: its edits noted and sent, the engine's state taken.
    func sync() {
        session.sync(&controller.panel)
    }

    #if DEBUG
    /// The 808's bass drum on every beat of the shown pattern, as four taps on its steps would
    /// light it: the script's `beat`, for checks that cannot tap.
    func lightBeat() {
        for step in stride(from: 0, to: 16, by: 4) {
            controller.panel.events.append(.step808(instrument: 1, step: step, on: true))
        }
        sync()
    }
    #endif

    // MARK: - Songs and mods

    /// Opens the song `opened`, read from `url`, with `kit`: the player and the panel take it
    /// through the session, which records its document, and the mod window shows the kit. A
    /// song the player refuses leaves everything as it was.
    func open(_ opened: OpenedSong, _ url: URL, _ kit: Kit) throws(LoadRefused) {
        try session.open(opened, path: url, samples: kit.samples, &controller.panel)
        showMod(kit)
    }

    /// The drum machines of the open song take `kit`'s samples, and the mod window shows it;
    /// the song names the mod, which a save writes.
    func setMod(_ kit: Kit) {
        session.set_mod(kit, &controller.panel)
        showMod(kit)
    }

    /// New: the song the app starts with, on the built-in kit.
    func newSong() {
        let kit = Kit.builtin()
        session.new_song(kit.samples, &controller.panel)
        showMod(kit)
    }

    /// Opens the recovery copy at `copy` as the changed song whose file is `original`, with the
    /// kit `kit` gives for it.
    func restore(copy: URL, original: URL?, kit: (OpenedSong) -> Kit) throws(OpenMessage) {
        let k = try session.restore(copy: copy, original: original, kit: kit, &controller.panel)
        showMod(k)
    }

    private func showMod(_ kit: Kit) {
        modWindow = ModWindow(kit)
        modWindowVersion += 1
        log.info("kit \(kit.name, privacy: .public)")
    }

    // MARK: - Output

    /// Activates the session and starts the engine; `false` when the system refuses.
    private func startOutput() -> Bool {
        if output.isRunning { return true }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setPreferredSampleRate(44_100)
            try session.setPreferredIOBufferDuration(256.0 / 44_100.0)
            try session.setActive(true)
        } catch {
            log.error("session: \(error.localizedDescription)")
            status = "audio session refused: \(error.localizedDescription)"
            retryAt = Date().addingTimeInterval(1)
            return false
        }
        do {
            // at 44.1 kHz; the engine converts when the hardware runs at another rate
            try output.start()
        } catch {
            log.error("engine: \(error.localizedDescription)")
            status = "audio output refused: \(error.localizedDescription)"
            retryAt = Date().addingTimeInterval(1)
            return false
        }
        stoppedSince = nil
        log.info("output started")
        return true
    }

    /// Stops the engine and lets the session go, so the app no longer holds the output.
    private func stopOutput() {
        stoppedSince = nil
        guard output.isRunning else { return }
        output.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        log.info("output stopped")
    }

    // MARK: - The tick

    private func tick() {
        sync()
        let snapshot = link.player_().snapshot()
        playing = snapshot.playing
        // the output is wanted in the foreground, and in the background while a song plays;
        // after an interruption or a configuration change it comes back by itself
        if (!inBackground || playing) && !output.isRunning && Date() >= retryAt {
            _ = startOutput()
        }
        if inBackground && output.isRunning && !playing {
            // keep the output a moment after Stop, so the stop itself is rendered
            let since = stoppedSince ?? Date()
            stoppedSince = since
            if Date().timeIntervalSince(since) > 1.0 { stopOutput() }
        } else {
            stoppedSince = nil
        }
        let rate = Int(AVAudioSession.sharedInstance().sampleRate)
        let out = output.isRunning ? "output on, device \(rate) Hz" : "output off"
        lateCalls = UInt64(snapshot.lateCalls)
        let text = "\(playing ? "playing" : "stopped"), \(out), late calls \(snapshot.lateCalls)"
        if text != status { status = text }
        onTick?()
        #if DEBUG
        // every 2 s, with the rendered time, for checks that cannot listen (the background)
        ticksSinceLog += 1
        if ticksSinceLog >= 20 {
            ticksSinceLog = 0
            let rendered = Double(snapshot.frames) / 44_100
            let (ml, mr) = snapshot.masterMeters
            log.info(
                "\(text, privacy: .public), rendered \(rendered, format: .fixed(precision: 1)) s, master meters \(ml) \(mr)"
            )
        }
        #endif
    }

    // MARK: - Background, interruptions and routes

    @objc private func enteredBackground(_ note: Notification) {
        inBackground = true
        sync()
        if !link.player_().snapshot().playing { stopOutput() }
    }

    @objc private func enteringForeground(_ note: Notification) {
        inBackground = false
        _ = startOutput()
    }

    /// The system made the session inactive (a call, Siri, another app's audio) and stopped
    /// the engine. The song is shown stopped and Play starts it again; nothing resumes by
    /// itself. A deactivation the app asked for itself (`stopOutput`) is ignored.
    @available(iOS 27, *)
    @objc private func sessionInactive(_ note: Notification) {
        let context =
            note.userInfo?[AVAudioSession.deactivationContextKey]
            as? AVAudioSession.DeactivationContext
        if context?.source == .app { return }
        DispatchQueue.main.async { self.systemDeactivated() }
    }

    /// Before iPadOS 27: the system's interruption (a call, Siri) began. Its end needs nothing:
    /// the tick starts the output again once the system allows it.
    @objc private func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            AVAudioSession.InterruptionType(rawValue: raw) == .began
        else { return }
        DispatchQueue.main.async { self.systemDeactivated() }
    }

    /// What a deactivation by the system leaves: the engine stopped and the song stopped. The
    /// tick starts the output again once the system lets it (the Stop is rendered then, and
    /// the panel shows the song stopped).
    private func systemDeactivated() {
        log.info("session made inactive by the system")
        press("transport.stop")
        output.stop()
        stoppedSince = nil
        retryAt = Date().addingTimeInterval(1)
    }

    @objc private func routeChanged(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
            let reason = AVAudioSession.RouteChangeReason(rawValue: raw)
        else { return }
        if reason == .oldDeviceUnavailable {
            DispatchQueue.main.async { self.outputDeviceGone() }
        }
    }

    /// Headphones unplugged: stop rather than blast the speaker (Apple's convention).
    private func outputDeviceGone() {
        log.info("output device gone")
        press("transport.stop")
    }

    #if DEBUG
    // MARK: - Simulator checks

    /// The steps of a `-at <seconds> <action>` launch argument, run through the same paths as
    /// the panel and the system notifications: `beat` (the 808's bass drum on the beats),
    /// `play` and `stop` (the panel's transport), `edit` (a knob turned: a change to the song), `step` (an 808 step flipped: a change to
    /// the pattern),
    /// `interrupt` (the system made the session inactive), `route` (the output device went
    /// away and the engine stopped for the new route), and the view's `tap:` and `drag:`.
    func runScript(_ arguments: [String]) {
        var i = 0
        while i + 2 < arguments.count {
            guard arguments[i] == "-at", let seconds = Double(arguments[i + 1]) else {
                i += 1
                continue
            }
            let action = arguments[i + 2]
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { self.run(action) }
            i += 3
        }
    }

    private func run(_ action: String) {
        log.info("script: \(action, privacy: .public)")
        switch action {
        case "beat": lightBeat()
        case "step":
            // a change to the pattern: the 808's bass drum step 2 flipped, as a tap on it would;
            // saved in either mode, where a knob of a song-mode song is not
            let on = !controller.panel.steps808[1][1]
            controller.panel.events.append(.step808(instrument: 1, step: 1, on: on))
            sync()
        case "edit":
            // a change to the song: the first 303's cutoff turned, as a drag on it would
            let p = controller.panel.knob("tb303_1.cutoff")
            controller.panel.set_knob("tb303_1.cutoff", p > 500 ? p - 300 : p + 300)
            sync()
        case "play": press("transport.play")
        case "stop": press("transport.stop")
        case "interrupt": systemDeactivated()
        case "route":
            outputDeviceGone()
            output.stop()
            retryAt = .distantPast
        default:
            if scriptAction?(action) != true {
                log.error("script: unknown action \(action, privacy: .public)")
            }
        }
    }
    #endif
}
