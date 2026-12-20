// The library of songs and mods: ported from the Rust
// app's `ios/OpenRB338/LibraryView.swift` (`LibraryModel`, `LibraryButton`, `LibrarySheet`,
// `EntryList`, `EmptyLibrary`) onto `RBLibrary`'s openers and the panel's link, in place of the
// Rust app's `orb_app_*` calls. A message (`OpenMessage`) shows as an alert with the file's name
// as its title.

import Observation
import RBLibrary
import SwiftUI
import UniformTypeIdentifiers
import os

extension UTType {
    /// The document types `Info.plist` exports.
    static let rebirthSong = UTType(exportedAs: "local.openrb338swift.song")
    static let rebirthMod = UTType(exportedAs: "local.openrb338swift.mod")
}

/// The library: the folders in Documents, what they hold, and opening a file
/// into the panel through the link. Main thread only.
@Observable
final class LibraryModel {
    let library: Library
    private(set) var songs: [LibraryEntry] = []
    private(set) var mods: [LibraryEntry] = []
    /// What is typed in the sheet's search field; it filters the tab on show and is kept
    /// while the app runs, so the sheet reopens on the same results.
    var query = ""
    /// Whether the library sheet is shown.
    var shown = false
    /// The message shown as an alert, over the sheet or the panel.
    var message: OpenMessage?

    /// The gate a song passes before it replaces the open one; set once the song model is made.
    @ObservationIgnored var song: SongModel?
    @ObservationIgnored private let host: AudioHost
    @ObservationIgnored private let log = Logger(subsystem: "local.openrb338swift.ipad", category: "library")

    init(host: AudioHost) {
        self.host = host
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        library = Library(root: docs)
        do {
            try library.prepare()
        } catch {
            log.error("prepare: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Reads the two folders again (each time the sheet opens: the Files app may have changed
    /// them).
    func refresh() {
        songs = library.entries(.song)
        mods = library.entries(.mod)
    }

    /// Opens a file of the library: a song with its mod, or a mod as the kit of the open song. A failure leaves the song and the kit as they were and shows why. A song
    /// replaces the open one only through the song's gate, which asks first when it has unsaved
    /// changes; a mod changes the kit, not the song, and is not asked about.
    func open(_ url: URL) {
        let start = Date()
        defer {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            log.info("opened \(url.lastPathComponent, privacy: .public) in \(ms) ms")
        }
        switch FileKind(url: url) {
        case .song:
            log.info("open song \(url.lastPathComponent, privacy: .public)")
            if let song, shown {
                // the question is asked once the sheet has gone: an alert presented while the
                // sheet is closing is dropped (seen on the simulator)
                shown = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    song.replace { self.openSong(url) }
                }
            } else if let song {
                song.replace { self.openSong(url) }
            } else {
                openSong(url)
            }
        case .mod:
            log.info("open mod \(url.lastPathComponent, privacy: .public)")
            do {
                let kit = try library.openMod(url: url)
                host.setMod(kit)
            } catch {
                report(error)
            }
        case nil:
            report(OpenMessage(file: url.lastPathComponent,
                               reason: ImportError.unsupported(url.lastPathComponent).description))
        }
        shown = false
    }

    private func openSong(_ url: URL) {
        let opened: OpenedSong
        do {
            opened = try RBLibrary.openSong(url: url)
        } catch {
            return report(error)
        }
        // a 1.x song gets the built-in kit: the original looks no mod up for it (12.1)
        let (kit, missing) = opened.isRb1x
            ? (Kit.builtin(), nil)
            : library.kit(named: opened.modName, song: url.lastPathComponent)
        do {
            try host.open(opened, url, kit)
        } catch {
            return report(OpenMessage(
                file: url.lastPathComponent,
                reason: "The song is too long for the player (\(error)); the open song stays."))
        }
        if let missing { report(missing) }
    }

    /// Copies a file from elsewhere (the picker, another app) into the library and opens the
    /// copy; a song is copied first and asked about before it opens.
    func importAndOpen(_ url: URL) {
        do {
            let copy = try library.importFile(at: url)
            log.info("import \(url.lastPathComponent, privacy: .public) as \(copy.lastPathComponent, privacy: .public)")
            refresh()
            open(copy)
        } catch {
            log.error("import \(url.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
            shown = false
            report(OpenMessage(
                file: url.lastPathComponent,
                reason: "It could not be added to the library: \(error.localizedDescription)"))
        }
    }

    func report(_ m: OpenMessage) {
        log.info("message: \(m.description, privacy: .public)")
        message = m
    }
}

/// The button that opens the library, at the top of the left desk margin.
struct LibraryButton: View {
    var model: LibraryModel

    var body: some View {
        Button {
            model.refresh()
            model.shown = true
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 22))
                Text("Library")
                    .font(.system(size: 10))
            }
            .foregroundStyle(.white)
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityIdentifier("library-button")
    }
}

/// The message alert: the file's name as the title, the reason as the text.
/// `active` puts it on the view in front: the sheet while it is shown, else the panel.
struct MessageAlert: ViewModifier {
    @Bindable var model: LibraryModel
    let active: Bool

