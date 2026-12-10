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
    @State private var hasAttemptedAutoOpening = false
    @State private var streamingPreview: String = ""
    @State private var errorMessage: String?
    @State private var activeTask: Task<Void, Never>?
    @State private var atmospherePulse = 0
    @State private var glowBreathing = false
    @State private var inferredGenre: StoryWorldGenre = .general
    @State private var questionModelLabel: String?
    @State private var loadedExcerpt: String = ""
    @State private var savedTemplates: [StoryCharacterCardTemplate] = []
    @State private var isPresentingTemplatePicker = false
    @State private var appliedTemplateProfile: StoryCharacterProfile?
    @State private var isAdvisorExpanded = false
    @State private var advisorStyleInput: String = ""
    @State private var isRunningAdvisor = false
    @State private var advisorSuggestion: StoryImmersiveOpeningGenerator.AdvisorSuggestion?
    @State private var advisorErrorMessage: String?
    @State private var advisorTask: Task<Void, Never>?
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

    private func answerParts() -> [String] {
        currentAnswerTrimmed
            .components(separatedBy: "；")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func isSuggestionSelected(_ chip: String) -> Bool {
        let target = chip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return false }
        return answerParts().contains(target) || currentAnswerTrimmed == target
    }

    private func toggleSuggestion(_ chip: String) {
        let target = chip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        var parts = answerParts()
        if let idx = parts.firstIndex(of: target) {
            parts.remove(at: idx)
        } else {
            parts.append(target)
        }
        currentAnswerBinding.wrappedValue = parts.joined(separator: "；")
        StoryHaptics.selection()
        atmospherePulse += 1
    }

    private func pickRandomSuggestion(from suggestions: [String]) {
        let candidates = suggestions
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !candidates.isEmpty else { return }
        let pool = candidates.filter { $0 != currentAnswerTrimmed }
        let picked = (pool.isEmpty ? candidates : pool).randomElement() ?? candidates[0]
        currentAnswerBinding.wrappedValue = picked
        StoryHaptics.selection()
        atmospherePulse += 1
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
                        } else if errorMessage != nil {
                            retryOpeningStage
                                .transition(.opacity)
                        } else if isLoadingQuestions && questions.isEmpty {
                            loadingQuestionsStage
                                .transition(.opacity)
                        } else if questions.indices.contains(currentIndex) {
                            questionStage(questions[currentIndex])
                                .id(currentIndex)
                                .transition(questionTransition)
                        } else {
                            generatingOpeningStage
                                .transition(.opacity)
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
            savedTemplates = (try? StoryCharacterCardStore.load()) ?? []
            if loadedExcerpt.isEmpty {
                loadedExcerpt = session.opening
            }
            inferredGenre = StoryImmersiveOpeningGenerator.inferWorldGenre(
                bookTitle: session.bookTitle,
                excerpt: session.opening,
                chapterTitles: []
            )
            if !hasAttemptedAutoOpening && !isGeneratingOpening {
                hasAttemptedAutoOpening = true
                generateCustomOpening()
            }
        }
        .onDisappear {
            activeTask?.cancel()
            activeTask = nil
            advisorTask?.cancel()
            advisorTask = nil
        }
        .sheet(isPresented: $isPresentingTemplatePicker) {
            let appAppearance = AppAppearance.restored(
                from: UserDefaults.standard.string(forKey: AppAppearance.storageKey) ?? ""
            )
            let sheetAppearance = LibraryAppearance(
                colorScheme: style.isDark ? .dark : .light,
                appAppearance: appAppearance
            )
            StoryCharacterCardTemplatePickerSheet(
                appearance: sheetAppearance,
                templates: savedTemplates,
                onSelect: { template in
                    applyCharacterTemplate(template)
                    isPresentingTemplatePicker = false
                },
                onDelete: { id in
                    try? StoryCharacterCardStore.delete(id: id)
                    savedTemplates = (try? StoryCharacterCardStore.load()) ?? []
                }
            )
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
                    Text("序幕编撰")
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
                activeTask = nil
                StoryHaptics.selection()
                onSkip()
            } label: {
                Text("跳过序幕直接开演")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.secondary)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(style.edge.opacity(0.65), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("跳过序幕直接开演，进入故事剧场")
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
                    HStack(spacing: 8) {
                        Text("灵感参考（点击多选组合）")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(style.secondary)
                        Spacer(minLength: 6)
                        Button {
                            pickRandomSuggestion(from: item.suggestions)
                        } label: {
                            HStack(spacing: 4) {
                                Text("🎲")
                                    .font(.caption2)
                                Text("随机手气")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(style.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(style.accentSoft.opacity(0.85), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.theater.onboarding.random")
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(item.suggestions, id: \.self) { chip in
                                let isSelected = isSuggestionSelected(chip)
                                Button {
                                    toggleSuggestion(chip)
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

            advisorInlineSection(for: item)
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

    private func advisorInlineSection(for item: StoryImmersiveOpeningGenerator.Question) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                StoryHaptics.selection()
                if reduceMotion {
                    isAdvisorExpanded.toggle()
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        isAdvisorExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "wand.and.stars")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(style.accent)
                        .accessibilityHidden(true)
                    Text("✨ 开局参谋（输入想要的感觉，AI 帮你想这题）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(style.accent)
                    Spacer(minLength: 4)
                    Image(systemName: isAdvisorExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(style.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(style.accentSoft.opacity(0.62), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("story.theater.onboarding.advisorToggle")

            if isAdvisorExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("如：谨慎但不憋屈的散修、毒舌护短的医修…", text: $advisorStyleInput)
                            .font(.caption)
                            .foregroundStyle(style.foreground)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(style.surface.opacity(0.9), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .accessibilityIdentifier("story.theater.onboarding.advisorInput")

                        Button {
                            requestAdvisorSuggestion(for: item)
                        } label: {
                            if isRunningAdvisor {
                                ProgressView()
                                    .tint(style.primaryButtonForeground)
                                    .scaleEffect(0.75)
                                    .frame(width: 68, height: 32)
                                    .background(style.accent, in: Capsule())
                            } else {
                                Text("参谋建议")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(style.primaryButtonForeground)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(style.accent, in: Capsule())
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isRunningAdvisor || advisorStyleInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .opacity(advisorStyleInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                        .accessibilityIdentifier("story.theater.onboarding.advisorRun")
                    }

                    if let advisorErrorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Text(advisorErrorMessage)
                                .font(.caption2)
                                .foregroundStyle(style.sealAccent)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button {
                                StoryHaptics.selection()
                                requestAdvisorSuggestion(for: item)
                            } label: {
                                Label("重试", systemImage: "arrow.clockwise")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(style.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(style.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(isRunningAdvisor)
                            .accessibilityIdentifier("story.theater.onboarding.advisorRetry")
                        }
                    }

                    if let suggestion = advisorSuggestion {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(suggestion.answer)
                                .font(.caption)
                                .foregroundStyle(style.foreground)
                                .fixedSize(horizontal: false, vertical: true)

                            Button {
                                currentAnswerBinding.wrappedValue = suggestion.answer
                                StoryHaptics.selection()
                                atmospherePulse += 1
                            } label: {
                                Label("一键填入回答", systemImage: "checkmark.circle.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(style.accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(style.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("story.theater.onboarding.advisorApply")

                            if !suggestion.alternatives.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(suggestion.alternatives, id: \.self) { alt in
                                            Button {
                                                toggleSuggestion(alt)
                                            } label: {
                                                Text(alt)
                                                    .font(.caption2.weight(.medium))
                                                    .foregroundStyle(style.accent)
                                                    .padding(.horizontal, 10)
                                                    .padding(.vertical, 5)
                                                    .background(style.surface.opacity(0.85), in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(style.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                }
                .padding(10)
                .background(style.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .transition(.opacity)
            }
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
                    Text("已载入角色建档与原著开篇，正在实时生成开场白")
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

    private var retryOpeningStage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(style.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("专属序幕编撰未完成")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(style.foreground)
                    Text("你可以重试生成专属开场白，或直接跳过序幕进入故事剧场。")
                        .font(.caption2)
                        .foregroundStyle(style.secondary)
                }
            }

            HStack(spacing: 10) {
                Button {
                    StoryHaptics.selection()
                    atmospherePulse += 1
                    generateCustomOpening()
                } label: {
                    Label("重试编撰序幕", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(style.primaryButtonForeground)
                        .padding(.horizontal, 18)
                        .frame(minHeight: LibraryAppearance.minimumControlHeight)
                        .background(style.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.theater.onboarding.retry")

                Button {
                    StoryHaptics.selection()
                    activeTask?.cancel()
                    activeTask = nil
                    onSkip()
                } label: {
                    Text("直接开演")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(style.foreground)
                        .padding(.horizontal, 16)
                        .frame(minHeight: LibraryAppearance.minimumControlHeight)
                        .background(style.subtleSurface, in: Capsule())
                }
                .buttonStyle(.plain)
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
                .strokeBorder(style.edge.opacity(0.6), lineWidth: 0.9)
                .allowsHitTesting(false)
        }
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
            Spacer(minLength: 4)
            if !isGeneratingOpening && !isLoadingQuestions && !questions.isEmpty {
                Button {
                    StoryHaptics.selection()
                    loadQuestions()
                } label: {
                    Label("重试提问", systemImage: "arrow.clockwise")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(style.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(style.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.theater.onboarding.retryQuestions")
            }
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
        return StoryImmersiveOpeningGenerator.foundationOfflineQuestions(
            for: genre,
            roleKind: session.roleKind,
            roleName: session.roleName
        )
    }

    private func applyCharacterTemplate(_ template: StoryCharacterCardTemplate) {
        let base = appliedTemplateProfile ?? session.profile ?? StoryCharacterProfile()
        let merged = template.applying(to: base)
        appliedTemplateProfile = merged
        var nextAnswers = answers
        while nextAnswers.count < questions.count { nextAnswers.append("") }
        for (idx, q) in questions.enumerated() {
            let dim = q.dimension?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if dim.contains("性别") || dim.contains("称谓") {
                if !merged.gender.isEmpty { nextAnswers[idx] = merged.gender }
            } else if dim.contains("身份") || dim.contains("来历") {
                let text = [merged.identity, merged.background].filter { !$0.isEmpty }.joined(separator: "；")
                if !text.isEmpty { nextAnswers[idx] = text }
            } else if dim.contains("性格") || dim.contains("腔调") {
                if !merged.personality.isEmpty { nextAnswers[idx] = merged.personality }
            } else if dim.contains("契机") || dim.contains("入场") {
                if !merged.entryHook.isEmpty { nextAnswers[idx] = merged.entryHook }
            }
        }
        answers = nextAnswers
        StoryHaptics.success()
        atmospherePulse += 1
    }

    private func requestAdvisorSuggestion(for item: StoryImmersiveOpeningGenerator.Question) {
        let vibe = advisorStyleInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vibe.isEmpty else { return }
        let config: StoryModelConfiguration? = (try? StoryModelVault.loadOnboardingConfiguration())
            ?? (try? StoryModelVault.loadSummaryConfiguration())
            ?? (try? StoryModelVault.load())
        guard let config else {
            advisorErrorMessage = "请先配置入戏问答、摘要或主对话模型后再使用开局参谋。"
            return
        }
        let excerpt = loadedExcerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? session.opening
            : loadedExcerpt
        let dimension = item.dimension?.trimmingCharacters(in: .whitespacesAndNewlines) ?? item.question
        isRunningAdvisor = true
        advisorErrorMessage = nil
        advisorSuggestion = nil
        advisorTask?.cancel()
        advisorTask = Task { @MainActor in
            defer {
                isRunningAdvisor = false
                advisorTask = nil
            }
            do {
                let traitSummary = (appliedTemplateProfile ?? session.profile)?.attributes?.enabled == true
                    ? ((appliedTemplateProfile ?? session.profile)?.attributes?.narrativeAnchorLines.joined(separator: "；") ?? "")
                    : ""
                let draft = try StoryImmersiveOpeningGenerator.prepareAdvisorDraft(
                    excerpt: excerpt,
                    dimension: dimension,
                    style: vibe,
                    configuration: config,
                    traitSummary: traitSummary
                )
                let result = try await StoryImmersiveOpeningGenerator.generateAdvisorSuggestion(draft)
                guard !Task.isCancelled else { return }
                advisorSuggestion = result
                StoryHaptics.success()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                advisorErrorMessage = "参谋建议生成失败：\(error.localizedDescription)"
            }
        }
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
                loadedExcerpt = digest.excerpt
                let genreFallback = defaultAdaptiveQuestions(excerpt: digest.excerpt, chapterTitles: digest.chapterTitles)
                let traitSummary = (appliedTemplateProfile ?? session.profile)?.attributes?.enabled == true
                    ? ((appliedTemplateProfile ?? session.profile)?.attributes?.narrativeAnchorLines.joined(separator: "；") ?? "")
                    : ""
                let draft = try StoryImmersiveOpeningGenerator.prepareQuestionsDraft(
                    book: book,
                    excerpt: digest.excerpt,
                    chapterTitles: digest.chapterTitles,
                    roleKind: session.roleKind,
                    roleName: session.roleName,
                    configuration: config,
                    foundation: true,
                    traitSummary: traitSummary
                )
                let generated = try await StoryImmersiveOpeningGenerator.generateQuestionsForUI(draft)
                guard !Task.isCancelled else { return }
                questions = generated.isEmpty ? genreFallback : generated
                answers = Array(repeating: "", count: questions.count)
                currentIndex = 0
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                questions = localFallback
                answers = Array(repeating: "", count: questions.count)
                currentIndex = 0
                errorMessage = "提问模型失败，已切换本地离线问题：\(StoryAuxiliaryModelFailure.safeMessage(for: error))"
            }
        }
    }

    private func buildCharacterProfile() -> StoryCharacterProfile? {
        var profile = appliedTemplateProfile ?? session.profile ?? StoryCharacterProfile()
        var traits = profile.traits
        var records: [StoryCharacterQA] = []
        var personalityParts: [String] = []
        for (q, rawAnswer) in zip(questions, answers) {
            let answer = rawAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !answer.isEmpty else { continue }
            let dim = q.dimension?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !dim.isEmpty {
                traits[dim] = answer
            }
            if dim.contains("身份") || dim.contains("来历") {
                profile.identity = answer
            } else if dim.contains("契机") || dim.contains("入场") || dim.contains("底线") || dim.contains("执念") {
                profile.entryHook = answer
            } else {
                personalityParts.append(dim.isEmpty ? answer : "\(dim)：\(answer)")
            }
            records.append(StoryCharacterQA(dimension: dim, question: q.question, answer: answer))
        }
        if !personalityParts.isEmpty {
            profile.personality = personalityParts.joined(separator: "；")
        }
        guard !records.isEmpty || !traits.isEmpty || appliedTemplateProfile != nil else { return session.profile }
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
                StoryCharacterAutoPortraitCoordinator.shared.enqueueAutoPortraits(
                    sessionID: updated.id,
                    protagonistName: updated.roleName,
                    profile: updated.profile,
                    worldGenre: inferredGenre
                )
                onOpeningReady(updated)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = "生成开场白失败：\(error.localizedDescription)"
            }
        }
    }
}
