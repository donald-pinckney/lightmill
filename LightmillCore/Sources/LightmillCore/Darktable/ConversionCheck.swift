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
        return problems
    }
}
