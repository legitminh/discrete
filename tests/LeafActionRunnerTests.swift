import Foundation
@testable import discrete

/// Link against the Debug module (see function-update-manual.txt). Only
/// classifies temporary files; nothing is run or opened.
@main struct LeafActionRunnerTests {
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }

    static func main() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("discrete-actions-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }

        let script = folder.appendingPathComponent("run me.sh")
        try Data("#!/bin/sh\n".utf8).write(to: script)
        expect(!LeafActionRunner.isScript(script), "A file without execute permission is opened")
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        expect(LeafActionRunner.isScript(script), "An executable file is run")

        let package = folder.appendingPathComponent("notes.rtfd")
        try files.createDirectory(at: package, withIntermediateDirectories: true)
        expect(files.isExecutableFile(atPath: package.path), "Fixture: directories carry the execute permission")
        expect(!LeafActionRunner.isScript(package), "A document package is opened, not run")

        let link = folder.appendingPathComponent("link")
        try files.createSymbolicLink(at: link, withDestinationURL: script)
        expect(LeafActionRunner.isScript(link), "A link to a script is run")
        expect(!LeafActionRunner.isScript(folder.appendingPathComponent("gone.sh")), "A missing file isn't a script")
        print("Leaf actions: script and document package checks passed")
    }
}