    func body(content: Content) -> some View {
        content.alert(
            model.message?.file ?? "",
            isPresented: Binding(
                get: { active && model.message != nil }, set: { if !$0 { model.message = nil } }),
            presenting: model.message
        ) { _ in
            Button("OK") { model.message = nil }
        } message: { m in
            Text(m.reason)
        }
    }
}

/// The library sheet: the songs or the mods, a tap opens one; Import… brings a file from
/// anywhere the system's picker reaches.
struct LibrarySheet: View {
    @Bindable var model: LibraryModel
    @State private var tab = FileKind.song
    @State private var picking = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Kind", selection: $tab) {
                    Text("Songs").tag(FileKind.song)
                    Text("Mods").tag(FileKind.mod)
                }
                .pickerStyle(.segmented)
                .padding()
                let entries = tab == .song ? model.songs : model.mods
                let shown = entries.filter { $0.matches(model.query) }
                if entries.isEmpty {
                    EmptyLibrary(kind: tab)
                } else if shown.isEmpty {
                    ContentUnavailableView.search(text: model.query)
                } else {
                    EntryList(entries: shown) { model.open($0.url) }
                }
            }
            .searchable(
                text: $model.query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: tab == .song ? "Search songs" : "Search mods"
            )
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { model.shown = false }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Import…") { picking = true }
                        .accessibilityIdentifier("library-import")
                }
            }
            .fileImporter(
                isPresented: $picking, allowedContentTypes: [.rebirthSong, .rebirthMod]
            ) { result in
                if case .success(let url) = result { model.importAndOpen(url) }
            }
        }
    }
}

/// The entries in sections: the top of the folder first, then each subfolder.
struct EntryList: View {
    let entries: [LibraryEntry]
    let open: (LibraryEntry) -> Void

    var body: some View {
        let sections = Dictionary(grouping: entries, by: \.section)
        let order = entries.map(\.section).reduce(into: [String?]()) { seen, s in
            if !seen.contains(s) { seen.append(s) }
        }
        List {
            ForEach(order, id: \.self) { section in
                Section(section ?? "") {
                    ForEach(sections[section] ?? []) { e in
                        Button(e.name) { open(e) }
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("library-list")
    }
}

/// What an empty Songs or Mods list says, and how to fill it.
struct EmptyLibrary: View {
    let kind: FileKind

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: kind == .song ? "music.note" : "square.stack.3d.up")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(kind == .song ? "No songs yet" : "No mods yet")
                .font(.title3)
            Text(
                kind == .song
                    ? "Tap Import… to add a song (.rbs), or copy songs into OpenRB-338 Swift › Songs in the Files app or with Finder."
                    : "Tap Import… to add a mod (.rbm), or copy mods into OpenRB-338 Swift › Mods in the Files app or with Finder. A mod that is not recrypted (orb mod recrypt on the Mac) needs RB20FUL.DAT in the OpenRB-338 Swift folder."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("library-empty")
    }
}
