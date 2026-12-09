import Foundation
import ReaderDomain
import SwiftUI

/// Fullscreen immersive "入戏问答" overlay presented when a new story session has no turns
/// and no custom opening yet. Uses `StoryStyledAtmosphereCanvas` with spring transitions,
/// segmented progress indicator, suggestion capsules, and luminous streaming preview.
@MainActor
struct StoryOnboardingOverlayView: View {
    let session: StorySession
    let model: LibraryViewModel
    let style: StoryResolvedStyle
    let globalPresetID: String?
    let onOpeningReady: (StorySession) -> Void
    let onSkip: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var progressNamespace

    @State private var questions: [StoryImmersiveOpeningGenerator.Question] = []
    @State private var answers: [String] = []
    @State private var currentIndex = 0
    @State private var transitionForward = true
    @State private var isLoadingQuestions = false
    @State private var isGeneratingOpening = false
    @State private var streamingPreview: String = ""
    @State private var errorMessage: String?
    @State private var activeTask: Task<Void, Never>?
    @State private var atmospherePulse = 0
    @State private var glowBreathing = false
    @State private var inferredGenre: StoryWorldGenre = .general
    @State private var questionModelLabel: String?
    @FocusState private var isEditorFocused: Bool

    private var currentAnswerBinding: Binding<String> {
        Binding(
            get: { answers.indices.contains(currentIndex) ? answers[currentIndex] : "" },
            set: { newValue in
                while answers.count <= currentIndex { answers.append("") }
                answers[currentIndex] = newValue
            }
        )
    }

