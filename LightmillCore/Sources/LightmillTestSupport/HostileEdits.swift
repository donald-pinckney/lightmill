import LightmillCore

/// Edits with numbers no slider gives, as a damaged or a made-up sidecar can have them (#142).
/// All of them have to render: as what, doesn't matter.
public enum HostileEdits {
    public static let numbers: [Double] = [.nan, .infinity, -.infinity, Double(Float.greatestFiniteMagnitude), -Double(Float.greatestFiniteMagnitude),
                                           1e10, -1e10, Double(Int32.max), Double(Int32.min), Double(Float.leastNonzeroMagnitude)]

    /// Every tool, with settings that do something.
    public static func tools(lens: LensModule) -> [any Tool] {
        ModuleRegistry.tools.map { type in
            if type == LensModule.self { return lens }
            if type == RotatePerspectiveModule.self { return TestGraphs.turned }
            if type == FlipModule.self { return FlipModule(orientation: 5) }
            let start = type.init().settings
            var settings = start
            settings.values = changed(start.values) { $1 == 0 ? 0.25 : $1 }
            return try! type.init(settings: settings)
        }
    }

    /// All the tools on, and each number of each one's settings in turn as each of `numbers`.
    public static func each(of tools: [any Tool]) -> [(name: String, graph: EditGraph)] {
        let graph = TestGraphs.graph(tools)
        return tools.flatMap { tool -> [(name: String, graph: EditGraph)] in
            let node = NodeID(type(of: tool).tool), values = graph.nodes[node]!.settings.values
            var names: [String] = []
            _ = changed(values) { names.append($0); return $1 }
            return names.sorted().flatMap { name in
                numbers.map { number in
                    var graph = graph
                    graph.nodes[node]!.settings.values = changed(values) { $0 == name ? number : $1 }
                    return ("\(node).\(name) = \(number)", graph)
                }
            }
        }
    }

    /// One of the tools' numbers in ten is any at all.
    public static func random(of tools: [any Tool], _ random: inout SeededRandom) -> EditGraph {
        var graph = TestGraphs.graph(tools)
        for id in graph.nodes.keys.sorted() {
            graph.nodes[id]!.settings.values = changed(graph.nodes[id]!.settings.values) { _, now in
                switch Int.random(in: 0..<20, using: &random) {
                case 0: numbers.randomElement(using: &random)!
                case 1: Double(random.float())
                default: now
                }
            }
        }
        return graph
    }

    /// Settings with other numbers, in the order of their names.
    private static func changed(_ values: [String: SettingValue], in part: String = "", _ number: (String, Double) -> Double) -> [String: SettingValue] {
        var values = values
        for (name, value) in values.sorted(by: { $0.key < $1.key }) {
            switch value {
            case .number(let now): values[name] = .number(number(part + name, now))
            case .object(let object): values[name] = .object(changed(object, in: part + name + ".", number))
            default: break
            }
        }
        return values
    }
}
