import Foundation
import ReaderDomain
import SwiftUI

@MainActor
struct StoryCastRelationshipEditor: View {
    @Binding var cast: StoryCast
    let sessionID: UUID?
    @State private var source: UUID?
    @State private var target: StoryCastRelationship.Target?
    @State private var note = ""
    @State private var editing: UUID?
    @State private var issue = false
    @State private var chapters: [StoryCanonEventAnchor]?

    var body: some View {
        Form {
            Section {
                Picker("从哪位角色出发", selection: $source) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(Array(cast.members.enumerated()), id: \.element.id) { i, actor in
                        Text("\(i + 1) · \(actor.card.promptName)").tag(Optional(actor.id))
                    }
                }
                Picker("关系对象", selection: $target) {
                    Text("请选择").tag(StoryCastRelationship.Target?.none)
                    ForEach(Array(cast.personas.enumerated()), id: \.element.id) { i, player in
                        Text("身份 \(i + 1) · \(player.name)").tag(Optional(StoryCastRelationship.Target.persona(player.id)))
                    }
                    ForEach(Array(cast.members.enumerated()), id: \.element.id) { i, actor in
                        if actor.id != source {
                            Text("角色 \(i + 1) · \(actor.card.promptName)").tag(Optional(StoryCastRelationship.Target.member(actor.id)))
                        }
                    }
                }
                TextField("关系说明，例如幼时的同窗", text: $note, axis: .vertical)
                if issue { Text("请重新选择人物并填写关系说明。").foregroundStyle(.red) }
                Button(editing == nil ? "登记关系" : "更新关系", action: save)
                    .disabled(source == nil || target == nil || note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("story.cast.relationship.save")
                if editing != nil { Button("取消编辑", action: reset) }
            } header: {
                Text("人物关系")
            } footer: {
                Text("按人物标识记录方向。选择玩家时仅绑定这一套身份。登记后返回上一页，保存人物表单或创建故事才生效。只在本局资料和角色卡关联里展示，不自动发送给模型。")
            }
            Section {
                if cast.relationships?.isEmpty != false {
                    Text("还没有登记关系。").foregroundStyle(.secondary)
                }
                ForEach(cast.relationships ?? []) { link in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: byline(link)).font(.headline)
                        Text(verbatim: link.note)
                        HStack {
                            Button("编辑") {
                                source = link.source
                                target = link.target
                                editing = link.id
                                note = link.note
                                issue = false
                            }
                            Spacer()
                            Button("移除", role: .destructive) {
                                cast.removeRelationship(link.id)
                                if editing == link.id { reset() }
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("本局已登记")
            } footer: {
                Text("改名、切换讲者或暂时离场会保留关系。从本局移除人物或玩家身份时，对应的关系也会移除。")
            }
            if let sessionID { chapterSection(sessionID) }
        }
        .navigationTitle(sessionID == nil ? "本局人物关系" : "人物关系与章节")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if source == nil { reset() } }
        .onChange(of: source) { next in
            if let next, target == .member(next) { target = nil }
        }
    }

    @ViewBuilder private func chapterSection(_ sessionID: UUID) -> some View {
        let name = source.flatMap { cast.relationshipName(.member($0)) } ?? "未选角色"
        Section {
            Button(chapters == nil ? "查看本局时间线章节" : "刷新时间线章节") {
                let events = StoryDivergenceStore.load(sessionID: sessionID).pendingCanonEvents
                chapters = events.compactMap { event in
                    let title = event.chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty else { return nil }
                    return StoryCanonEventAnchor(id: event.id, chapterTitle: title, summary: "")
                }
            }
            .accessibilityIdentifier("story.cast.chapters")
            if let chapters {
                if chapters.isEmpty {
                    Text("未找到可用的时间线标题。可先在剧场时间线中登记章节。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(Array(chapters.enumerated()), id: \.element.id) { index, event in
                    Button {
                        guard let source else { return }
                        do { try cast.bindChapter(event, to: source) }
                        catch { issue = true }
                    } label: {
                        Label("登记 \(index + 1) · \(event.chapterTitle)", systemImage: "bookmark")
                    }
                    .disabled(source == nil)
                }
            }
            ForEach(cast.chapterBindings ?? []) { item in
                HStack {
                    Text(verbatim: (cast.relationshipName(.member(item.memberID)) ?? "未命名") + " · " + item.chapterTitle)
                    Spacer()
                    Button("移除", role: .destructive) { cast.removeChapterBinding(item.id) }
                        .buttonStyle(.borderless)
                }
            }
        } header: {
            Text("登记时间线章节 · \(name)")
        } footer: {
            Text("使用上方选定的角色。保存时仅记录当时的章节标题和标识。时间线改名或移除后，原记录仍保留。再次登记同一项可更新标题。不会查询原书，也不证明人物在原著出场。")
        }
    }

    private func byline(_ link: StoryCastRelationship) -> String {
        let who = cast.relationshipName(.member(link.source)) ?? "未命名"
        let other = cast.relationshipName(link.target) ?? "未命名"
        let prefix: String
        switch link.target {
        case .member: prefix = ""
        case .persona: prefix = "玩家身份 · "
        }
        return who + " → " + prefix + other
    }

    private func save() {
        guard let source, let target else { return }
        do {
            try cast.saveRelationship(.init(id: editing ?? UUID(), source: source, target: target, note: note))
            reset()
        } catch { issue = true }
    }

    private func reset() {
        source = cast.speaker?.id ?? cast.members.first?.id
        target = .persona(cast.personaID)
        note = ""
        editing = nil
        issue = false
    }
}