    private var currentAnswerTrimmed: String {
        currentAnswerBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack {
            backdropLayer

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, LibraryAppearance.horizontalInset)
                    .padding(.top, 12)
                    .padding(.bottom, 10)

                if !questions.isEmpty && !isGeneratingOpening {
                    progressBar
                        .padding(.horizontal, LibraryAppearance.horizontalInset)
                        .padding(.bottom, 16)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if isGeneratingOpening {
                            generatingOpeningStage
                                .transition(.opacity)
                        } else if isLoadingQuestions && questions.isEmpty {
                            loadingQuestionsStage
                                .transition(.opacity)
                        } else if questions.indices.contains(currentIndex) {
                            questionStage(questions[currentIndex])
                                .id(currentIndex)
                                .transition(questionTransition)
                        }

                        if let errorMessage {
                            errorBanner(errorMessage)
                        }
                    }
                    .padding(.horizontal, LibraryAppearance.horizontalInset)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
                .scrollDismissesKeyboard(.interactively)

                if !isGeneratingOpening && !questions.isEmpty {
                    bottomActionBar
                        .padding(.horizontal, LibraryAppearance.horizontalInset)
                        .padding(.top, 10)
                        .padding(.bottom, 16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if questions.isEmpty && !isLoadingQuestions {
                loadQuestions()
            }
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) {
                    glowBreathing = true
                }
            }
        }
        .onDisappear {
            activeTask?.cancel()
            activeTask = nil
        }
        .accessibilityIdentifier("story.theater.onboarding.card")
    }

    // MARK: - Backdrop

    private var backdropLayer: some View {
        ZStack {
            style.pageBackground
                .ignoresSafeArea()

            RadialGradient(
                colors: [
                    style.accent.opacity(style.isDark ? (glowBreathing ? 0.22 : 0.14) : (glowBreathing ? 0.14 : 0.08)),
                    style.sealAccent.opacity(style.isDark ? 0.08 : 0.05),
                    Color.clear
                ],
                center: .top,
                startRadius: 20,
                endRadius: 420
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            StoryStyledAtmosphereCanvas(style: style, pulseToken: atmospherePulse)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    // MARK: - Top Bar & Progress

    private var topBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(style.accent)
                        .accessibilityHidden(true)
                    Text("入戏问答")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(style.accent)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(style.accentSoft, in: Capsule())

                Text("《\(session.bookTitle)》· \(session.roleName)")
                    .font(.caption)
                    .foregroundStyle(style.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                isEditorFocused = false
                activeTask?.cancel()
                StoryHaptics.selection()
                onSkip()
            } label: {
                Text("跳过")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(style.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(style.edge.opacity(0.65), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
            }
            .buttonStyle(.plain)
            .disabled(isGeneratingOpening)
            .opacity(isGeneratingOpening ? 0.45 : 1)
            .accessibilityLabel("跳过入戏问答，直接进入故事剧场")
            .accessibilityIdentifier("story.theater.onboarding.skip")
        }
    }

    private var progressBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(questions.indices, id: \.self) { idx in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(style.subtleSurface.opacity(0.8))
                            .frame(height: 4)

                        if idx <= currentIndex {
                            Capsule()
                                .fill(idx == currentIndex ? style.accent : style.accent.opacity(0.55))
                                .frame(height: 4)
                                .matchedGeometryEffect(
                                    id: idx == currentIndex ? "activeProgress" : "done_\(idx)",
                                    in: progressNamespace
                                )
                        }
                    }
                }
            }

            HStack {
                Text("第 \(currentIndex + 1) 题 · 共 \(questions.count) 题")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(style.secondary)
                Spacer()
                if !currentAnswerTrimmed.isEmpty {
                    Label("已作答", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(style.accent)
                }
            }
        }
    }

    // MARK: - Stages

    private var loadingQuestionsStage: some View {
        VStack(spacing: 16) {
            ProgressView()
                .tint(style.accent)
                .scaleEffect(1.1)
            Text("正在结合《\(session.bookTitle)》开篇构思防剧透提问…")
                .font(.subheadline)
                .foregroundStyle(style.secondary)
                .multilineTextAlignment(.center)
            if let questionModelLabel, !questionModelLabel.isEmpty {
                Text(questionModelLabel)
                    .font(.caption)
                    .foregroundStyle(style.secondary.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(style.accent.opacity(0.12))
                    )
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    private var questionTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let insertionEdge: Edge = transitionForward ? .trailing : .leading
        let removalEdge: Edge = transitionForward ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: insertionEdge).combined(with: .opacity),
            removal: .move(edge: removalEdge).combined(with: .opacity)
        )
    }

    private func questionStage(_ item: StoryImmersiveOpeningGenerator.Question) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if let dimension = item.dimension?.trimmingCharacters(in: .whitespacesAndNewlines), !dimension.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "tag.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(dimension)
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(style.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(style.accentSoft, in: Capsule())
            }

            Text(item.question)
                .font(style.chapterHeadingFont)
                .lineSpacing(6)
                .foregroundStyle(style.foreground)
                .fixedSize(horizontal: false, vertical: true)
            if !item.suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("灵感参考（点击填入）")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(style.secondary)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(item.suggestions, id: \.self) { chip in
                                let isSelected = currentAnswerTrimmed == chip
                                Button {
                                    currentAnswerBinding.wrappedValue = chip
                                    StoryHaptics.selection()
                                    atmospherePulse += 1
                                } label: {
                                    HStack(spacing: 5) {
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.caption2.weight(.bold))
                                                .accessibilityHidden(true)
                                        }
                                        Text(chip)
                                            .font(.caption.weight(.medium))
                                    }
                                    .foregroundStyle(isSelected ? style.primaryButtonForeground : style.accent)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        isSelected ? style.accent : style.accentSoft.opacity(0.9),
                                        in: Capsule()
                                    )
                                    .overlay {
                                        Capsule()
                                            .strokeBorder(
                                                isSelected ? Color.clear : style.accent.opacity(0.28),
                                                lineWidth: 0.75
                                            )
                                            .allowsHitTesting(false)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("你的回答")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(style.secondary)

                TextEditor(text: currentAnswerBinding)
                    .focused($isEditorFocused)
                    .scrollContentBackground(.hidden)
                    .font(.body)
                    .lineSpacing(5)
                    .foregroundStyle(style.foreground)
                    .padding(12)
                    .frame(minHeight: 112, maxHeight: 180)
                    .background(
                        style.surface.opacity(style.isDark ? 0.78 : 0.88),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                isEditorFocused ? style.accent.opacity(0.75) : style.edge.opacity(0.75),
                                lineWidth: isEditorFocused ? 1.2 : 0.85
                            )
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("story.theater.onboarding.answer")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background(
            style.surface.opacity(style.isDark ? 0.52 : 0.68),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(style.edge.opacity(0.65), lineWidth: 0.85)
                .allowsHitTesting(false)
        }
    }

    private var generatingOpeningStage: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                ProgressView()
                    .tint(style.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("正在为你编撰专属序幕…")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(style.foreground)
                    Text("结合原著开篇与你的入戏回答实时生成")
                        .font(.caption2)
                        .foregroundStyle(style.secondary)
                }
            }

            if !streamingPreview.isEmpty {
                Text(StorySessionTheaterView.sanitizeStreamingDisplayText(streamingPreview))
                    .font(style.proseFont)
                    .lineSpacing(style.proseLineSpacing)
                    .foregroundStyle(style.foreground.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        style.surface.opacity(style.isDark ? 0.75 : 0.9),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(style.accent.opacity(0.45), lineWidth: 0.9)
                            .allowsHitTesting(false)
                    }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background(
            style.surface.opacity(style.isDark ? 0.56 : 0.72),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(style.accent.opacity(glowBreathing ? 0.65 : 0.3), lineWidth: 1.0)
                .allowsHitTesting(false)
        }
        .shadow(color: style.accent.opacity(style.isDark ? 0.24 : 0.14), radius: 18, x: 0, y: 6)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(style.sealAccent)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption)
                .foregroundStyle(style.sealAccent)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.sealSoft.opacity(0.85), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Bottom Action Bar

    private var bottomActionBar: some View {
        HStack(spacing: 12) {
            if currentIndex > 0 {
                Button {
                    isEditorFocused = false
                    StoryHaptics.selection()
                    transitionForward = false
                    if reduceMotion {
                        currentIndex -= 1
                    } else {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                            currentIndex -= 1
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                        Text("上一题")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(style.secondary)
                    .padding(.horizontal, 16)
                    .frame(minHeight: LibraryAppearance.minimumControlHeight)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(style.edge.opacity(0.65), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 4)

            if currentIndex + 1 < questions.count {
                Button {
                    isEditorFocused = false
                    StoryHaptics.selection()
                    atmospherePulse += 1
                    transitionForward = true
                    if reduceMotion {
                        currentIndex += 1
                    } else {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                            currentIndex += 1
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text("下一题")
                            .font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(style.primaryButtonForeground)
                    .padding(.horizontal, 22)
                    .frame(minHeight: LibraryAppearance.minimumControlHeight)
                    .background(style.accent, in: Capsule())
                    .shadow(color: style.accent.opacity(style.isDark ? 0.32 : 0.2), radius: 10, x: 0, y: 4)
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    isEditorFocused = false
                    StoryHaptics.selection()
                    atmospherePulse += 1
                    generateCustomOpening()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.subheadline.weight(.semibold))
                        Text("生成专属开场白")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(style.primaryButtonForeground)
                    .padding(.horizontal, 22)
                    .frame(minHeight: LibraryAppearance.minimumControlHeight)
                    .background(style.accent, in: Capsule())
                    .shadow(color: style.accent.opacity(style.isDark ? 0.36 : 0.22), radius: 12, x: 0, y: 4)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Data & Generation

    private func defaultAdaptiveQuestions(excerpt: String, chapterTitles: [String] = []) -> [StoryImmersiveOpeningGenerator.Question] {
        let genre = StoryImmersiveOpeningGenerator.inferWorldGenre(
            bookTitle: session.bookTitle,
            excerpt: excerpt,
            chapterTitles: chapterTitles
        )
        inferredGenre = genre
        return StoryImmersiveOpeningGenerator.adaptiveOfflineQuestions(
            for: genre,
            roleKind: session.roleKind,
            roleName: session.roleName
        )
    }

    private func loadQuestions() {
        let localFallback = defaultAdaptiveQuestions(excerpt: session.opening)
        guard let service = model.service else {
            questions = localFallback
            answers = Array(repeating: "", count: questions.count)
            return
        }
        let resolved: (config: StoryModelConfiguration, label: String)?
        if let onboarding = try? StoryModelVault.loadOnboardingConfiguration() {
            resolved = (onboarding, "入戏问答模型 · \(onboarding.model)")
        } else if let summary = try? StoryModelVault.loadSummaryConfiguration() {
            resolved = (summary, "摘要模型 · \(summary.model)")
        } else if let chat = try? StoryModelVault.load() {
            resolved = (chat, "主对话模型 · \(chat.model)")
        } else {
            resolved = nil
        }
        guard let (config, modelLabel) = resolved else {
            questionModelLabel = nil
            questions = localFallback
            answers = Array(repeating: "", count: questions.count)
            return
        }
        questionModelLabel = modelLabel
        isLoadingQuestions = true
        errorMessage = nil
        activeTask?.cancel()
        activeTask = Task { @MainActor in
            defer { isLoadingQuestions = false }
            do {
                guard let book = try await service.store.book(id: session.bookID) else {
                    questions = localFallback
                    answers = Array(repeating: "", count: questions.count)
                    return
                }
                let digest = try await service.storyBookContextDigest(for: book)
                guard !Task.isCancelled else { return }
                let genreFallback = defaultAdaptiveQuestions(excerpt: digest.excerpt, chapterTitles: digest.chapterTitles)
                let draft = try StoryImmersiveOpeningGenerator.prepareQuestionsDraft(
                    book: book,
                    excerpt: digest.excerpt,
                    chapterTitles: digest.chapterTitles,
                    roleKind: session.roleKind,
                    roleName: session.roleName,
                    configuration: config
                )
                let generated = try await StoryImmersiveOpeningGenerator.generateQuestions(draft)
                guard !Task.isCancelled else { return }
                questions = generated.isEmpty ? genreFallback : generated
                answers = Array(repeating: "", count: questions.count)
                currentIndex = 0
            } catch is CancellationError {
                return
            } catch {
                questions = localFallback
                answers = Array(repeating: "", count: questions.count)
                currentIndex = 0
            }
        }
    }

    private func buildCharacterProfile() -> StoryCharacterProfile? {
        var profile = session.profile ?? StoryCharacterProfile()
        var traits = profile.traits
        var records: [StoryCharacterQA] = []
        for (q, rawAnswer) in zip(questions, answers) {
            let answer = rawAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !answer.isEmpty else { continue }
            let dim = q.dimension?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !dim.isEmpty {
                traits[dim] = answer
            }
            records.append(StoryCharacterQA(dimension: dim, question: q.question, answer: answer))
        }
        guard !records.isEmpty || !traits.isEmpty else { return session.profile }
        if profile.worldGenre.isEmpty && inferredGenre != .general {
            profile.worldGenre = Self.genreDisplayTitle(inferredGenre)
        }
        profile.traits = traits
        profile.qaRecords = records
        return profile
    }

    private static func genreDisplayTitle(_ genre: StoryWorldGenre) -> String {
        switch genre {
        case .xianxia: return "修仙玄幻"
        case .wuxiaHistorical: return "古代武侠"
        case .urbanModern: return "都市现代"
        case .westernFantasy: return "西幻魔法"
        case .scifiCyber: return "科幻赛博"
        case .mysterySuspense: return "悬疑推理"
        case .general: return "通用叙事"
        }
    }

    private func generateCustomOpening() {
        guard let service = model.service else { return }
        isGeneratingOpening = true
        errorMessage = nil
        streamingPreview = ""
        activeTask?.cancel()

        let qaNotes = zip(questions, answers)
            .map { q, a in (q.question, a.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.1.isEmpty }
            .map { "\($0.0)：\($0.1)" }
            .joined(separator: "\n")

        let mergedPremise = [session.premise, qaNotes]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")
        let builtProfile = buildCharacterProfile()

        activeTask = Task { @MainActor in
            defer { isGeneratingOpening = false }
            do {
                let generatedText: String
                if let config = try? StoryModelVault.load() {
                    let presetVersion: StoryPresetVersion?
                    if let presetID = globalPresetID ?? session.presetID {
                        presetVersion = try? await service.store.storyPreset(id: presetID)
                    } else {
                        presetVersion = nil
                    }
                    let draft: StoryImmersiveOpeningGenerator.Draft
                    if let book = try? await service.store.book(id: session.bookID) {
                        draft = try StoryImmersiveOpeningGenerator.prepareOpeningDraft(
                            book: book,
                            excerpt: session.opening,
                            roleKind: session.roleKind,
                            roleName: session.roleName,
                            premise: mergedPremise,
                            profile: builtProfile,
                            configuration: config,
                            preset: presetVersion
                        )
                    } else {
                        var seeded = session
                        seeded.profile = builtProfile
                        draft = try StoryImmersiveOpeningGenerator.prepareOpeningDraft(
                            session: seeded,
                            configuration: config,
                            preset: presetVersion
                        )
                    }
                    generatedText = try await StoryImmersiveOpeningGenerator.generateOpening(draft) { partial in
                        await MainActor.run {
                            if !partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                streamingPreview = partial
                            }
                        }
                    }
                } else {
                    generatedText = StoryImmersiveOpeningGenerator.composeOfflineOpening(
                        excerpt: session.opening,
                        roleName: session.roleName,
                        premise: mergedPremise,
                        profile: builtProfile
                    )
                }
                guard !Task.isCancelled else { return }
                let updated = try await service.updateStoryOpening(
                    sessionID: session.id,
                    customOpening: generatedText,
                    profile: builtProfile
                )
                guard !Task.isCancelled else { return }
                onOpeningReady(updated)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = "生成开场白失败：\(error.localizedDescription)"
            }
        }
    }
}
