import ReaderDomain
import SwiftUI

/// Shared by the appearance editor and the full person sheet. Every control
/// edits the same dossier, with the same field-level locks used by story events.
@MainActor
struct StoryPersonIdentityFields: View {
    @Binding var dossier: StoryPersonDossier

    var body: some View {
        StoryPersonFields(dossier: $dossier, fields: [.gender, .age, .apparentAge, .identity, .faction, .realm])
    }
}

@MainActor
struct StoryPersonDossierEditor: View {
    @Binding var dossier: StoryPersonDossier
    let appearance: LibraryAppearance

    private static let primaryFields: Set<StoryPersonField> = [
        .gender, .age, .apparentAge, .identity, .faction, .realm,
        .personality, .past, .goal,
        .location, .mood, .injuries, .condition
    ]

    private static let coreTraitFields: [StoryPersonField] = [.personality, .past, .goal]
    private static let coreStatusFields: [StoryPersonField] = [.location, .mood, .injuries, .condition]

    private static let extraSections: [(title: String, fields: [StoryPersonField])] = StoryPersonField.sections.compactMap { section in
        let remaining = section.fields.filter { !primaryFields.contains($0) }
        return remaining.isEmpty ? nil : (section.title, remaining)
    }

    private var filledExtraCount: Int {
        Self.extraSections.flatMap(\.fields).filter { !dossier[$0].isEmpty }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("人物档案")
                .font(.headline)
                .foregroundStyle(appearance.foreground)
            Text("留白的资料会随剧情自动补全并持续更新。点锁可固定设定，锁住空白也会保留。")
                .font(.footnote)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            StoryPersonIdentityFields(dossier: $dossier)
            StoryPersonFields(dossier: $dossier, fields: Self.coreTraitFields)
            StoryPersonFields(dossier: $dossier, fields: Self.coreStatusFields)
            DisclosureGroup(filledExtraCount > 0 ? "更多细项档案（已填 \(filledExtraCount) 项 · 选填）" : "更多细项档案（选填）") {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Self.extraSections.indices, id: \.self) { index in
                        let section = Self.extraSections[index]
                        Text(section.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                            .padding(.top, index == 0 ? 6 : 2)
                        StoryPersonFields(dossier: $dossier, fields: section.fields)
                    }
                }
                .padding(.top, 4)
            }
            .frame(minHeight: 44)
            StoryPersonExtraFields(dossier: $dossier)
            DisclosureGroup("私人笔记") {
                TextField("不参与剧情提示或定妆", text: $dossier.privateNotes, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .padding(.top, 8)
            }
            .frame(minHeight: 44)
        }
        .tint(appearance.accent)
    }
}

@MainActor
private struct StoryPersonFields: View {
    @Binding var dossier: StoryPersonDossier
    let fields: [StoryPersonField]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(fields, id: \.self) { field in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(field.title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        TextField(field.title, text: Binding(
                            get: { dossier[field] },
                            set: { dossier[field] = $0 }
                        ), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("story.people.field." + field.rawValue)
                    }
                    lock(field)
                }
            }
        }
    }

    private func lock(_ field: StoryPersonField) -> some View {
        let locked = dossier.isLocked(field)
        return Button {
            dossier.setLocked(!locked, for: field)
        } label: {
            Image(systemName: locked ? "lock.fill" : "lock.open")
                .foregroundStyle(locked ? Color.accentColor : Color.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel((locked ? "解锁" : "锁定") + field.title)
        .accessibilityIdentifier("story.people.lock." + field.rawValue)
    }
}

@MainActor
private struct StoryPersonExtraFields: View {
    @Binding var dossier: StoryPersonDossier
    @State private var title = ""

    var body: some View {
        DisclosureGroup("自定义设定") {
            VStack(alignment: .leading, spacing: 12) {
                Text("提到相关内容时，公开设定可以参与续写。")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(dossier.customFields.keys.sorted(), id: \.self) { key in
                    Text(key).font(.caption.weight(.medium))
                    HStack {
                        TextField(key, text: Binding(
                            get: { dossier.customFields[key] ?? "" },
                            set: { dossier.customFields[key] = $0 }
                        ), axis: .vertical)
                        Button(role: .destructive) {
                            dossier.customFields.removeValue(forKey: key)
                        } label: {
                            Image(systemName: "minus.circle").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("删除" + key)
                    }
                }
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                HStack {
                    TextField("新设定名称", text: $title, axis: .vertical)
                    Button("添加") {
                        dossier.customFields[name] = ""
                        title = ""
                    }
                    .buttonStyle(.borderless)
                    .disabled(name.isEmpty || dossier.customFields[name] != nil)
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(.top, 8)
        }
        .frame(minHeight: 44)
    }
}
