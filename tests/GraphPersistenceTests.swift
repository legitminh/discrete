import Foundation
import CoreGraphics
@testable import discrete

/// Link against the Debug module (see function-update-manual.txt). Every file
/// lives in a temporary folder: the user's graph is never read or written.
@main struct GraphPersistenceTests {
    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) rethrows {
        guard try condition() else { fatalError(message) }
    }

    static func main() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("discrete-graph-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let graph = folder.appendingPathComponent("graph.json")
        func contents() throws -> [URL] {
            try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        }

        expect(GraphPersistence.load(from: graph) == nil, "A missing graph starts fresh")
        try expect(contents().isEmpty, "A missing graph leaves nothing to set aside")

        let root = DiscreteState(name: "home")
        let child = DiscreteState(name: "", parent: root)
        root.actions[8] = .transition(child)
        child.actions[11] = .function(DiscreteFunction(name: "site", target: .builtin(id: "open-website", argument: "example.com")))
        GraphPersistence.save(root: root, to: graph)
        let loaded = GraphPersistence.load(from: graph)
        guard case .transition(let loadedChild)? = loaded?.actions[8],
              case .function(let function)? = loadedChild.actions[11],
              case .builtin(let id, let argument) = function.target else { fatalError("The graph must survive a round trip") }
        expect(loaded?.name == "home" && loadedChild.name.isEmpty && loadedChild.parent === loaded, "Names and parents must survive")
        expect(function.name == "site" && id == "open-website" && argument == "example.com", "Functions must survive")
        try expect(contents().count == 1, "A readable graph is never set aside")

        let missingRoot = Data(#"{"rootID":"\#(UUID().uuidString)","states":{}}"#.utf8)
        for damaged in [try Data(contentsOf: graph).dropLast(20), missingRoot, Data()] {
            for file in try contents() { try files.removeItem(at: file) }
            try Data(damaged).write(to: graph)
            expect(GraphPersistence.load(from: graph) == nil, "A damaged graph can't be used")
            GraphPersistence.save(root: DiscreteState(name: "root"), to: graph)
            let backups = try contents().filter { $0.lastPathComponent != "graph.json" }
            expect(backups.count == 1, "The damaged file must be kept")
            try expect(Data(contentsOf: backups[0]) == Data(damaged), "The kept file must be unchanged by the fresh save")
        }
        print("Graph persistence: round trip and damaged-file checks passed")
    }
}
