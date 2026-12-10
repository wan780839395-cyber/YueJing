import Foundation
import ReaderDomain
import SwiftUI

// MARK: - Batch 8 Character Creation Subviews (Split for Fast Swift 6 Type-Checking)

@MainActor
struct StoryBuildLedgerPillBar: View {
    let ledger: StoryCharacterBuildLedger
    let appearance: LibraryAppearance
    @State private var isPresentingReceipt = false

    private var goldAccent: Color {
        appearance.isDarkSurface
            ? Color(red: 0.87, green: 0.72, blue: 0.42)
            : Color(red: 0.62, green: 0.44, blue: 0.16)
    }

    var body: some View {
        Button {
            StoryHaptics.selection()
            isPresentingReceipt = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "ticket")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(goldAccent)
                    .accessibilityHidden(true)
                Text(ledger.difficulty.title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(appearance.foreground)
                Text("·")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                if let rem = ledger.remainingPoints {
                    Text("剩余 \(rem) 点")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(rem < 0 ? appearance.sealAccent : goldAccent)
                } else {
                    Text("∞ 无限")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(goldAccent)
                }
                Spacer(minLength: 4)
                Text("明细")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary.opacity(0.65))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.surface, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(goldAccent.opacity(0.55), lineWidth: 0.9)
                    .allowsHitTesting(false)
            }
            .shadow(color: appearance.cardShadow.opacity(0.5), radius: 6, x: 0, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("story.setup.ledgerPill")
        .sheet(isPresented: $isPresentingReceipt) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        receiptRow("当前难度", ledger.difficulty.title)
                        receiptRow("初始预算", ledger.baseBudget.map { "\($0) 点" } ?? "∞ 无限")
                        receiptRow("六维属性消耗", "-\(ledger.attributeSpent) 点")
                        receiptRow("自选特质消耗", "-\(ledger.pickedTraitSpent) 点")
                        receiptRow("自选随身物消耗", "-\(ledger.pickedKeepsakeSpent) 点")
                        receiptRow("盲盒 Roll 门票（不退）", "-\(ledger.rollTicketsSpent) 点")
                        if ledger.negativeBonus > 0 {
                            receiptRow("负向短板返还", "+\(ledger.negativeBonus) 点")
                        }
                        if ledger.misfortuneCompensation > 0 {
                            receiptRow("盲盒短板厄运补偿", "+\(ledger.misfortuneCompensation) 点")
                        }
                        Divider().overlay(appearance.edge.opacity(0.6))
                        receiptRow(
                            "当前结余",
                            ledger.remainingPoints.map { "\($0) 点" } ?? "∞ 无限",
                            highlighted: true
                        )
                    }
                    .padding(16)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, LibraryAppearance.horizontalInset)
                    .padding(.top, 14)
                }
                .background(appearance.page.ignoresSafeArea())
                .navigationTitle("点数账本明细")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("完成") { isPresentingReceipt = false }
                            .foregroundStyle(appearance.accent)
                    }
                }
            }
        }
    }

    private func receiptRow(_ title: String, _ value: String, highlighted: Bool = false) -> some View {
        HStack {
            Text(title)
                .font(highlighted ? .subheadline.weight(.semibold) : .caption)
                .foregroundStyle(highlighted ? appearance.foreground : appearance.secondary)
            Spacer()
            Text(value)
                .font(highlighted ? .subheadline.weight(.bold).monospacedDigit() : .caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(highlighted ? goldAccent : appearance.foreground)
        }
    }
}

// MARK: - World Deconstruction Intel Card

