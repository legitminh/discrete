import Foundation

/// The installed apps state.search offers: every .app in the standard
/// application folders and their direct sub-folders (e.g. Utilities).
enum AppCatalog {
    private static var folders: [URL] {
        [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        ]
    }

    static func apps() -> [URL] {
        var apps: [URL] = []
        for folder in folders {
            for entry in contents(of: folder) {
                if entry.pathExtension == "app" {
                    apps.append(entry)
                } else if isDirectory(entry) {
                    apps += contents(of: entry).filter { $0.pathExtension == "app" }
                }
            }
        }
        return apps
    }

    /// The name without a trailing ".app". Other dots belong to the name
    /// (zoom.us, "Example 2.5"), so deletingPathExtension can't be used on a
    /// name that may already have lost its extension.
    static func baseName(_ name: String) -> String {
        name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    private static func contents(of folder: URL) -> [URL] {
        // Safari's entry is a system link with the hidden flag set, so
        // .skipsHiddenFiles would leave it out. Skip only dot-names.
        ((try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []).filter { !$0.lastPathComponent.hasPrefix(".") }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }
}
