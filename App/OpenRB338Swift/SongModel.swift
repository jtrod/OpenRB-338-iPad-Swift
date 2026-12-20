// ported from the Rust app's
// `ios/OpenRB338/SongModel.swift` (`SongModel`, `SongMenu`, `SongPrompts`) onto `SongSession`, in
// place of the Rust app's `orb_app_*` calls. Messages go to the app's own message alert
// (`LibraryModel.report`), where the Rust app has the panel's message box.

import Observation
import RBLibrary
import RBPanel
import SwiftUI
import os

/// The song's state for the screens and the one gate for replacing it (the Rust
/// app's): New, opening a song from the library, by Import… or sent from another app
/// all go through `replace`, which asks Save / Don't Save / Cancel when the song has unsaved
/// changes. Also Save, Save As… and the recovery copy. Main thread only.
@Observable
final class SongModel {
    /// Whether the song has unsaved changes, its name and whether it has a file, as the session
    /// last said (`refresh`, on the audio host's tick and after every action here).
    private(set) var modified = false
    private(set) var name = "Untitled"
    private(set) var hasFile = false

    /// The prompt that is up, if any. One at a time, shown by one alert: SwiftUI drops a second
    /// alert presented while the first is going away.
    enum Prompt: Equatable {
        /// Save / Don't Save / Cancel.
        case question
        /// Save As…'s name.
        case name
        /// Replace the file that has the name typed?
        case replace(SaveTarget)
    }
    private(set) var prompt: Prompt?
    /// What is typed in the name prompt.
    var nameDraft = ""
    /// The last name typed was empty: the prompt says so.
    private(set) var nameRefused = false
    /// When the last prompt closed: the next waits until it has gone (`follow`).
    @ObservationIgnored private var closedAt = Date.distantPast

    let library: Library
    /// Called after Save As wrote a new file, so the library's lists show it.
    @ObservationIgnored var onSaved: (() -> Void)?
    /// Shows a message in the app's message alert.
    @ObservationIgnored var report: ((OpenMessage) -> Void)?

    /// What runs once the song may be replaced: set by `replace` while the question, the name
    /// prompt or the Replace question is up; dropped by Cancel at any of them.
    @ObservationIgnored private var pending: (() -> Void)?
    @ObservationIgnored private let host: AudioHost
    @ObservationIgnored private let slot: RecoverySlot
    @ObservationIgnored private let log = Logger(subsystem: "local.openrb338swift.ipad", category: "song")

    init(host: AudioHost, library: Library) {
        self.host = host
        self.library = library
        slot = RecoverySlot(library: library)
        refresh()
    }

    private var session: SongSession { host.session }

    /// Reads the song's state from the session; changes only what changed.
    func refresh() {
        let m = session.modified
        if m != modified { modified = m }
        let n = session.name
        if n != name { name = n }
        let f = session.path != nil
        if f != hasFile { hasFile = f }
    }

    // MARK: - Replacing the song

    /// Runs `action`, which replaces the song, at once when the song has no unsaved changes;
    /// otherwise asks first.
    func replace(_ action: @escaping () -> Void) {
        // one at a time: a second replace (a song sent while the question is up) does not take
        // the waiting one's place; a sent song is already in the library
        if prompt != nil || pending != nil {
            log.info("replace refused: a prompt is up")
            report?(OpenMessage(
                file: name, reason: "Finish the open question first; the song is in the library."))
            return
        }
        // the panel's last edits count
        host.sync()
        refresh()
        if !modified {
            run(action)
            return
        }
        log.info("question: save changes to \(self.name, privacy: .public)?")
        pending = action
        follow(with: .question)
    }

    /// The question's Save: saves (with Save As… for a song with no file), then replaces.
    func answerSave() {
        log.info("answer: save")
        close()
        save()
    }

    /// The question's Don't Save: the changes and their recovery copy are dropped.
    func answerDontSave() {
        log.info("answer: don't save")
        close()
        slot.drop()
        if let p = pending { run(p) }
    }