@MainActor
struct StoryWorldIntelCard: View {
    let result: StoryWorldDeconstructionResult?
    let isLoading: Bool
    let errorMessage: String?
    let appearance: LibraryAppearance
    let onDeconstruct: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "globe.asia.australia")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .accessibilityHidden(true)
                Text("三层立体拆书 · 世界情报卡")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer(minLength: 4)
                Button(action: onDeconstruct) {
                    HStack(spacing: 4) {
                        if isLoading {
                            ProgressView().controlSize(.mini).tint(appearance.accent)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.caption2.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        Text(isLoading ? "拆书中…" : (result == nil ? "开始拆书" : "重新拆书"))
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(appearance.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
                .accessibilityIdentifier("story.setup.deconstructBook")
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(appearance.sealAccent)
            }

            if let result {
                VStack(alignment: .leading, spacing: 6) {
                    Text(result.worldSummary)
                        .font(.caption)
                        .foregroundStyle(appearance.foreground.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                    if !result.powerSystem.isEmpty {
                        Text("体系：\(result.powerSystem)")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else if !isLoading {
                Text("点击「开始拆书」读取前 28 章目录、开篇与设定词碎片，自动生成适配本书的种族、出身、年龄、原著角色与奇物推荐。")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Traits Panel (74 Tiered Traits + 2-Point Blind Box Roll)

@MainActor
struct StoryCharacterTraitsBuildPanel: View {
    let difficulty: StoryCharacterDifficulty
    let ledger: StoryCharacterBuildLedger
    @Binding var pickedTraits: [StoryCharacterTrait]
    @Binding var rolledTraits: [StoryCharacterTrait]
    @Binding var rollTicketsSpent: Int
    @Binding var misfortuneCompensation: Int
    let appearance: LibraryAppearance

    @State private var selectedTier: StoryTraitTier? = nil
    @State private var searchText: String = ""
    @State private var activeOffer: StoryBuildRollEngine.TraitRollOffer? = nil
    @State private var noticeMessage: String? = nil

    private var goldAccent: Color {
        appearance.isDarkSurface
            ? Color(red: 0.87, green: 0.72, blue: 0.42)
            : Color(red: 0.62, green: 0.44, blue: 0.16)
    }

    private var ownedIDs: Set<String> {
        Set((pickedTraits + rolledTraits).map(\.id))
    }

    private var negativeCount: Int {
        (pickedTraits + rolledTraits).filter { $0.tier == .flaw }.count
    }

    private var filteredCatalog: [StoryCharacterTrait] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return StoryCharacterTraitCatalog.all.filter { trait in
            if let selectedTier, trait.tier != selectedTier { return false }
            if !query.isEmpty {
                return trait.name.localizedCaseInsensitiveContains(query)
                    || trait.summary.localizedCaseInsensitiveContains(query)
                    || trait.category.localizedCaseInsensitiveContains(query)
            }
            return true
        }
    }

    private func tierColor(_ tier: StoryTraitTier) -> Color {
        switch tier {
        case .flaw: return Color(red: 0.86, green: 0.34, blue: 0.34)
        case .common: return appearance.secondary
        case .fine: return Color(red: 0.28, green: 0.58, blue: 0.88)
        case .rare: return Color(red: 0.64, green: 0.38, blue: 0.86)
        case .legendary: return goldAccent
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("分级特质（\(StoryCharacterTraitCatalog.all.count) 项 · 短板最多 \(StoryCharacterBuildLedger.maxNegativeTraits) 个）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text("自选可退点；盲盒三选一固定扣 2 点不退券（抽中纯短板退券并 +1 厄运补偿）")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
                Spacer(minLength: 4)
            }

            if let noticeMessage {
                Text(noticeMessage)
                    .font(.caption2)
                    .foregroundStyle(appearance.sealAccent)
            }

            // Equipped summary
            if !pickedTraits.isEmpty || !rolledTraits.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(pickedTraits) { trait in
                            let tint = tierColor(trait.tier)
                            let canRemove = StoryCharacterBuildLedger.canRemovePickedTrait(trait, ledger: ledger)
                            Button {
                                if canRemove {
                                    StoryHaptics.selection()
                                    pickedTraits.removeAll { $0.id == trait.id }
                                    noticeMessage = nil
                                } else {
                                    noticeMessage = "需先腾出 \(trait.bonusPoints) 点余额再卸下短板「\(trait.name)」。"
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text("\(trait.name) ×")
                                        .font(.caption2.weight(.semibold))
                                }
                                .foregroundStyle(tint)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(tint.opacity(0.15), in: Capsule())
                                .opacity(canRemove ? 1 : 0.5)
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(rolledTraits) { trait in
                            let tint = tierColor(trait.tier)
                            Button {
                                StoryHaptics.selection()
                                rolledTraits.removeAll { $0.id == trait.id }
                                noticeMessage = "已卸下盲盒特质「\(trait.name)」（原盲盒 2 点门票不退还）。"
                            } label: {
                                Text("🎲 \(trait.name) ×")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(tint)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(tint.opacity(0.18), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // Blind box roll bar
            HStack(spacing: 8) {
                let rollCharge = difficulty == .unlimited ? 0 : StoryCharacterBuildLedger.rollCost
                let canRoll = (ledger.remainingPoints.map { $0 >= rollCharge } ?? true)
                Button {
                    StoryHaptics.selection()
                    if let offer = StoryBuildRollEngine.rollTraits(
                        excluding: ownedIDs,
                        negativeCount: negativeCount,
                        ledger: ledger
                    ) {
                        rollTicketsSpent += offer.chargedTickets
                        activeOffer = offer
                        noticeMessage = nil
                    } else {
                        noticeMessage = "点数不足或剩余特质不足 3 个，无法开启盲盒。"
                    }
                } label: {
                    Text(difficulty == .unlimited ? "🎲 盲盒三选一（免费）" : "🎲 盲盒三选一（-2点·不退券）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(canRoll ? goldAccent : appearance.secondary.opacity(0.4), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canRoll)
                .accessibilityIdentifier("story.setup.rollTraits")

                if activeOffer != nil {
                    Button("放弃本次") {
                        activeOffer = nil
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                }
            }

            if let offer = activeOffer {
                VStack(alignment: .leading, spacing: 8) {
                    Text("盲盒候选（3 选 1，重 Roll 将再扣 2 点不退旧券）")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(goldAccent)
                    ForEach(offer.candidates) { candidate in
                        let tint = tierColor(candidate.tier)
                        Button {
                            let settled = StoryBuildRollEngine.acceptRolledTrait(
                                candidate,
                                difficulty: difficulty,
                                negativeCount: negativeCount,
                                chargedTickets: offer.chargedTickets
                            )
                            if settled.accepted {
                                rolledTraits.append(candidate)
                                rollTicketsSpent = max(0, rollTicketsSpent - settled.ticketRefund)
                                misfortuneCompensation += settled.misfortuneBonus
                                activeOffer = nil
                                StoryHaptics.success()
                                if settled.misfortuneBonus > 0 {
                                    noticeMessage = "抽中负向短板「\(candidate.name)」：已退回 2 点门票并额外给予 +1 厄运补偿。"
                                } else {
                                    noticeMessage = nil
                                }
                            } else {
                                noticeMessage = "负向短板已达上限（\(StoryCharacterBuildLedger.maxNegativeTraits) 个），无法再选。"
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text("[\(candidate.tier.title)] \(candidate.name)")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(tint)
                                    Spacer()
                                    Text("选定")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(tint)
                                }
                                Text(candidate.summary)
                                    .font(.caption2)
                                    .foregroundStyle(appearance.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(appearance.subtleSurface.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(tint.opacity(0.55), lineWidth: 0.8)
                                    .allowsHitTesting(false)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
                .background(goldAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            // Tier filter chips + search
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    tierChip(nil, title: "全部")
                    tierChip(.legendary, title: "绝品")
                    tierChip(.rare, title: "珍品")
                    tierChip(.fine, title: "良品")
                    tierChip(.common, title: "凡品")
                    tierChip(.flaw, title: "负向短板")
                }
            }

            TextField("搜索特质名或分类…", text: $searchText)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(filteredCatalog) { trait in
                        let isPicked = pickedTraits.contains(where: { $0.id == trait.id })
                        let isRolled = rolledTraits.contains(where: { $0.id == trait.id })
                        let tint = tierColor(trait.tier)
                        let canAdd = StoryCharacterBuildLedger.canAddTrait(
                            trait,
                            currentPicked: pickedTraits,
                            currentRolled: rolledTraits,
                            ledger: ledger
                        )
                        let canRemove = isPicked && StoryCharacterBuildLedger.canRemovePickedTrait(trait, ledger: ledger)

                        Button {
                            if isPicked {
                                if canRemove {
                                    StoryHaptics.selection()
                                    pickedTraits.removeAll { $0.id == trait.id }
                                    noticeMessage = nil
                                } else {
                                    noticeMessage = "需先腾出 \(trait.bonusPoints) 点余额再卸下短板「\(trait.name)」。"
                                }
                            } else if !isRolled && canAdd {
                                StoryHaptics.selection()
                                pickedTraits.append(trait)
                                noticeMessage = nil
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(trait.tier.title)
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(tint)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(tint.opacity(0.15), in: Capsule())
                                        Text(trait.name)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(appearance.foreground)
                                        Text(trait.category)
                                            .font(.caption2)
                                            .foregroundStyle(appearance.secondary)
                                    }
                                    Text(trait.summary)
                                        .font(.caption2)
                                        .foregroundStyle(appearance.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 4)
                                Text(isPicked || isRolled ? "已装" : (trait.tier == .flaw ? "+\(trait.bonusPoints)点" : "-\(trait.spentPoints)点"))
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(isPicked || isRolled ? appearance.accent : tint)
                            }
                            .padding(10)
                            .background(
                                (isPicked || isRolled) ? tint.opacity(0.12) : appearance.subtleSurface.opacity(0.45),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!isPicked && !canAdd)
                        .opacity((!isPicked && !isRolled && !canAdd) ? 0.45 : 1)
                    }
                }
            }
            .frame(maxHeight: 240)
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func tierChip(_ tier: StoryTraitTier?, title: String) -> some View {
        let selected = selectedTier == tier
        return Button {
            StoryHaptics.selection()
            selectedTier = tier
        } label: {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(selected ? (appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white) : appearance.foreground)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? appearance.accent : appearance.subtleSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Keepsakes Panel (Self-Pick + 2-Point Blind Box Roll)

@MainActor
struct StoryCharacterKeepsakesBuildPanel: View {
    let difficulty: StoryCharacterDifficulty
    let ledger: StoryCharacterBuildLedger
    let recommendedKeepsakes: [StoryCharacterKeepsake]
    @Binding var pickedKeepsakes: [StoryCharacterKeepsake]
    @Binding var rolledKeepsakes: [StoryCharacterKeepsake]
    @Binding var rollTicketsSpent: Int
    let appearance: LibraryAppearance

    @State private var activeOffer: StoryBuildRollEngine.KeepsakeRollOffer? = nil
    @State private var noticeMessage: String? = nil

    private var mergedCatalog: [StoryCharacterKeepsake] {
        var seen = Set<String>()
        var result: [StoryCharacterKeepsake] = []
        for item in recommendedKeepsakes + StoryCharacterKeepsake.builtInCatalog {
            let key = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if seen.insert(item.id).inserted && seen.insert(key).inserted {
                result.append(item)
            }
        }
        return result
    }

    private var ownedIDs: Set<String> {
        Set((pickedKeepsakes + rolledKeepsakes).map(\.id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("开局随身物（凡物 / 秘宝 / 异宝）")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)

            if let noticeMessage {
                Text(noticeMessage)
                    .font(.caption2)
                    .foregroundStyle(appearance.sealAccent)
            }

            HStack(spacing: 8) {
                let charge = difficulty == .unlimited ? 0 : StoryCharacterBuildLedger.rollCost
                let canRoll = ledger.remainingPoints.map { $0 >= charge } ?? true
                Button {
                    StoryHaptics.selection()
                    if let offer = StoryBuildRollEngine.rollKeepsakes(
                        excluding: ownedIDs,
                        pool: mergedCatalog,
                        ledger: ledger
                    ) {
                        rollTicketsSpent += offer.chargedTickets
                        activeOffer = offer
                        noticeMessage = nil
                    } else {
                        noticeMessage = "点数不足或剩余奇物不足 3 件。"
                    }
                } label: {
                    Text(difficulty == .unlimited ? "🎲 奇物盲盒（免费）" : "🎲 奇物盲盒三选一（-2点·不退券）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(canRoll ? appearance.accent : appearance.secondary.opacity(0.4), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canRoll)
                .accessibilityIdentifier("story.setup.rollKeepsakes")

                if activeOffer != nil {
                    Button("放弃") { activeOffer = nil }
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
            }

            if let offer = activeOffer {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(offer.candidates) { item in
                        Button {
                            rolledKeepsakes.append(item)
                            activeOffer = nil
                            StoryHaptics.success()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("[\(item.tier.title)] \(item.name)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(appearance.foreground)
                                    Text(item.description)
                                        .font(.caption2)
                                        .foregroundStyle(appearance.secondary)
                                }
                                Spacer()
                                Text("收入")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(appearance.accent)
                            }
                            .padding(9)
                            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 7) {
                    ForEach(mergedCatalog) { item in
                        let isPicked = pickedKeepsakes.contains(where: { $0.id == item.id })
                        let isRolled = rolledKeepsakes.contains(where: { $0.id == item.id })
                        let canAdd = StoryCharacterBuildLedger.canAddPickedKeepsake(
                            item,
                            currentPicked: pickedKeepsakes,
                            currentRolled: rolledKeepsakes,
                            ledger: ledger
                        )
                        Button {
                            if isPicked {
                                StoryHaptics.selection()
                                pickedKeepsakes.removeAll { $0.id == item.id }
                            } else if isRolled {
                                StoryHaptics.selection()
                                rolledKeepsakes.removeAll { $0.id == item.id }
                                noticeMessage = "已卸下盲盒奇物「\(item.name)」（原 2 点盲盒券不退还）。"
                            } else if canAdd {
                                StoryHaptics.selection()
                                pickedKeepsakes.append(item)
                                noticeMessage = nil
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("[\(item.tier.title)] \(item.name)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(appearance.foreground)
                                    Text(item.description)
                                        .font(.caption2)
                                        .foregroundStyle(appearance.secondary)
                                }
                                Spacer(minLength: 4)
                                Text(isPicked || isRolled ? "已带" : "-\(item.cost)点")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(isPicked || isRolled ? appearance.accent : appearance.secondary)
                            }
                            .padding(9)
                            .background(
                                (isPicked || isRolled) ? appearance.accentSoft.opacity(0.6) : appearance.subtleSurface.opacity(0.45),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!isPicked && !isRolled && !canAdd)
                        .opacity((!isPicked && !isRolled && !canAdd) ? 0.45 : 1)
                    }
                }
            }
            .frame(maxHeight: 190)
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Opening Companion Collapsible Card

@MainActor
struct StoryOpeningCompanionCard: View {
    @Binding var companion: StoryOpeningCompanion
    let appearance: LibraryAppearance

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $companion.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("+ 带一位自捏同行伙伴")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text("开启后将在开局自动入队，并成为角色卡册里的首张配角 3D 羁绊卡")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
            }
            .tint(appearance.accent)
            .accessibilityIdentifier("story.setup.companionEnabled")

            if companion.enabled {
                VStack(spacing: 8) {
                    field("伙伴名字", text: $companion.name)
                    HStack(spacing: 8) {
                        field("性别", text: $companion.gender)
                        field("年龄", text: $companion.age)
                    }
                    HStack(spacing: 8) {
                        field("种族/血脉", text: $companion.race)
                        field("与主角关系", text: $companion.relationshipToPlayer)
                    }
                    field("外貌印象", text: $companion.appearance)
                    field("性格特点", text: $companion.personality)
                }
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func field(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

// MARK: - 6-Axis Bipolar Personality Compass

@MainActor
struct StoryPersonalityCompassCard: View {
    @Binding var compass: StoryPersonalityCompass
    let appearance: LibraryAppearance

    private let biasQuickTags = [
        "对合眼缘之人温柔偏爱",
        "谁敢坏事重拳出击",
        "护短且极记仇",
        "嘴硬心软吃软不吃硬"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("双极性情罗盘（6 轴可勾选）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Text("勾住想突出的维度并拨动 5 档圆点，塑造立体有反差的戏感人设")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
            }

            ForEach(StoryPersonalityAxis.allCases, id: \.rawValue) { axis in
                let setting = compass[axis]
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Button {
                            StoryHaptics.selection()
                            var next = setting
                            next.enabled.toggle()
                            compass[axis] = next
                        } label: {
                            Image(systemName: setting.enabled ? "checkmark.circle.fill" : "circle")
                                .font(.subheadline)
                                .foregroundStyle(setting.enabled ? appearance.accent : appearance.secondary.opacity(0.5))
                        }
                        .buttonStyle(.plain)

                        Text(axis.leftLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(setting.enabled && setting.value < 0 ? appearance.accent : appearance.secondary)
                            .frame(width: 54, alignment: .leading)

                        Spacer(minLength: 4)

                        HStack(spacing: 10) {
                            ForEach(-2...2, id: \.self) { step in
                                let isSelected = setting.enabled && setting.value == step
                                Button {
                                    StoryHaptics.selection()
                                    compass[axis] = StoryPersonalityCompass.AxisSetting(enabled: true, value: step)
                                } label: {
                                    Circle()
                                        .fill(isSelected ? appearance.accent : appearance.subtleSurface)
                                        .frame(width: step == 0 ? 14 : 18, height: step == 0 ? 14 : 18)
                                        .overlay {
                                            Circle()
                                                .strokeBorder(
                                                    isSelected ? appearance.accent : appearance.edge.opacity(0.8),
                                                    lineWidth: 1
                                                )
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Spacer(minLength: 4)

                        Text(axis.rightLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(setting.enabled && setting.value > 0 ? appearance.accent : appearance.secondary)
                            .frame(width: 54, alignment: .trailing)
                    }
                }
                .padding(.vertical, 4)
            }

            Divider().overlay(appearance.edge.opacity(0.5))

            VStack(alignment: .leading, spacing: 6) {
                Text("偏心与雷区补充（选填）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(biasQuickTags, id: \.self) { tag in
                            Button {
                                StoryHaptics.selection()
                                if compass.biasTargetNote.contains(tag) { return }
                                let trimmed = compass.biasTargetNote.trimmingCharacters(in: .whitespacesAndNewlines)
                                compass.biasTargetNote = trimmed.isEmpty ? tag : "\(trimmed)；\(tag)"
                            } label: {
                                Text(tag)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(appearance.accent)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(appearance.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                TextField("写下你的双标偏好或绝对不能碰的雷区…", text: $compass.biasTargetNote)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("灵魂口癖 / 一句话概括（选填）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                TextField("如：遇事不决先算账、表面笑嘻嘻心里记小本本…", text: $compass.signatureCatchphrase)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.setup.personalityCompass")
    }
}
