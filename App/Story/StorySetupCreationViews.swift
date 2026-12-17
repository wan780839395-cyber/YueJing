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
                StoryFittingRow(stackedSpacing: 2) {
                    Text(ledger.difficulty.title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(appearance.foreground)
                    if let rem = ledger.remainingPoints {
                        Text("剩余 \(rem) 点")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(rem < 0 ? appearance.sealAccent : goldAccent)
                    } else {
                        Text("∞ 无限")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(goldAccent)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("明细")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                    .fixedSize()
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary.opacity(0.65))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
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
                        if ledger.realmSpent > 0 {
                            receiptRow("初始境界 / 位阶消耗", "-\(ledger.realmSpent) 点")
                        }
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
        StoryFittingRow(stackedSpacing: 2) {
            Text(title)
                .font(highlighted ? .subheadline.weight(.semibold) : .caption)
                .foregroundStyle(highlighted ? appearance.foreground : appearance.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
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
    let source: String?
    let isLoading: Bool
    let errorMessage: String?
    let appearance: LibraryAppearance
    let onDeconstruct: () -> Void
    var onExportWorldBook: (() -> Void)? = nil
    var isExportingWorldBook: Bool = false
    var worldBookExportNotice: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StoryFittingRow {
                Label(source.map { $0 + " · 世界情报卡" } ?? "世界情报卡", systemImage: StorySafeSymbol.resolved("globe.asia.australia", fallback: "globe"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onDeconstruct) {
                    HStack(spacing: 4) {
                        if isLoading {
                            ProgressView().controlSize(.mini).tint(appearance.accent)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.caption2.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        Text(isLoading ? "拆书中…" : "用模型拆书")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(appearance.accentSoft, in: Capsule())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
                .accessibilityIdentifier("story.setup.deconstructBook")
            }

            Text("手动拆书会将书名、目录、开篇和设定片段发送给配置的模型，可能产生费用。未配置模型时只使用本地推荐。")
                .font(.caption).foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(appearance.accent)
                    Text("正在整理本书的世界情报…")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(appearance.accent)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(appearance.accentSoft.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIdentifier("story.setup.deconstructStatus")
            }

            if let errorMessage {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(appearance.sealAccent)
                            .padding(.top, 1)
                            .accessibilityHidden(true)
                        Text(errorMessage)
                            .font(.caption2)
                            .foregroundStyle(appearance.sealAccent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button(action: onDeconstruct) {
                        Label(isLoading ? "正在重试拆书…" : "重试拆书", systemImage: "arrow.clockwise")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(appearance.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoading)
                    .accessibilityIdentifier("story.setup.deconstructRetry")
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.sealSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                    if !result.exclusiveTraits.isEmpty {
                        Text("已生成 \(result.exclusiveTraits.count) 个本书专属特质与 \(result.keepsakes.count) 件专属奇物（可在第 4 步直接选用或盲盒抽取）。")
                            .font(.caption2)
                            .foregroundStyle(appearance.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !result.worldBookDrafts.isEmpty, let onExportWorldBook {
                        HStack(spacing: 8) {
                            Button(action: onExportWorldBook) {
                                HStack(spacing: 5) {
                                    if isExportingWorldBook {
                                        ProgressView().controlSize(.mini).tint(appearance.accent)
                                    } else {
                                        Image(systemName: "books.vertical.fill")
                                            .font(.caption2.weight(.semibold))
                                    }
                                    Text(isExportingWorldBook ? "正在导入世界书…" : "一键生成防剧透世界书（\(result.worldBookDrafts.count) 条）")
                                        .font(.caption2.weight(.semibold))
                                }
                                .foregroundStyle(appearance.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(appearance.accentSoft, in: Capsule())
                                .frame(minHeight: 36)
                            }
                            .buttonStyle(.plain)
                            .disabled(isExportingWorldBook)
                            .accessibilityIdentifier("story.setup.exportWorldBook")
                        }
                        .padding(.top, 2)
                    }
                    if let worldBookExportNotice {
                        Text(worldBookExportNotice)
                            .font(.caption2)
                            .foregroundStyle(appearance.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else if !isLoading {
                Text("在第一步开启自动联网拆书，或在这里手动获取本书的角色与世界推荐。")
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

// MARK: - Traits Panel (Tiered Traits + Single-Roll Blind Box)

@MainActor
struct StoryCharacterTraitsBuildPanel: View {
    let difficulty: StoryCharacterDifficulty
    let ledger: StoryCharacterBuildLedger
    var exclusiveTraits: [StoryCharacterTrait] = []
    @Binding var pickedTraits: [StoryCharacterTrait]
    @Binding var rolledTraits: [StoryCharacterTrait]
    @Binding var rollTicketsSpent: Int
    @Binding var misfortuneCompensation: Int
    let appearance: LibraryAppearance

    @State private var selectedTier: StoryTraitTier? = nil
    @State private var selectedCategory: String? = nil
    @State private var searchText: String = ""
    @State private var activeOffer: StoryBuildRollEngine.TraitRollOffer? = nil
    @State private var noticeMessage: String? = nil

    private var goldAccent: Color {
        appearance.isDarkSurface
            ? Color(red: 0.87, green: 0.72, blue: 0.42)
            : Color(red: 0.62, green: 0.44, blue: 0.16)
    }

    private var mergedCatalog: [StoryCharacterTrait] {
        var seen = Set<String>()
        var result: [StoryCharacterTrait] = []
        for item in exclusiveTraits + StoryCharacterTraitCatalog.all {
            if seen.insert(item.id).inserted {
                result.append(item)
            }
        }
        return result
    }

    private var availableCategories: [String] {
        var list: [String] = []
        if !exclusiveTraits.isEmpty { list.append("本书专属") }
        for cat in StoryCharacterTraitCatalog.allCategories where !list.contains(cat) {
            list.append(cat)
        }
        return list
    }

    private var ownedIDs: Set<String> {
        Set((pickedTraits + rolledTraits).map(\.id))
    }

    private var negativeCount: Int {
        (pickedTraits + rolledTraits).filter { $0.tier == .flaw }.count
    }

    private var filteredCatalog: [StoryCharacterTrait] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return mergedCatalog.filter { trait in
            if let selectedTier, trait.tier != selectedTier { return false }
            if let selectedCategory, trait.category != selectedCategory { return false }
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

    private func performSingleTraitRoll() {
        StoryHaptics.selection()
        if let offer = StoryBuildRollEngine.rollTraits(
            excluding: ownedIDs,
            negativeCount: negativeCount,
            ledger: ledger,
            catalog: mergedCatalog
        ) {
            rollTicketsSpent += offer.chargedTickets
            activeOffer = offer
            noticeMessage = nil
        } else {
            noticeMessage = "点数不足或剩余特质已抽空，无法开启单抽盲盒。"
        }
    }

    var body: some View {
        let rollCharge = difficulty == .unlimited ? 0 : StoryCharacterBuildLedger.rollCost
        let canRoll = (ledger.remainingPoints.map { $0 >= rollCharge } ?? true)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("分级特质（\(mergedCatalog.count) 项 · 短板最多 \(StoryCharacterBuildLedger.maxNegativeTraits) 个）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text("自选可退点；单抽盲盒固定扣 \(StoryCharacterBuildLedger.rollCost) 点不退券（按品阶稀有度加权，抽中短板退券并 +1 厄运补偿）")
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
                                noticeMessage = "已卸下盲盒特质「\(trait.name)」（原盲盒 \(StoryCharacterBuildLedger.rollCost) 点门票不退还）。"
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

            // Single-roll blind box bar
            StoryFittingRow(stackedSpacing: 4) {
                Button {
                    performSingleTraitRoll()
                } label: {
                    Text(difficulty == .unlimited ? "🎲 单抽盲盒（免费）" : "🎲 单抽盲盒（-\(rollCharge)点·不退券）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .frame(minHeight: 44)
                        .background(canRoll ? goldAccent : appearance.secondary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .disabled(!canRoll)
                .accessibilityIdentifier("story.setup.rollTraits")

                if activeOffer != nil {
                    Button {
                        StoryHaptics.selection()
                        activeOffer = nil
                    } label: {
                        Text("放弃")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
            }

            if let offer = activeOffer, let candidate = offer.candidates.first {
                let tint = tierColor(candidate.tier)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Text(candidate.tier.title)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(tint.opacity(0.16), in: Capsule())
                        Text(candidate.name)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(appearance.foreground)
                        Spacer(minLength: 4)
                        Text(candidate.category)
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                    }

                    Text(candidate.summary)
                        .font(.caption)
                        .foregroundStyle(appearance.foreground.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)

                    if !candidate.promptRule.isEmpty {
                        Text("规则锚点：\(candidate.promptRule)")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if candidate.tier == .flaw {
                        Text("抽中负向短板：收下将退还 \(offer.chargedTickets) 点门票并额外给予 +1 厄运补偿。")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(tint)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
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
                                    noticeMessage = "抽中负向短板「\(candidate.name)」：已退回 \(settled.ticketRefund) 点门票并额外给予 +\(settled.misfortuneBonus) 厄运补偿。"
                                } else {
                                    noticeMessage = nil
                                }
                            } else {
                                noticeMessage = "负向短板已达上限（\(StoryCharacterBuildLedger.maxNegativeTraits) 个），无法再收下。"
                            }
                        } label: {
                            Label("收下加入", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.isDarkSurface ? Color.black.opacity(0.92) : Color.white)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .background(tint, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            performSingleTraitRoll()
                        } label: {
                            Text(difficulty == .unlimited ? "重新单抽（免费）" : "重新单抽（再扣 \(rollCharge) 点）")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(canRoll ? goldAccent : appearance.secondary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(appearance.subtleSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canRoll)
                        .opacity(canRoll ? 1 : 0.45)

                        Spacer(minLength: 0)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(goldAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tint.opacity(0.55), lineWidth: 0.9)
                        .allowsHitTesting(false)
                }
            }

            // Tier filter chips + category chips + search
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    tierChip(nil, title: "全部品阶")
                    tierChip(.legendary, title: "绝品")
                    tierChip(.rare, title: "珍品")
                    tierChip(.fine, title: "良品")
                    tierChip(.common, title: "凡品")
                    tierChip(.flaw, title: "负向短板")
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    categoryChip(nil, title: "全部分类")
                    ForEach(availableCategories, id: \.self) { category in
                        categoryChip(category, title: category)
                    }
                }
            }

            TextField("搜索特质名、同人梗或分类…", text: $searchText)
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

    private func categoryChip(_ category: String?, title: String) -> some View {
        let selected = selectedCategory == category
        return Button {
            StoryHaptics.selection()
            selectedCategory = category
        } label: {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(selected ? (appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white) : appearance.foreground)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(selected ? goldAccent : appearance.subtleSurface.opacity(0.75), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Keepsakes Panel (Self-Pick + Single-Roll Blind Box)

@MainActor
struct StoryCharacterKeepsakesBuildPanel: View {
    let difficulty: StoryCharacterDifficulty
    let ledger: StoryCharacterBuildLedger
    let recommendedKeepsakes: [StoryCharacterKeepsake]
    @Binding var pickedKeepsakes: [StoryCharacterKeepsake]
    @Binding var rolledKeepsakes: [StoryCharacterKeepsake]
    @Binding var rollTicketsSpent: Int
    let appearance: LibraryAppearance

    @State private var selectedTier: StoryKeepsakeTier? = nil
    @State private var searchText: String = ""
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

    private var filteredCatalog: [StoryCharacterKeepsake] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return mergedCatalog.filter { item in
            if let selectedTier, item.tier != selectedTier { return false }
            if !query.isEmpty {
                return item.name.localizedCaseInsensitiveContains(query)
                    || item.description.localizedCaseInsensitiveContains(query)
                    || item.promptRule.localizedCaseInsensitiveContains(query)
            }
            return true
        }
    }

    private var ownedIDs: Set<String> {
        Set((pickedKeepsakes + rolledKeepsakes).map(\.id))
    }

    private func keepsakeTierColor(_ tier: StoryKeepsakeTier) -> Color {
        switch tier {
        case .common: return appearance.secondary
        case .treasured: return Color(red: 0.28, green: 0.58, blue: 0.88)
        case .relic: return appearance.isDarkSurface
            ? Color(red: 0.87, green: 0.72, blue: 0.42)
            : Color(red: 0.62, green: 0.44, blue: 0.16)
        }
    }

    private func performSingleKeepsakeRoll() {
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
            noticeMessage = "点数不足或剩余奇物已抽空，无法开启单抽盲盒。"
        }
    }

    var body: some View {
        let charge = difficulty == .unlimited ? 0 : StoryCharacterBuildLedger.rollCost
        let canRoll = ledger.remainingPoints.map { $0 >= charge } ?? true
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("开局随身物（\(mergedCatalog.count) 件 · 凡物 / 秘宝 / 异宝）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Text("自选可退点；单抽盲盒固定扣 \(StoryCharacterBuildLedger.rollCost) 点不退券（按凡物/秘宝/异宝权重随机直出 1 件）")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
            }

            if let noticeMessage {
                Text(noticeMessage)
                    .font(.caption2)
                    .foregroundStyle(appearance.sealAccent)
            }

            StoryFittingRow(stackedSpacing: 4) {
                Button {
                    performSingleKeepsakeRoll()
                } label: {
                    Text(difficulty == .unlimited ? "🎲 单抽盲盒（免费）" : "🎲 单抽盲盒（-\(charge)点·不退券）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .frame(minHeight: 44)
                        .background(canRoll ? appearance.accent : appearance.secondary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .disabled(!canRoll)
                .accessibilityIdentifier("story.setup.rollKeepsakes")

                if activeOffer != nil {
                    Button {
                        StoryHaptics.selection()
                        activeOffer = nil
                    } label: {
                        Text("放弃")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
            }

            if let offer = activeOffer, let item = offer.candidates.first {
                let tint = keepsakeTierColor(item.tier)
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 6) {
                        Text(item.tier.title)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(tint.opacity(0.16), in: Capsule())
                        Text(item.name)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(appearance.foreground)
                        Spacer(minLength: 4)
                    }

                    Text(item.description)
                        .font(.caption)
                        .foregroundStyle(appearance.foreground.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)

                    if !item.promptRule.isEmpty {
                        Text("规则锚点：\(item.promptRule)")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        Button {
                            rolledKeepsakes.append(item)
                            activeOffer = nil
                            noticeMessage = nil
                            StoryHaptics.success()
                        } label: {
                            Label("收下加入", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.isDarkSurface ? Color.black.opacity(0.92) : Color.white)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .background(tint, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            performSingleKeepsakeRoll()
                        } label: {
                            Text(difficulty == .unlimited ? "重新单抽（免费）" : "重新单抽（再扣 \(charge) 点）")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(canRoll ? appearance.accent : appearance.secondary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(appearance.subtleSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canRoll)
                        .opacity(canRoll ? 1 : 0.45)

                        Spacer(minLength: 0)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.accentSoft.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(tint.opacity(0.55), lineWidth: 0.9)
                        .allowsHitTesting(false)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    keepsakeTierChip(nil, title: "全部品阶")
                    keepsakeTierChip(.relic, title: "异宝")
                    keepsakeTierChip(.treasured, title: "秘宝")
                    keepsakeTierChip(.common, title: "凡物")
                }
            }

            TextField("搜索奇物名、效果或作品梗…", text: $searchText)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 7) {
                    ForEach(filteredCatalog) { item in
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
                                noticeMessage = "已卸下盲盒奇物「\(item.name)」（原 \(StoryCharacterBuildLedger.rollCost) 点盲盒券不退还）。"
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

    private func keepsakeTierChip(_ tier: StoryKeepsakeTier?, title: String) -> some View {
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
    @Binding var adjustedAxes: Set<StoryPersonalityAxis>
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
                let count = adjustedAxes.filter { compass[$0].enabled }.count
                Text("双极性情罗盘 · 已调整 \(count)/\(StoryPersonalityAxis.allCases.count) 轴")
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
                            if next.enabled { adjustedAxes.insert(axis) }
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
                                    adjustedAxes.insert(axis)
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

// MARK: - 4-Page Fullscreen Character Creation Wizard Chrome & Sections

enum StoryBuildSection: String, Hashable {
    case attributes = "属性"
    case traits = "特质"
    case keepsakes = "开局奇物"
    case companion = "同行者"
}

@MainActor
struct StoryBuildDisclosure<Content: View>: View {
    let section: StoryBuildSection
    @Binding var expanded: Set<StoryBuildSection>
    let summary: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        DisclosureGroup(isExpanded: Binding(
            get: { expanded.contains(section) },
            set: { visible in
                if visible { expanded.insert(section) } else { expanded.remove(section) }
            }
        )) {
            content().padding(.top, 6)
        } label: {
            StoryFittingRow(stackedSpacing: 2) {
                Text(section.rawValue)
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !summary.isEmpty {
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(minHeight: 44)
        }
        .id(section)
    }
}

enum StorySetupWizardPage: Int, CaseIterable, Equatable, Identifiable {
    case bookAndIdentity = 0
    case personality = 1
    case raceAndOrigin = 2
    case buildAndLaunch = 3

    var id: Int { rawValue }
    var stepNumber: Int { rawValue + 1 }

    var shortTitle: String {
        switch self {
        case .bookAndIdentity: return "身份"
        case .personality: return "性情"
        case .raceAndOrigin: return "出身"
        case .buildAndLaunch: return "整备"
        }
    }

    var title: String {
        switch self {
        case .bookAndIdentity: return "选书与铸印"
        case .personality: return "性情罗盘"
        case .raceAndOrigin: return "种族与出身"
        case .buildAndLaunch: return "筋骨奇物与搭子"
        }
    }

    var subtitle: String {
        switch self {
        case .bookAndIdentity: return "选好原著与主角身份，按需开启联网拆书"
        case .personality: return "微调六轴性情罗盘与可选初见关系"
        case .raceAndOrigin: return "参考原著情报定下种族血脉与开局出身"
        case .buildAndLaunch: return "分配六维属性、特质奇物与开局搭子"
        }
    }

    var previousPage: StorySetupWizardPage? {
        StorySetupWizardPage(rawValue: rawValue - 1)
    }

    var nextPage: StorySetupWizardPage? {
        StorySetupWizardPage(rawValue: rawValue + 1)
    }
}

@MainActor
struct StorySetupWizardTopBar: View {
    let currentPage: StorySetupWizardPage
    let canAdvanceFromPage1: Bool
    let isDeconstructingWorld: Bool
    let hasWorldDeconstruction: Bool
    let isBusy: Bool
    let appearance: LibraryAppearance
    let onClose: () -> Void
    let onSelectPage: (StorySetupWizardPage) -> Void
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var backButton: some View {
        Button(action: onClose) {
            Label("故事列表", systemImage: "chevron.left")
                .font(AppVisualStyle.actionFont)
                .foregroundStyle(appearance.accent)
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .background(appearance.subtleSurface.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(YuePressStyle())
        .disabled(isBusy)
        .accessibilityLabel("返回故事列表")
        .accessibilityIdentifier("story.nav.back")
    }

    private var stepHeading: some View {
        VStack(spacing: 2) {
            Text(currentPage.title)
                .font(LibraryAppearance.bookTitleFont)
                .foregroundStyle(appearance.foreground)
                .accessibilityAddTraits(.isHeader)
            Text("第 \(currentPage.stepNumber) / \(StorySetupWizardPage.allCases.count) 步")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(appearance.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var deconstructionStatus: some View {
        if isDeconstructingWorld || hasWorldDeconstruction {
            HStack(spacing: 4) {
                if isDeconstructingWorld {
                    ProgressView().controlSize(.mini).tint(appearance.accent)
                } else {
                    Image(systemName: "checkmark.seal.fill").accessibilityHidden(true)
                }
                Text(isDeconstructingWorld ? "整理中" : "情报就绪")
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(appearance.accent)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    backButton
                    stepHeading
                    deconstructionStatus
                }
                VStack(spacing: 4) {
                    StoryFittingRow(stackedSpacing: 3) {
                        backButton.frame(maxWidth: .infinity, alignment: .leading)
                        deconstructionStatus
                    }
                    stepHeading
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                ForEach(StorySetupWizardPage.allCases) { page in
                    let isCurrent = page == currentPage
                    let isUnlocked = page == .bookAndIdentity || canAdvanceFromPage1
                    Button {
                        guard isUnlocked, !isBusy, page != currentPage else { return }
                        onSelectPage(page)
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 5) {
                                Text("\(page.stepNumber)").monospacedDigit()
                                Text(page.shortTitle)
                            }
                            .fixedSize()
                            Text(page.shortTitle).fixedSize()
                            Text("\(page.stepNumber)").monospacedDigit()
                        }
                        .font(.subheadline.weight(isCurrent ? .bold : .medium))
                        .foregroundStyle(isCurrent ? appearance.page : appearance.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            if isCurrent {
                                let mark = RoundedRectangle(cornerRadius: 13, style: .continuous).fill(appearance.accent)
                                if reduceMotion { mark } else { mark.matchedGeometryEffect(id: "step", in: selection) }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(YuePressStyle())
                    .accessibilityLabel("第 \(page.stepNumber) 步，\(page.title)")
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                    .disabled(!isUnlocked || isBusy)
                }
            }
            .padding(3)
            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityIdentifier("story.setup.stepProgress")

            ZStack(alignment: .leading) {
                Text(currentPage.subtitle)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .yueRevealTransition()
                    .id(currentPage)
            }
        }
        .padding(.horizontal, LibraryAppearance.horizontalInset)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(appearance.surface.opacity(0.95))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(appearance.edge.opacity(0.65))
                .frame(height: 0.6)
        }
    }
}

@MainActor
struct StorySetupWizardBottomBar: View {
    let currentPage: StorySetupWizardPage
    let canAdvanceFromPage1: Bool
    let canSubmitStory: Bool
    let isStartingStory: Bool
    let isGeneratingOpening: Bool
    let hintText: String?
    let appearance: LibraryAppearance
    let primaryButtonForeground: Color
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onStartStory: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let hintText, !hintText.isEmpty {
                Text(hintText)
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }

            StoryFittingRow(spacing: 10, stackedSpacing: 8) {
                if currentPage != .bookAndIdentity {
                    Button(action: onPrevious) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                            Text("上一步")
                                .font(.subheadline.weight(.semibold))
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 48)
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: appearance.foreground,
                        surface: appearance.subtleSurface,
                        border: appearance.edge.opacity(0.75),
                        cornerRadius: 16
                    ))
                    .disabled(isStartingStory || isGeneratingOpening)
                    .accessibilityIdentifier("story.setup.wizard.prev")
                }

                if let nextPage = currentPage.nextPage {
                    let canNext = currentPage != .bookAndIdentity || canAdvanceFromPage1
                    Button(action: onNext) {
                        HStack(spacing: 6) {
                            Text("下一步：\(nextPage.title)")
                                .font(.subheadline.weight(.semibold))
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                            Image(systemName: "arrow.right")
                                .font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: primaryButtonForeground,
                        surface: appearance.accent,
                        cornerRadius: 16
                    ))
                    .disabled(!canNext || isStartingStory || isGeneratingOpening)
                    .opacity((canNext && !isStartingStory && !isGeneratingOpening) ? 1 : 0.45)
                    .accessibilityIdentifier("story.setup.wizard.next")
                } else {
                    Button(action: onStartStory) {
                        HStack(spacing: 8) {
                            if isStartingStory {
                                ProgressView()
                                    .tint(primaryButtonForeground)
                                Text("正在读取书内开篇…")
                                    .font(.subheadline.weight(.semibold))
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.subheadline.weight(.semibold))
                                    .accessibilityHidden(true)
                                Text("开启故事")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: primaryButtonForeground,
                        surface: appearance.accent,
                        cornerRadius: 16
                    ))
                    .disabled(!canSubmitStory)
                    .opacity(canSubmitStory ? 1 : 0.45)
                    .accessibilityHint("读取书内真实开篇并在本地创建故事存档，进入剧场后直接编撰专属序幕")
                    .accessibilityIdentifier("story.setup.start")
                }
            }
        }
        .padding(.horizontal, LibraryAppearance.horizontalInset)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(appearance.surface.opacity(0.97))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(appearance.edge.opacity(0.7))
                .frame(height: 0.6)
        }
    }
}

@MainActor
struct StorySetupInitialRelationshipCard: View {
    @Binding var initialRelationship: String
    let appearance: LibraryAppearance
    let primaryButtonForeground: Color

    private let relationshipPresets = ["陌生偶遇", "同门故旧", "欢喜冤家", "临时债主", "潜在宿敌"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: StorySafeSymbol.resolved("person.2.wave.2", fallback: "person.2"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.sealAccent)
                    .accessibilityHidden(true)
                Text("可选初见关系（不填则按原著自然展开）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(relationshipPresets, id: \.self) { rel in
                        let selected = initialRelationship == rel
                        Button {
                            StoryHaptics.selection()
                            initialRelationship = selected ? "" : rel
                        } label: {
                            Text(rel)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(selected ? primaryButtonForeground : appearance.foreground)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(selected ? appearance.accent : appearance.subtleSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            TextField("自定义初见关系（选填）", text: $initialRelationship)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                        .allowsHitTesting(false)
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

@MainActor
struct StorySetupRaceOriginSection: View {
    let worldDeconstruction: StoryWorldDeconstructionResult?
    let source: String?
    let isDeconstructingWorld: Bool
    @Binding var profileRace: String
    @Binding var profileOrigin: String
    let appearance: LibraryAppearance
    let primaryButtonForeground: Color

    private static let fallbackRaces = ["人族", "半妖血脉", "灵族", "异人", "自然人"]
    private static let fallbackOrigins = ["边城散修", "落魄世家", "自由行者", "宗门外门", "江湖游侠"]

    private var displayedRaces: [String] {
        if let races = worldDeconstruction?.races, !races.isEmpty {
            return races
        }
        return Self.fallbackRaces
    }

    private var displayedOrigins: [String] {
        if let origins = worldDeconstruction?.origins, !origins.isEmpty {
            return origins
        }
        return Self.fallbackOrigins
    }

    private var usesDeconstructedChips: Bool {
        let hasRaces = !(worldDeconstruction?.races.isEmpty ?? true)
        let hasOrigins = !(worldDeconstruction?.origins.isEmpty ?? true)
        return hasRaces || hasOrigins
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                StoryFittingRow(spacing: 6, stackedSpacing: 3) {
                    Text("种族 / 血脉（选填）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(usesDeconstructedChips ? (source ?? "世界推荐") : (isDeconstructingWorld ? "本地预置 · 拆书完成后自动刷新" : "通用预置"))
                        .font(.caption2)
                        .foregroundStyle(usesDeconstructedChips ? appearance.accent : appearance.secondary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(displayedRaces, id: \.self) { race in
                            let selected = profileRace == race
                            Button {
                                StoryHaptics.selection()
                                profileRace = selected ? "" : race
                            } label: {
                                Text(race)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(selected ? primaryButtonForeground : appearance.foreground)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(selected ? appearance.accent : appearance.subtleSurface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                TextField("如：人族、半妖血脉、精灵、自然人…", text: $profileRace)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("story.setup.roleRace")
            }

            VStack(alignment: .leading, spacing: 8) {
                StoryFittingRow(spacing: 6, stackedSpacing: 3) {
                    Text("开局出身 / 职业（选填）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(usesDeconstructedChips ? (source ?? "世界推荐") : "通用预置")
                        .font(.caption2)
                        .foregroundStyle(usesDeconstructedChips ? appearance.accent : appearance.secondary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(displayedOrigins, id: \.self) { origin in
                            let selected = profileOrigin == origin
                            Button {
                                StoryHaptics.selection()
                                profileOrigin = selected ? "" : origin
                            } label: {
                                Text(origin)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(selected ? primaryButtonForeground : appearance.foreground)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(selected ? appearance.accent : appearance.subtleSurface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                TextField("如：边城散修、落魄世家子弟、自由调查员…", text: $profileOrigin)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("story.setup.roleOrigin")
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

@MainActor
struct StorySetupStageAndGoalCard: View {
    @Binding var entryHook: String
    let appearance: LibraryAppearance

    private static let inspirationBubbles: [String] = [
        "身处偏远师门，有疼爱我的师父与古灵精怪的小师妹",
        "独自在边城客栈落脚，想先攒够盘缠打听江湖风声",
        "暗中立志登顶剑道绝巅，成为名动天下的第一剑仙",
        "隐姓埋名蛰伏外门，打算低调发育再择机入局主线",
        "与原著主角萍水相逢于微末，想趁机改变既定命运"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: StorySafeSymbol.resolved("signpost.right.and.left", fallback: "map"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .accessibilityHidden(true)
                Text("背景与目标（选填）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
            }

            Text("可写开局身处何地、身边人际（如疼爱你的师父与小师妹）或个人近期目标；留空则由 AI 顺着原著开篇自然带你入场，无需受限于第一章位置。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Self.inspirationBubbles, id: \.self) { idea in
                        let alreadyIncluded = entryHook.contains(idea)
                        Button {
                            StoryHaptics.selection()
                            let trimmed = entryHook.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.isEmpty {
                                entryHook = idea
                            } else if !alreadyIncluded {
                                entryHook = "\(trimmed)；\(idea)"
                            }
                        } label: {
                            Text(idea)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(alreadyIncluded ? appearance.secondary : appearance.accent)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    alreadyIncluded ? appearance.subtleSurface : appearance.accentSoft,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            TextField(
                "例：在青云偏峰跟随疼爱我的师父修行，身边有爱拌嘴的小师妹，立志三年内跻身宗门剑榜…",
                text: $entryHook,
                axis: .vertical
            )
            .font(.subheadline)
            .lineLimit(3...6)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .accessibilityIdentifier("story.setup.profile.entryHook")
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

@MainActor
struct StorySetupRealmSection: View {
    let realmOptions: [StoryCharacterRealmOption]
    @Binding var selectedRealm: StoryCharacterRealmOption?
    let difficulty: StoryCharacterDifficulty
    let remainingPoints: Int?
    let appearance: LibraryAppearance
    let primaryButtonForeground: Color

    var body: some View {
        if !realmOptions.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "flame.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .accessibilityHidden(true)
                    Text("初始境界 / 位阶（消耗点数）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Spacer(minLength: 4)
                    Text(selectedRealm.map { "\($0.name) · \($0.cost == 0 ? "0点" : "-\($0.cost)点")" } ?? "随缘留空 · 0点")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(selectedRealm == nil ? appearance.secondary : appearance.accent)
                }

                VStack(spacing: 8) {
                    let isBlankSelected = selectedRealm == nil
                    Button {
                        StoryHaptics.selection()
                        selectedRealm = nil
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("随缘留空")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isBlankSelected ? primaryButtonForeground : appearance.foreground)
                                Text("不额外指定初始境界，交由原著开局自然铺开")
                                    .font(.caption2)
                                    .foregroundStyle(isBlankSelected ? primaryButtonForeground.opacity(0.85) : appearance.secondary)
                            }
                            Spacer(minLength: 4)
                            Text("0 点")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(isBlankSelected ? primaryButtonForeground : appearance.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    isBlankSelected ? Color.white.opacity(0.2) : appearance.subtleSurface,
                                    in: Capsule()
                                )
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isBlankSelected ? appearance.accent : appearance.subtleSurface.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.setup.realm.none")

                    ForEach(realmOptions) { option in
                        let isSelected = selectedRealm?.id == option.id
                        let currentSpent = selectedRealm?.cost ?? 0
                        let deltaNeeded = max(0, option.cost - currentSpent)
                        let isAffordable = difficulty == .unlimited
                            || isSelected
                            || (remainingPoints ?? Int.max) >= deltaNeeded
                        Button {
                            guard isAffordable else { return }
                            StoryHaptics.selection()
                            selectedRealm = isSelected ? nil : option
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(option.name)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(isSelected ? primaryButtonForeground : appearance.foreground)
                                    if !option.summary.isEmpty {
                                        Text(option.summary)
                                            .font(.caption2)
                                            .foregroundStyle(isSelected ? primaryButtonForeground.opacity(0.88) : appearance.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    if !isAffordable {
                                        Text("剩余点数不足（还需 \(deltaNeeded) 点）")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(appearance.sealAccent)
                                    }
                                }
                                Spacer(minLength: 6)
                                Text(option.cost == 0 ? "0 点起步" : "-\(option.cost) 点")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(
                                        isSelected
                                            ? primaryButtonForeground
                                            : (option.cost == 0 ? appearance.secondary : appearance.accent)
                                    )
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        isSelected
                                            ? Color.white.opacity(0.2)
                                            : (option.cost == 0 ? appearance.subtleSurface : appearance.accentSoft),
                                        in: Capsule()
                                    )
                            }
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                isSelected ? appearance.accent : appearance.subtleSurface.opacity(0.55),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? appearance.accent : appearance.edge.opacity(0.65),
                                        lineWidth: isSelected ? 1.2 : 0.7
                                    )
                                    .allowsHitTesting(false)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!isAffordable)
                        .opacity(isAffordable ? 1 : 0.45)
                        .accessibilityIdentifier("story.setup.realm.\(option.id)")
                    }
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
            .accessibilityIdentifier("story.setup.realmSection")
        }
    }
}