    /// Cancel, at the question, the name prompt or the Replace question: nothing is replaced
    /// and the song keeps its changes.
    func cancel() {
        log.info("answer: cancel")
        close()
        pending = nil
    }

    private func run(_ action: () -> Void) {
        pending = nil
        action()
        refresh()
        // a song that was replaced has nothing to recover; a failed open leaves it changed
        if !modified { slot.drop() }
    }

    /// New: the song the app starts with.
    func newSong() {
        replace {
            self.log.info("new song")
            self.host.newSong()
        }
    }

    // MARK: - Save and Save As

    /// Save: to the song's file, or Save As… for a song with none. A failure says why in the
    /// message alert, and the song keeps its changes and nothing is replaced.
    func save() {
        host.sync()
        refresh()
        guard let path = session.path else {
            saveAs()
            return
        }
        write(to: path, as: "save")
    }

    /// Save As…: asks for a name, prefilled with the song's name.
    func saveAs() {
        host.sync()
        refresh()
        nameDraft = hasFile ? (name as NSString).deletingPathExtension : ""
        nameRefused = false
        follow(with: .name)
    }

    /// The name prompt's Save: an empty name asks again; a name in use asks whether to replace
    /// that file; any other is written.
    func confirmName() {
        close()
        guard let target = library.saveTarget(for: nameDraft) else {
            log.info("save as: no name")
            nameRefused = true
            follow(with: .name)
            return
        }
        if target.exists {
            log.info("save as \(target.url.lastPathComponent, privacy: .public): asks to replace")
            follow(with: .replace(target))
        } else {
            write(to: target.url, as: "save as")
        }
    }

    /// Shows `next`, at once when no prompt is up, else once the one going away has gone: an
    /// alert presented while another is being dismissed shows stale or not at all.
    private func follow(with next: Prompt) {
        if prompt != nil { close() }
        let wait = 0.5 - Date().timeIntervalSince(closedAt)
        if wait <= 0 {
            prompt = next
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { self.prompt = next }
        }
    }

    /// Takes the prompt down.
    private func close() {
        prompt = nil
        closedAt = Date()
    }

    /// The Replace question's Replace.
    func confirmReplace() {
        guard case .replace(let target) = prompt else { return }
        log.info("answer: replace")
        close()
        write(to: target.url, as: "save as")
    }

    private func write(to url: URL, as what: String) {
        let ok: Bool
        do {
            try session.save_to(url, host.controller.panel)
            ok = true
        } catch {
            ok = false
            report?(OpenMessage(file: error.file, reason: error.reason))
        }
        log.info("\(what, privacy: .public) \(url.lastPathComponent, privacy: .public): \(ok)")
        if ok && what == "save as" { onSaved?() }
        refresh()
        if ok {
            slot.drop()
            if let p = pending { run(p) }
        } else {
            pending = nil
        }
    }

    // MARK: - The recovery copy

    /// The app went to the background: a song with unsaved changes is copied into the slot,
    /// with the file it belongs to; with none, the slot is emptied.
    func enterBackground() {
        host.sync()
        refresh()
        guard modified else {
            log.info("background with no unsaved changes: no recovery copy")
            slot.drop()
            return
        }
        let start = Date()
        do {
            try slot.prepare()
            try session.write_copy(slot.copy, host.controller.panel)
            do {
                try slot.record(original: session.path)
            } catch {
                // a song from outside the library: restored with no file
                try slot.record(original: nil)
            }
        } catch {
            log.error("recovery copy: \(String(describing: error), privacy: .public)")
            slot.drop()
            return
        }
        let ms = Date().timeIntervalSince(start) * 1000
        log.info("recovery copy of \(self.name, privacy: .public) written in \(ms, format: .fixed(precision: 1)) ms")
    }

