// The art fixtures the tests read: the app's asset catalog, found from this file.

import Foundation
import RBPanel

enum Fixtures {
    /// The repo's root.
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The catalog's folder of panel parts.
    static let panelFolder = root.appendingPathComponent("App/OpenRB338Swift/Assets.xcassets/Panel")

    /// The names of the catalog's imagesets.
    static func catalogNames() -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: panelFolder.path)) ?? []
        return items.filter { $0.hasSuffix(".imageset") }
            .map { String($0.dropLast(".imageset".count)) }.sorted()
    }

    /// The SVG file of the part `name`.
    static func svgURL(_ name: String) -> URL {
        panelFolder.appendingPathComponent("\(name).imageset/\(name).svg")
    }

    /// Every SVG fixture: (name, text).
    static func svgs() -> [(String, String)] {
        catalogNames().map { ($0, try! String(contentsOf: svgURL($0), encoding: .utf8)) }
    }
}
