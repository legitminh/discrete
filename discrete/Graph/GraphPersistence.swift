import CoreGraphics
import Foundation

/// Exactly one of `path` (a file target) and `builtin` (a builtin's id) is
/// set; `argument` is the builtin's argument, if it takes one.
private struct StoredFunction: Codable {
    var name: String
    var path: String?
    var builtin: String?
    var argument: String?

    init(_ function: DiscreteFunction) {
        name = function.name
        switch function.target {
        case .file(let url): path = url.path
        case .builtin(let id, let argument):
            builtin = id
            self.argument = argument
        }
    }

    var target: FunctionTarget? {
        if let builtin { return .builtin(id: builtin, argument: argument) }
        if let path { return .file(URL(fileURLWithPath: path)) }
        return nil
    }
}

/// `children` holds transitions (key → state id) and `functions` holds
/// functions. v0 graphs stored functions as child states carrying a
/// `scriptPath` instead — `load` still reads those and converts them.
private struct StoredState: Codable {
    let id: String
    var name: String?
    var scriptPath: String?
    var children: [String: String]?
    var functions: [String: StoredFunction]?
}

private struct StoredGraph: Codable {
    var rootID: String
    var states: [String: StoredState]
}

/// Saves/loads the discrete graph as JSON in Application Support so it
/// survives relaunches. Local file only, no sync.
enum GraphPersistence {
    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("discrete", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("graph.json")
    }

    static func save(root: DiscreteState, to fileURL: URL = fileURL) {
        var states: [String: StoredState] = [:]

        func visit(_ state: DiscreteState) {
            guard states[state.id.uuidString] == nil else { return }
            var children: [String: String] = [:]
            var functions: [String: StoredFunction] = [:]
            for (keyCode, action) in state.actions {
                switch action {
                case .transition(let child):
                    children[String(keyCode)] = child.id.uuidString
                    visit(child)
                case .function(let function):
                    functions[String(keyCode)] = StoredFunction(function)
                }
            }
            states[state.id.uuidString] = StoredState(
                id: state.id.uuidString,
                name: state.name,
                children: children,
                functions: functions
            )
        }
        visit(root)

        let graph = StoredGraph(rootID: root.id.uuidString, states: states)
        do {
            let data = try JSONEncoder().encode(graph)
            try data.write(to: fileURL, options: .atomic)
            print("💾 Saved graph (\(states.count) states)")
        } catch {
            print("❌ Failed to save graph: \(error)")
        }
    }

    /// nil means there is no graph to use, and the caller starts (and saves)
    /// a fresh one. A file that exists but can't be read is moved aside first,
    /// so that save never overwrites the only copy of the user's graph.
    static func load(from fileURL: URL = fileURL) -> DiscreteState? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        do {
            let graph = try JSONDecoder().decode(StoredGraph.self, from: Data(contentsOf: fileURL))
            if let root = buildRoot(of: graph) { return root }
            print("❌ The saved graph has no usable root state")
        } catch {
            print("❌ Failed to read the saved graph: \(error)")
        }
        setAside(fileURL)
        return nil
    }

    private static func setAside(_ fileURL: URL) {
        let name = "graph.unreadable-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).json"
        let backup = fileURL.deletingLastPathComponent().appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: fileURL, to: backup)
            print("💾 Kept the unreadable graph at \(backup.path)")
        } catch {
            print("❌ Failed to set the unreadable graph aside: \(error)")
        }
    }

    private static func buildRoot(of graph: StoredGraph) -> DiscreteState? {
        var built: [String: DiscreteState] = [:]

        func build(_ id: String, parent: DiscreteState?) -> DiscreteState? {
            if let existing = built[id] { return existing }
            guard let stored = graph.states[id], let uuid = UUID(uuidString: id) else { return nil }

            let state = DiscreteState(id: uuid, name: stored.name ?? "", parent: parent)
            built[id] = state

            for (keyString, childID) in stored.children ?? [:] {
                guard let keyCode = CGKeyCode(keyString), let child = graph.states[childID] else { continue }
                // v0 format: a "function" was a child state with a script attached.
                if let scriptPath = child.scriptPath {
                    let function = DiscreteFunction(name: child.name ?? "", target: .file(URL(fileURLWithPath: scriptPath)))
                    state.actions[keyCode] = .function(function)
                } else if let childState = build(childID, parent: state) {
                    state.actions[keyCode] = .transition(childState)
                }
            }
            for (keyString, stored) in stored.functions ?? [:] {
                guard let keyCode = CGKeyCode(keyString), let target = stored.target else { continue }
                let function = DiscreteFunction(name: stored.name, target: target)
                state.actions[keyCode] = .function(function)
            }
            return state
        }

        guard let root = build(graph.rootID, parent: nil) else { return nil }
        print("💾 Loaded graph (\(graph.states.count) states)")
        return root
    }
}
