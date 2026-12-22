import Foundation

/// Branches are related through recorded parent IDs, including after a branch
/// is connected to a book. A missing parent ends the surviving line there.
public enum StoryBranchGraph {
    /// Avoid embedding a full session and its character profiles in every
    /// SwiftUI row. The selected session is already available for switching.
    public final class Node: Identifiable, Sendable {
        public let session: StorySession
        public let depth: Int
        public let turnCount: Int
        public var id: UUID { session.id }

        public init(session: StorySession, depth: Int, turnCount: Int) {
            self.session = session
            self.depth = depth
            self.turnCount = turnCount
        }
    }

    struct Link: Sendable {
        let id: UUID
        let parent: UUID?
        let created: Date
    }

    struct Position: Sendable {
        let index: Int
        let depth: Int
    }

    /// The generic executor does the graph work. Only the two catalog reads
    /// enter the store actor. No turn text, variables or alternatives are read.
    public static func load(for current: StorySession, turnCount: Int, store: LibraryStore) async throws -> [Node] {
        try Task.checkCancellation()
        let sessions = try await store.storySessions()
        try Task.checkCancellation()
        let links = sessions.map { Link(id:$0.id, parent:$0.parentSessionID, created:$0.createdAt) }
        let order = try family(in:links, current:current.id, fallbackParent:current.parentSessionID)
        guard !order.isEmpty else { return [Node(session:current, depth:0, turnCount:turnCount)] }
        let latest = try await store.storyLatestSequences()
        try Task.checkCancellation()
        return try order.map { position in
            try Task.checkCancellation()
            let session = sessions[position.index]
            let count = session.id == current.id ? turnCount : (latest[session.id] ?? 0)
            return Node(session:session, depth:position.depth, turnCount:count)
        }
    }

    /// StoryRows.list orders by creation time descending, UUID ascending.
    /// A LIFO traversal reverses sibling order, so reverse just the equal-time
    /// groups as we index them. Each row and edge is visited a constant number
    /// of times, including long chains of forks from the preceding branch.
    static func family(in links: [Link], current: UUID, fallbackParent: UUID? = nil) throws -> [Position] {
        var byID = [UUID:Int]()
        var children = [UUID:[Int]]()
        var start = 0
        while start < links.count {
            try Task.checkCancellation()
            var end = start + 1
            while end < links.count, links[end].created == links[start].created { end += 1 }
            for index in (start..<end).reversed() {
                let link = links[index]
                byID[link.id] = index
                if let parent = link.parent { children[parent, default:[]].append(index) }
            }
            start = end
        }
        guard var root = byID[current] ?? fallbackParent.flatMap({ byID[$0] }) else { return [] }
        var path = [Int](), ancestors = [Int:Int]()
        while let parent = links[root].parent.flatMap({ byID[$0] }) {
            try Task.checkCancellation()
            if let cycle = ancestors[root] {
                // No natural root. Start at the same member regardless of
                // which member opened the graph, then emit each branch once.
                root = path[cycle...].min() ?? root
                break
            }
            ancestors[root] = path.count
            path.append(root)
            root = parent
        }

        var order = [Position](), visited = Set<Int>()
        var stack = [Position(index:root, depth:0)]
        while let position = stack.popLast() {
            try Task.checkCancellation()
            guard visited.insert(position.index).inserted else { continue }
            order.append(position)
            if let siblings = children[links[position.index].id] {
                for child in siblings {
                    stack.append(Position(index:child, depth:position.depth + 1))
                }
            }
        }
        return order
    }
}
