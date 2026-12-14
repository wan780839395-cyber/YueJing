"""Offline wiring checks. Swift execution and image quality require separate evidence."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "App" / "Story"
DOMAIN = ROOT / "Sources" / "ReaderDomain"


def source(folder, name):
    return (folder / (name + ".swift")).read_text(encoding="utf8")


STATE = source(DOMAIN, "StoryPortraitState")
STORE = source(DOMAIN, "StoryCharacterVisualSheet")
WIRE = source(DOMAIN, "StoryImageGeneration")
COORDINATOR = source(APP, "StoryPortraitCoordinator")
STATUS = source(APP, "StoryPortraitStatus")
STUDIO = source(APP, "StoryPortraitStudioSheet")
THEATER = source(APP, "StorySessionTheaterView")


def region(code, start, end):
    begin = code.index(start)
    return code[begin:code.index(end, begin + len(start))]


class PortraitWiring(unittest.TestCase):
    def test_local_editors_never_bypass_the_shared_studio(self):
        sources = {p.name: p.read_text(encoding="utf8") for p in APP.glob("*.swift")}
        calls = {name for name, code in sources.items() if "StoryImageGenerator.generateCharacterPortrait(" in code}
        self.assertEqual(calls, {"StoryPortraitCoordinator.swift"})
        for name in ["StoryGameplayEnhancementSheets.swift", "StoryPeopleSheet.swift", "StoryTheaterFloatingHub.swift"]:
            self.assertIn("StoryPortraitStudioSheet(", sources[name])
            self.assertNotRegex(sources[name], r"\.\s*referenceImagePath\b")
        for action in [".redesign", ".retainIdentity", ".restyle", ".restore(", ".adoptCandidate", ".lock("]:
            self.assertIn(action, STUDIO)
        self.assertIn("StoryPortraitFiles.renderPhoto(", STUDIO)
        self.assertIn("StoryImageGenerator.importPortraitCandidate(", STUDIO)

    def test_independent_settings_mode_changes_and_pending_recovery(self):
        for scope in ["StoryModelConfigSheet", "StorySettingsHierarchyViews"]:
            self.assertIn("StoryPortraitAutoToggle()", source(APP, scope))
        self.assertIn("setAutoPortraitEnabled", STATUS)
        self.assertIn("StoryImageRuntimeSettings.didChange", STATUS)
        self.assertIn("coordinator.resumePending(", STATUS)
        self.assertIn("StoryPortraitBodyNotice(", THEATER)
        self.assertIn("setPureTavern(", THEATER)
        listener = region(COORDINATOR, "publisher(for: StoryCharacterVisualStore.peopleDidChange)", "var activeSessionID:")
        self.assertIn('note.userInfo?["portraitIDs"] as? Set<UUID>', listener)
        self.assertIn("changedIDs: event.1", listener)
        self.assertNotIn("StoryCharacterVisualStore.peopleDidChange", THEATER)
        self.assertIn("targetIDs: restoringConfiguration ? nil : targets", COORDINATOR)
        context = region(THEATER, "private func refreshPortraitContext(", "private func syncStateAnchorDrafts(")
        self.assertNotIn("restoringConfiguration: true", context)
        self.assertNotIn("changedIDs:", context)
        self.assertIn("queue.enqueue(candidates)", COORDINATOR)
        self.assertIn("!effectiveSession.isPureTavern", THEATER)
        prepare = region(COORDINATOR, "static func prepare(", "static func portraitStyle(")
        self.assertLess(prepare.index("prepareFirstPortraits("), prepare.index("StoryImageModelVault.load()"))
        self.assertIn(".isPureTavern", prepare)
        self.assertNotIn("autoGenerateEnabled(", COORDINATOR)
        for scope in ["StoryLaunchView", "StoryOnboardingOverlayView"]:
            self.assertIn("openingSession:", source(APP, scope))

    def test_first_intent_is_distinct_from_a_changed_appearance(self):
        rule = region(STATE, "var canStartFirstPortrait:", "\n    }")
        for gate in ["dossier.isKnown", "bodyIdentity == nil", "portraitDisplayPath == nil",
                     "portraitCandidate == nil", "lastPortraitFingerprint == nil", ".pending"]:
            self.assertIn(gate, rule)
        self.assertNotIn("majorPortraitFingerprint(", rule)
        # Only replace an unsent first request when the underlying profile changed.
        revision = region(STATE, "func replacesQueuedPortrait(", "\n    }")
        for guard in ["id == queued.id", "canStartFirstPortrait", "isActivePortraitOwner(",
                      "portrait.firstRequest == .pending", "queued.portrait.firstRequest == .pending",
                      "portrait.pendingSessionID == sessionID", "queued.portrait.pendingSessionID == sessionID"]:
            self.assertIn(guard, revision)
        self.assertIn("!= queued.majorPortraitFingerprint(", revision)
        self.assertIn("latest.replacesQueuedPortrait(", COORDINATOR)
        first = region(STORE, "private static func validateFirstPortrait(", "\n    }")
        self.assertIn("current.portrait.firstRequest == .pending", first)
        self.assertIn("!firstSubmissions(", first)
        self.assertIn("current.replacesQueuedPortrait(", first)
        self.assertIn("throw StoryPortraitIssue.stale", first)
        for gate in ["static func beginPortrait(", "static func checkPortraitAdmission(", "static func willSendPortrait("]:
            locked = region(STORE, gate, "\n    }")
            self.assertLess(locked.index("try lock.withLock"), locked.index("try validateFirstPortrait("))
        self.assertIn("current.portraitRequiresApproval", STORE)
        self.assertIn("current.referenceImagePath == sheet.referenceImagePath", STORE)
        self.assertIn("validatePortrait(", region(STORE, "static func finishPortrait(", "static func failPortrait("))
        self.assertIn("invalidatePortraitsLocked(", region(STORE, "static func restoreAfterStoryEdit(", "static func snapshot("))
        for path in ["func save(_ sheets:", "func restoreAfterStoryEdit(", "func clone(from source:"]:
            self.assertIn("restoringPortraits(", region(STORE, path, "\n    }"))

    def test_metered_submission_checks_permission_after_queueing(self):
        submit = region(WIRE, "func submitImage<", "private static func perform<")
        self.assertLess(submit.index("scheduler.runPersisting("), submit.index("limiter.run("))
        self.assertLess(submit.index("limiter.run("), submit.index("try await save("))
        send = region(WIRE, "func post(attach:", "@Sendable func label(")
        self.assertIn("submitImage(", send)
        self.assertLess(send.index("let work:"), send.index("loadReferenceImageData("))
        self.assertIn("admissionCheck", send)
        self.assertLess(send.index("try beforeSend?()"), send.index("send(request)"))
        portrait = region(WIRE, "func generateCharacterPortrait(", "func importPortraitCandidate(")
        for hook in ["checkPortraitAdmission(", "willSendPortrait(", "if method.usesReference",
                     "allowTextFallback: !automatic", "!automatic && allowSizeFallback"]:
            self.assertIn(hook, portrait)
        self.assertNotIn("sheet.referenceImagePath", portrait)
        self.assertIn("StoryInlineImageGuidance.sendReferenceImages(", portrait)
        self.assertIn("try checkReferences()", region(portrait, "admissionCheck:", "willSendPortrait("))
        for gate in ["static func checkPortraitAdmission(", "static func willSendPortrait("]:
            self.assertIn("autoPortraitAllowed(", region(STORE, gate, "try lock.withLock"))
        self.assertIn("guard allowTextFallback else", WIRE)
        self.assertNotIn("prefix(2)", WIRE)
        self.assertRegex(WIRE, r"referenceImageData\s*\+\s*loadReferenceImageData\(from: referenceImagePaths\)")
        self.assertIn("referenceLabels.count == requested", WIRE)

    def test_immutable_publication_and_nonblocking_body_decision(self):
        publication = region(WIRE, "private static func publishPortrait(", "private static func imageFormat(")
        self.assertLess(publication.index("UUID().uuidString"), publication.index("data.write("))
        self.assertLess(publication.index("data.write("), publication.index("finishPortrait("))
        self.assertIn("removeItem(at: url)", publication)
        notice = STATUS.split("struct StoryPortraitBodyNotice:", 1)[1]
        self.assertIn(".offered", notice)
        self.assertIn(".approve", notice)
        self.assertIn(".decline", notice)
        approval = region(COORDINATOR, "func drawApprovedBody(", "@discardableResult")
        self.assertIn("sheet.portraitDecision != .approved", approval)
        self.assertIn("approvingBody: true", approval)
        submit = region(COORDINATOR, "    @discardableResult\n    func draw(", "func clearFailure(")
        self.assertLess(submit.index("active[key] = Active"), submit.index("update(.approve"))
        self.assertLess(submit.index("subject.portraitDecision == .approved"), submit.index("await StoryPortraitWork.draw("))
        self.assertIn("sourceCheck: checkOwner", COORDINATOR)
        self.assertIn("sourceCheck: sourceCheck", WIRE)
        self.assertIn("checkPortraitOwner", notice)
        self.assertIn("drawApprovedBody(", STUDIO)
        self.assertIn("method: .redesign, asCandidate: false", approval)
        self.assertEqual(approval.count("await draw("), 1)
        self.assertIn("!sheet.isFirstPortraitForNewBody", WIRE)
        self.assertNotIn("drawApprovedBody(", region(notice, "private func refresh(", "private func answer("))
        self.assertNotIn("generateCharacterPortrait(", notice)
        self.assertNotRegex(notice, r"\.(?:alert|confirmationDialog)\(")
        self.assertNotIn("referenceImagePath", source(DOMAIN, "StoryCinemaShot").replace("referenceImagePaths", ""))
        self.assertIn("person.portraitReferencePath", source(DOMAIN, "StoryCinemaShot"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
