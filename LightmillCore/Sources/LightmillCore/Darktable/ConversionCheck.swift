import Foundation

/// Checks one darktable edit's conversion to a graph and back: for the tests, and for
/// `lightmill-cli survey` on a whole library.
public enum ConversionCheck {
    /// What differs, by module; empty if nothing does. Says nothing about the photo.
    public static func problems(_ history: EditHistory, isRaw: Bool) -> [String] {
        var problems: [String] = []
        let graph: EditGraph
        do {
            let made = EditGraph(darktable: history, isRaw: isRaw), json = try made.json()
            graph = try JSONDecoder().decode(EditGraph.self, from: json)
            if graph != made { problems.append("the stored graph differs") }
            if try graph.json() != json { problems.append("the stored graph's bytes differ") }
        } catch { return ["the graph can't be stored: \(error)"] }

        let (back, leftOut) = graph.forDarktable()
        let before = Dictionary(uniqueKeysWithValues: history.resolved.map { ($0.instance, $0) })
        let after = Dictionary(grouping: back.items, by: \.instance)
        for instance in Set(before.keys).union(after.keys).sorted(by: { "\($0)" < "\($1)" }) where after[instance] != before[instance].map({ [$0] }) {
            problems.append("\(instance) \(after[instance] == nil ? "is lost" : before[instance] == nil ? "is new" : "comes back different")")
        }
        if back.pipe != history.pipe { problems.append("the pipe differs") }
        if back.order != history.order { problems.append("the module order differs") }
        problems += leftOut.map { "left out: \($0)" }

        // Until the graph is what's rendered, today's plan is what it has to match.
        let plan = Pipeline.plan(history, sceneReferred: isRaw)
        if graph.notes != plan.notes { problems.append("the notes differ") }
        let steps = steps(of: graph), expected = plan.steps.flatMap(unchained)
        if steps.map(\.instance) != expected.map(\.instance) {
            problems.append("runs \(steps.map(\.instance)), not \(expected.map(\.instance))")
        } else {
            for (step, want) in zip(steps, expected) {
                let same = type(of: step.module) == type(of: want.module) && (step.module as? any Tool)?.settings == (want.module as? any Tool)?.settings
                if !same { problems.append("\(step.instance) has other settings") }
                if step.opacity != want.opacity { problems.append("\(step.instance) has another opacity") }
            }
        }
        return problems
    }

    /// What a graph renders, from its own settings alone.
    static func steps(of graph: EditGraph) -> [PipelineStep] {
        let path = graph.path(), instances = graph.darktableInstances(path)
        return path.compactMap { id in
            guard let node = graph.nodes[id], node.isOn,
                  let module = try? ModuleRegistry.type(for: node.tool)?.init(settings: node.settings) else { return nil }
            let instance = id == .blueMapping ? ModuleInstanceID(operation: "colorin")
                : node.imported?.converted != nil ? node.imported?.item?.instance ?? instances[id]! : instances[id]!
            return PipelineStep(instance: instance, module: module, opacity: node.opacity < 1 ? node.opacity : nil)
        }
    }

    /// Each warp of a chain on its own.
    private static func unchained(_ step: PipelineStep) -> [PipelineStep] {
        guard let chain = step.module as? WarpChain else { return [step] }
        return chain.parts.map { part in
            switch part.warp {
            case .rotatePerspective(let module): return PipelineStep(instance: part.instance, module: module, opacity: nil)
            case .lens(let module, _): return PipelineStep(instance: part.instance, module: module, opacity: nil)
            }
        }
    }
}
