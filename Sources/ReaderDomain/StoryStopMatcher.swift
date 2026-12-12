import Foundation

/// Streaming Aho-Corasick search. The pending suffix is always a prefix of at least
/// one stop. Never display it speculatively, even if split across many SSE events.
struct StoryStopMatcher: Sendable {
    private struct Node: Sendable {
        var next: [Unicode.Scalar: Int] = [:]
        let depth: Int
        var fallback = 0
        var match = 0
    }

    private var nodes = [Node(depth: 0)]
    private var state = 0
    private var pending: [Unicode.Scalar] = []
    private var head = 0
    private(set) var stopped = false

    init(_ stops: [String]) {
        for stop in stops where !stop.isEmpty {
            var index = 0
            for scalar in stop.unicodeScalars {
                if let child = nodes[index].next[scalar] {
                    index = child
                } else {
                    let child = nodes.count
                    let depth = nodes[index].depth + 1
                    nodes[index].next[scalar] = child
                    nodes.append(Node(depth: depth))
                    index = child
                }
            }
            nodes[index].match = nodes[index].depth
        }
        var queue = Array(nodes[0].next.values)
        var cursor = 0
        while cursor < queue.count {
            let parent = queue[cursor]
            cursor += 1
            let edges = nodes[parent].next
            for (scalar, child) in edges {
                let fallback = transition(from: nodes[parent].fallback, consuming: scalar)
                nodes[child].fallback = fallback
                let inherited = nodes[fallback].match
                if nodes[child].match == 0 { nodes[child].match = inherited }
                queue.append(child)
            }
        }
    }

    private func transition(from index: Int, consuming scalar: Unicode.Scalar) -> Int {
        var current = index
        while current != 0 && nodes[current].next[scalar] == nil {
            current = nodes[current].fallback
        }
        return nodes[current].next[scalar] ?? 0
    }

    mutating func append(_ chunk: String) -> String {
        guard !stopped else { return "" }
        guard nodes.count > 1 else { return chunk }
        var visible = ""
        for scalar in chunk.unicodeScalars {
            state = transition(from: state, consuming: scalar)
            pending.append(scalar)
            let match = nodes[state].match
            let retained = match == 0 ? nodes[state].depth : match
            while head < pending.count - retained {
                visible.unicodeScalars.append(pending[head])
                head += 1
            }
            if match != 0 {
                stopped = true
                pending.removeAll()
                head = 0
                break
            }
            if head >= retained {
                pending.removeFirst(head)
                head = 0
            }
        }
        return visible
    }

    mutating func finish() -> String {
        var tail = ""
        for scalar in pending[head...] { tail.unicodeScalars.append(scalar) }
        pending.removeAll()
        head = 0
        state = 0
        return tail
    }
}
