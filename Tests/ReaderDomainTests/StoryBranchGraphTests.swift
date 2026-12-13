import Foundation
import Testing
@testable import ReaderDomain

struct StoryBranchGraphTests {
    private typealias Graph = StoryBranchGraph

    @Test func branchCatalogKeepsOriginalAcrossBookConnectionAndOrphaning() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let source = try await f.service.startStory(book:nil, roleKind:.original, roleName:"我", premise:"进城", title:"渡口")
        let line = try await f.service.writeStoryMessage("城门开了。",kind:.assistant,session:source,after:nil)
        let book = try await f.install(f.archive()).book
        let preview = try await f.service.previewStoryBookConnection(session:source,turns:[line],book:book,chapter:nil)
        let linked = try await f.service.connectStoryBook(preview,pureTavern:false)
        let first = try #require(try await f.store.storyTurns(sessionID:linked.id).first)
        _ = try await f.service.writeStoryMessage("进城。",kind:.user,session:linked,after:first)
        let empty = try await f.service.forkStory(sessionID:source.id,after:0,expectedCount:1)
        let other = try await f.service.startStory(book:book,roleKind:.original,roleName:"我",premise:"进城")

        let family = try await Graph.load(for:linked,turnCount:2,store:f.store)
        #expect(family.map(\.depth) == [0,1,1])
        #expect(family.first?.id == source.id)
        #expect(family.first?.session.isStandalone == true)
        #expect(family.first(where:{ $0.id == linked.id })?.session.bookID == book.id)
        let counts = Dictionary(uniqueKeysWithValues:family.map { ($0.id,$0.turnCount) })
        #expect(counts == [source.id:1,linked.id:2,empty.id:0])
        #expect(!family.contains { $0.id == other.id })
        let fromEmpty = try await Graph.load(for:empty,turnCount:0,store:f.store)
        #expect(fromEmpty.map(\.id) == family.map(\.id))
        #expect(fromEmpty.first(where:{ $0.id == linked.id })?.turnCount == 2)
        #expect(try await f.store.storyTurns(sessionID:source.id) == [line])

        try await f.store.deleteStorySession(id:source.id)
        let orphaned = try await Graph.load(for:linked,turnCount:2,store:f.store)
        #expect(orphaned.map(\.id) == [linked.id])
        #expect(orphaned.first?.depth == 0 && orphaned.first?.session.parentSessionID == source.id)
        for id in [linked.id,empty.id,other.id] { try await f.store.deleteStorySession(id:id) }
    }

    @Test func iterativeBranchGraphHandlesDeepForksTiesAndCycles() throws {
        let count = 20_000
        let ids = (0..<count).map { _ in UUID() }
        let chain = (0..<count).reversed().map { number in
            Graph.Link(id:ids[number],parent:number == 0 ? nil : ids[number - 1],
                       created:Date(timeIntervalSinceReferenceDate:Double(number)))
        }
        let deep = try Graph.family(in:chain,current:ids[count-1])
        #expect(deep.count == count)
        #expect(deep.enumerated().allSatisfy { depth, row in
            row.depth == depth && chain[row.index].id == ids[depth]
        })

        let root = UUID(), first = UUID(), grandchild = UUID(), later = UUID()
        let ties = [UUID(), UUID()].sorted { $0.uuidString < $1.uuidString }
        func link(_ id: UUID, _ parent: UUID?, _ seconds: Double) -> Graph.Link {
            .init(id:id,parent:parent,created:Date(timeIntervalSinceReferenceDate:seconds))
        }
        // Same order as the catalog. Child order must be oldest first, then
        // ascending UUID at a tie. Visit the entire older subtree before peers.
        let mixed = [link(later,root,4),link(grandchild,first,3),link(ties[0],root,2),
                     link(ties[1],root,2),link(first,root,1),link(root,nil,0)]
        let outline = try Graph.family(in:mixed,current:grandchild)
        #expect(outline.map { mixed[$0.index].id } == [root,first,grandchild,ties[0],ties[1],later])
        #expect(outline.map(\.depth) == [0,1,2,1,1,1])
        #expect(try Graph.family(in:mixed,current:UUID()).isEmpty)

        let cycle = [link(grandchild,first,3),link(first,root,2),link(root,first,1)]
        let fromLeaf = try Graph.family(in:cycle,current:grandchild)
        let fromRoot = try Graph.family(in:cycle,current:root)
        #expect(fromRoot.map(\.index) == fromLeaf.map(\.index))
        #expect(fromLeaf.count == 3 && Set(fromLeaf.map(\.index)) == [0,1,2])
    }
}
