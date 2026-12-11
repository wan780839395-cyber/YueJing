import Foundation
import ReaderDomain
import SwiftUI

/// Fullscreen prologue composition overlay presented when a new story session has no turns
/// and no custom opening yet. Streams a bespoke opening from the session's character profile
/// and canon excerpt, with immediate skip and retry controls.
@MainActor
struct StoryOnboardingOverlayView: View {
    let session: StorySession
    let model: LibraryViewModel
    let style: StoryResolvedStyle
    let globalPresetID: String?
    let onOpeningReady: (StorySession) -> Void
    let onSkip: () -> Void

    @State private var isGeneratingOpening = false
    @State private var hasAttemptedAutoOpening = false
    @State private var streamingPreview: String = ""
    @State private var errorMessage: String?
    @State private var activeTask: Task<Void, Never>?
    @State private var atmospherePulse = 0
    @State private var glowBreathing = false
    @State private var inferredGenre: StoryWorldGenre = .general

    var body: some View {
        ZStack {
            backdropLayer

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, LibraryAppearance.horizontalInset)
                    .padding(.top, 12)
                    .padding(.bottom, 10)

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if isGeneratingOpening {
                            generatingOpeningStage
                                .transition(.opacity)
                        } else if errorMessage != nil {
                            retryOpeningStage
                                .transition(.opacity)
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
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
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

    // MARK: - Top Bar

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
                    .background(style.surface.opacity(0.95), in: Capsule())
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

    // MARK: - Stages

    private var generatingOpeningStage: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                ProgressView()
                    .tint(style.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("正在为你编撰专属序幕…")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(style.foreground)
                    Text(streamingPreview.isEmpty ? "正在为你打磨人物小传与造型细节…" : "已载入角色建档与原著开篇，正在实时生成开场白")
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
        .background(
            style.surface.opacity(style.isDark ? 0.92 : 0.96),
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
        .background(
            style.surface.opacity(style.isDark ? 0.92 : 0.96),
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
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.sealSoft.opacity(0.85), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Opening Generation

    private func generateCustomOpening() {
        guard let service = model.service else { return }
        isGeneratingOpening = true
        errorMessage = nil
        streamingPreview = ""
        activeTask?.cancel()

        let trimmedPremise = session.premise.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = session.profile

        activeTask = Task { @MainActor in
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: "story.onboarding.opening")
            let startedAt = ProcessInfo.processInfo.systemUptime
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                isGeneratingOpening = false
            }
            do {
                let generatedText: String
                var updatedProfile = profile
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
                            premise: trimmedPremise,
                            profile: profile,
                            configuration: config,
                            preset: presetVersion
                        )
                    } else {
                        draft = try StoryImmersiveOpeningGenerator.prepareOpeningDraft(
                            session: session,
                            configuration: config,
                            preset: presetVersion
                        )
                    }
                    let openingResult = try await StoryImmersiveOpeningGenerator.generateOpeningWithDossier(draft) { partial in
                        await MainActor.run {
                            if !partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                streamingPreview = partial
                            }
                        }
                    }
                    generatedText = openingResult.opening
                    if let dossier = openingResult.polishedDossier, !dossier.isEmpty {
                        var nextProfile = updatedProfile ?? StoryCharacterProfile()
                        nextProfile.polishedDossier = dossier
                        updatedProfile = nextProfile
                    }
                } else {
                    generatedText = StoryImmersiveOpeningGenerator.composeOfflineOpening(
                        excerpt: session.opening,
                        roleName: session.roleName,
                        premise: trimmedPremise,
                        profile: profile
                    )
                }
                guard !Task.isCancelled else { return }
                let updated = try await service.updateStoryOpening(
                    sessionID: session.id,
                    customOpening: generatedText,
                    profile: updatedProfile
                )
                guard !Task.isCancelled else { return }
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordSuccess(sessionID: session.id, role: .opening, durationMs: durationMs)
                StoryCharacterAutoPortraitCoordinator.shared.enqueueAutoPortraits(
                    sessionID: updated.id,
                    protagonistName: updated.roleName,
                    profile: updated.profile,
                    worldGenre: inferredGenre
                )
                onOpeningReady(updated)
            } catch is CancellationError {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordCancelled(sessionID: session.id, role: .opening, durationMs: durationMs)
                return
            } catch {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordFailure(sessionID: session.id, role: .opening, error: error, durationMs: durationMs)
                StoryAuxiliaryModelNoticeCenter.shared.report(
                    StoryAuxiliaryModelFailure(
                        kind: .opening,
                        sessionID: session.id,
                        taskName: "序幕编撰",
                        modelName: nil,
                        error: error
                    )
                )
                errorMessage = "生成开场白失败：\(StoryAuxiliaryModelFailure.safeMessage(for: error))"
            }
        }
    }
}