    /// At launch, after the start song: the song in the slot, if any, is opened as the changed
    /// song it was, with the message that says so.
    func restore() {
        if slot.isEmpty {
            log.info("no recovery copy at launch")
            return
        }
        guard let r = slot.read() else {
            // a part of a slot (the app ended while writing it): nothing to restore
            log.info("recovery copy incomplete at launch: dropped")
            slot.drop()
            return
        }
        log.info("recovery copy of \(r.original?.lastPathComponent ?? "Untitled", privacy: .public) found at launch")
        let name = r.original?.lastPathComponent ?? "Untitled"
        var missing: OpenMessage?
        do {
            try host.restore(copy: r.copy, original: r.original) { opened in
                let (kit, m) = self.library.kit(named: opened.modName, song: name)
                missing = m
                return kit
            }
        } catch {
            log.info("restore \(name, privacy: .public): \(error.description, privacy: .public)")
            // the copy could not be read: the message says so, and the slot goes
            slot.drop()
            report?(error)
            refresh()
            return
        }
        log.info("restore \(name, privacy: .public): true")
        refresh()
        let more = missing.map { " \($0.reason)" } ?? ""
        report?(OpenMessage(file: name, reason: "Restored unsaved changes to \(name).\(more)"))
    }
}

/// The Song menu in the left desk margin, under Library: New, Save, Save As…, with the song's
/// name as its header and a dot while it has unsaved changes.
struct SongMenu: SwiftUI.View {
    var model: SongModel

    var body: some SwiftUI.View {
        Menu {
            Section(model.name + (model.modified ? " (not saved)" : "")) {
                Button("New", systemImage: "doc.badge.plus") { model.newSong() }
                Button("Save", systemImage: "square.and.arrow.down") { model.save() }
                Button("Save As…", systemImage: "square.and.arrow.down.on.square") {
                    model.saveAs()
                }
            }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "doc.text")
                    .font(.system(size: 22))
                    .overlay(alignment: .topTrailing) {
                        if model.modified {
                            Circle()
                                .fill(.orange)
                                .frame(width: 9, height: 9)
                                .offset(x: 5, y: -3)
                                .accessibilityIdentifier("song-modified")
                        }
                    }
                Text("Song")
                    .font(.system(size: 10))
            }
            .foregroundStyle(.white)
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityIdentifier("song-menu")
        .accessibilityValue(model.modified ? "unsaved changes" : "saved")
    }
}

/// The song's prompts: Save / Don't Save / Cancel, Save As…'s name, Replace; one alert for
/// the three. Attached to the panel and to the library sheet, `active` on the one in front, so
/// a prompt while the sheet is up shows over it.
struct SongPrompts: ViewModifier {
    @Bindable var model: SongModel
    let active: Bool

    func body(content: Content) -> some SwiftUI.View {
        content.alert(
            title,
            isPresented: Binding(
                get: { active && model.prompt != nil },
                // the buttons clear the prompt: Replace reads it after the alert closes
                set: { _ in }
            )
        ) {
            switch model.prompt {
            case .question:
                Button("Save") { model.answerSave() }
                Button("Don't Save", role: .destructive) { model.answerDontSave() }
                Button("Cancel", role: .cancel) { model.cancel() }
            case .name:
                TextField("Song name", text: $model.nameDraft)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) { model.cancel() }
                Button("Save") { model.confirmName() }
            case .replace:
                Button("Replace", role: .destructive) { model.confirmReplace() }
                Button("Cancel", role: .cancel) { model.cancel() }
            case nil:
                Button("OK") {}
            }
        } message: {
            switch model.prompt {
            case .question:
                Text("Your changes are lost if you don't save them.")
            case .name:
                Text(
                    model.nameRefused
                        ? "A song needs a name."
                        : "The song is saved in the library's Songs."
                )
            case .replace:
                Text("A song with that name is already in the library. Replacing it overwrites it.")
            case nil:
                Text("")
            }
        }
    }

    private var title: String {
        switch model.prompt {
        case .question: "Save changes to \(model.name)?"
        case .name: "Save As"
        case .replace(let t): "Replace \(t.url.lastPathComponent)?"
        case nil: ""
        }
    }
}
