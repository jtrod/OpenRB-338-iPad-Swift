// The iPad app "OpenRB-338 Swift": a SwiftUI shell around
// the panel's view, after the Rust app's `ios/OpenRB338/OpenRB338App.swift`.

import RBLibrary
import SwiftUI

@main
struct OpenRB338SwiftApp: App {
    @State private var host: AudioHost
    /// The library: its folders are made here, at launch.
    @State private var library: LibraryModel
    /// The song's state, its gate and its prompts.
    @State private var song: SongModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let host = AudioHost()
        let library = LibraryModel(host: host)
        let song = SongModel(host: host, library: library.library)
        library.song = song
        song.onSaved = { library.refresh() }
        song.report = { library.report($0) }
        host.onTick = { song.refresh() }
        // after the start song: the changed song iPadOS ended the app with comes back
        song.restore()
        _host = State(initialValue: host)
        _library = State(initialValue: library)
        _song = State(initialValue: song)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(host: host, library: library, song: song)
                // a song or mod sent from another app (AirDrop, "Open in", the Files app) is
                // copied into the library and opened; a song is asked about first
                .onOpenURL { url in library.importAndOpen(url) }
                // the status bar and the home indicator are hidden
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
                .task {
                    #if DEBUG
                    // the library's script actions: `library` shows the sheet,
                    // `open:<name>` opens the library file of that file name, `search:<text>`
                    // types in its search field, `dismiss` closes the sheet and any message,
                    // and `import:<path>` imports a file as the picker does
                    let panelAction = host.scriptAction
                    host.scriptAction = { action in
                        if action == "library" {
                            library.refresh()
                            library.shown = true
                        } else if action.hasPrefix("search:") {
                            library.query = String(action.dropFirst(7))
                        } else if action.hasPrefix("import:") {
                            library.importAndOpen(URL(fileURLWithPath: String(action.dropFirst(7))))
                        } else if action == "dismiss" {
                            library.message = nil
                            library.shown = false
                        } else if action.hasPrefix("open:") {
                            let name = String(action.dropFirst(5))
                            library.refresh()
                            guard let e = (library.songs + library.mods)
                                .first(where: { $0.url.lastPathComponent == name })
                            else { return false }
                            library.open(e.url)
                        } else {
                            return panelAction?(action) ?? false
                        }
                        return true
                    }
                    // the song's script actions: `new`,
                    // `save`, `saveas:<name>` (Save As…, the name typed and Save pressed),
                    // `answer:save`, `answer:dont`, `answer:cancel` (the question; `cancel`
                    // also closes the name prompt and the Replace question), `answer:replace`
                    // (the Replace question), and `background` (the recovery copy written as
                    // when the app goes to the background); `edit` is the panel's (AudioHost)
                    let libraryAction = host.scriptAction
                    host.scriptAction = { action in
                        switch action {
                        case "new": song.newSong()
                        case "save": song.save()
                        case let a where a.hasPrefix("saveas:"):
                            song.saveAs()
                            // the prompt shows, then the name is typed and Save pressed
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                song.nameDraft = String(a.dropFirst(7))
                                song.confirmName()
                            }
                        case "answer:save": song.answerSave()
                        case "answer:dont": song.answerDontSave()
                        case "answer:cancel": song.cancel()
                        case "answer:replace": song.confirmReplace()
                        case "background": song.enterBackground()
                        default: return libraryAction?(action) ?? false
                        }
                        return true
                    }
                    // `-at <seconds> <action>`: simulator checks without a tap (AudioHost)
                    host.runScript(CommandLine.arguments)
                    #endif
                }
        }
        .onChange(of: scenePhase) { _, phase in
            // the recovery copy, when iPadOS may end the app
            if phase == .background { song.enterBackground() }
        }
        .commands {
            // a hardware keyboard's ⌘N, ⌘S and ⌘⇧S
            CommandGroup(replacing: .newItem) {
                Button("New") { song.newSong() }
                    .keyboardShortcut("n")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { song.save() }
                    .keyboardShortcut("s")
                Button("Save As…") { song.saveAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
            }
        }
    }
}
