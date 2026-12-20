// The app's one screen: the panel, whole and fitted to the window, or the "turn to
// landscape" message while the window is taller than wide. The panel stays in place under the
// message (its frames paused), so the song and the panel keep their state. After the Rust
// app's `ios/OpenRB338/ContentView.swift`.

import RBPanel
import SwiftUI

struct ContentView: SwiftUI.View {
    let host: AudioHost
    @Bindable var library: LibraryModel
    var song: SongModel
    @Environment(\.scenePhase) private var phase

    var body: some SwiftUI.View {
        #if DEBUG
        if let (w, h) = debugWindow {
            // the script's window of another shape (`-window W H`): as a Split View or Stage
            // Manager window, which the simulator cannot be made to show from a script
            screen.frame(width: w, height: h).border(.gray)
        } else {
            screen
        }
        #else
        screen
        #endif
    }

    #if DEBUG
    private var debugWindow: (CGFloat, CGFloat)? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "-window"), i + 2 < a.count,
            let w = Double(a[i + 1]), let h = Double(a[i + 2])
        else { return nil }
        return (w, h)
    }
    #endif

    private var screen: some SwiftUI.View {
        GeometryReader { geo in
            let portrait = geo.size.height > geo.size.width
            ZStack {
                PanelView(host: host, paused: portrait || phase != .active)
                if portrait {
                    TurnToLandscape()
                } else {
                    // the library button at the top of the left desk margin, and the Song menu under it
                    VStack(spacing: 16) {
                        LibraryButton(model: library)
                        SongMenu(model: song)
                    }
                        .frame(width: max(44, margin(geo.size)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.top, 12)
                }
            }
        }
        .ignoresSafeArea()
        .sheet(isPresented: $library.shown) {
            // the message over the sheet while it is shown
            LibrarySheet(model: library)
                .modifier(MessageAlert(model: library, active: library.shown))
                .modifier(SongPrompts(model: song, active: library.shown))
        }
        .modifier(MessageAlert(model: library, active: !library.shown))
        .modifier(SongPrompts(model: song, active: !library.shown))
    }

    /// The width left at each side of the fitted panel (`PANEL_W` by `PANEL_H`).
    private func margin(_ size: CGSize) -> CGFloat {
        max(0, (size.width - size.height * CGFloat(PANEL_W) / CGFloat(PANEL_H)) / 2)
    }
}

/// Shown instead of the panel in a portrait window (spec, "A portrait window").
struct TurnToLandscape: SwiftUI.View {
    var body: some SwiftUI.View {
        ZStack {
            Color.black
            VStack(spacing: 16) {
                Image(systemName: "rectangle.landscape.rotate")
                    .font(.system(size: 64))
                Text("Turn the iPad to landscape")
                    .font(.title2)
                Text("The panel is shown only in a landscape window.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding()
        }
        .accessibilityIdentifier("turn-to-landscape")
    }
}
