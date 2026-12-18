"""Synthetic local filesystem and Swift wiring checks. No app, credentials or image service are used."""

import json
import os
from pathlib import Path
import re
import shutil
import tempfile
import unittest
import uuid


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "App" / "Story"
DOMAIN = ROOT / "Sources" / "ReaderDomain"
TEST = ROOT / "Tests" / "ReaderDomainTests" / "StoryImageGalleryTests.swift"
ARCHIVE = (DOMAIN / "StoryImageGalleryArchive.swift").read_text(encoding="utf8")
GALLERY = (APP / "StoryImageGalleryStore.swift").read_text(encoding="utf8")
CARDS = (APP / "StoryHTMLBlockWebView.swift").read_text(encoding="utf8")
VARIANTS = (APP / "StoryImageVariants.swift").read_text(encoding="utf8")
SHOT = (DOMAIN / "StoryCinemaShot.swift").read_text(encoding="utf8")
DIRECTOR = (DOMAIN / "StoryIllustrationDirector.swift").read_text(encoding="utf8")
GUIDANCE = (DOMAIN / "StorySceneBrief.swift").read_text(encoding="utf8")
RETAKES = (APP / "StoryCinemaRetakeSheet.swift").read_text(encoding="utf8")
EVIDENCE = (APP / "StoryCinemaEvidenceView.swift").read_text(encoding="utf8")
DIRECT = (DOMAIN / "StoryDirectCinema.swift").read_text(encoding="utf8")


class ImageGalleryOffline(unittest.TestCase):
    def fixture(self):
        temporary = tempfile.TemporaryDirectory(dir=ROOT, prefix=".image-gallery-fixture-")
        self.addCleanup(temporary.cleanup)
        return Path(temporary.name)

    def test_legacy_fixture_schema_and_index_only_exchange(self):
        folder = self.fixture()
        raw = re.search(r'let legacy = """(.*?)"""', TEST.read_text(encoding="utf8"), re.S)[1]
        key = str(uuid.uuid4()).upper()
        document = json.loads(raw.replace(r"\(id.uuidString)", key).replace(r"\(file)", key + ".jpg"))
        self.assertEqual(set(document[0]), {"id", "fileName", "prompt", "updatedAt"})
        first = folder / document[0]["fileName"]
        first.write_bytes(b"previous")
        second = folder / (str(uuid.uuid4()).upper() + ".image")
        second.write_bytes(b"next")
        document[0]["selected"] = False
        document.insert(0, dict(document[0], id=second.stem, fileName=second.name, selected=True))
        index = folder / "index.json"
        index.write_text(json.dumps(document), encoding="utf8")
        before = [(p.stat().st_mtime_ns, p.read_bytes()) for p in [first, second]]
        document[0]["selected"], document[1]["selected"] = False, True
        staged = folder / "next.json"
        staged.write_text(json.dumps(document), encoding="utf8")
        os.replace(staged, index)
        restored = json.loads(index.read_text(encoding="utf8"))
        self.assertEqual([row["id"] for row in restored if row["selected"]], [key])
        self.assertEqual([(p.stat().st_mtime_ns, p.read_bytes()) for p in [first, second]], before)

    def test_local_fork_link_copy_and_source_removal(self):
        root = self.fixture()
        original = root / "source.image"
        original.write_bytes(b"immutable fixture")
        staging = root / "staging"
        staging.mkdir()
        os.link(original, staging / "linked.image")
        shutil.copyfile(original, staging / "copied.image")
        child = root / "child"
        staging.rename(child)
        original.unlink()
        for name in ["linked.image", "copied.image"]:
            self.assertEqual((child / name).read_bytes(), b"immutable fixture")

    def test_source_and_branch_wiring(self):
        theater = (APP / "StorySessionTheaterView.swift").read_text(encoding="utf8")
        for marker in ["StoryIllustrationSource(turn: turn", "StoryIllustrationSource(opening: customOpening"]:
            self.assertIn(marker, theater)
        store = (DOMAIN / "LibraryStore.swift").read_text(encoding="utf8")
        fork = store.split("func forkStory(", 1)[1].split("return fork", 1)[0]
        self.assertLess(fork.index("StoryImageGalleryArchive.fork("), fork.index("queue.write"))
        self.assertIn("StoryImageGalleryArchive.clear(sessionID: child)", fork)
        self.assertIn("StoryImageGalleryArchive.clear(sessionID: id)", store)
        for marker in ["number <= sequence", "try fm.linkItem", "try fm.copyItem", "try fm.moveItem",
                       "deleted.insert(folder)", "throw Failure.deletedSession", "isSymbolicLink",
                       "allowed.contains(record.fileName)", "ids.insert(record.id).inserted"]:
            self.assertIn(marker, ARCHIVE)
        selection = ARCHIVE.split("public static func select(", 1)[1].split("public static func fork(", 1)[0]
        self.assertIn("try write(records, into: folder)", selection)
        self.assertNotIn("image.write", selection)
        self.assertNotIn("StoryTurnRows", ARCHIVE + VARIANTS + GALLERY)

    def test_gallery_and_inline_paths(self):
        self.assertNotIn("class StoryGeneratedImageGalleryStore", CARDS)
        for marker in ["StoryGalleryVersionImage(", "StoryImageVariantStrip(", "StoryImageBatchButton(",
                       "sessionID: sessionID, scene: scene", "scene: scene, prompt: targetPrompt"]:
            self.assertIn(marker, CARDS)
        # Inline and gallery redraws share a single generation path so they cannot diverge
        # in their body versions, permission checks, scheduler, cancellation or receipts.
        inline = CARDS.split("struct StoryInlineImageCard:", 1)[1].split("struct StoryImageGallerySheet:", 1)[0]
        detail = CARDS.split("struct StoryGalleryDetailSheet:", 1)[1].split("struct StoryInlineImageGuidanceSettingsCard:", 1)[0]
        for caller in [inline, detail]:
            self.assertIn(".enqueueManagedGeneration(", caller)
            self.assertIn("StoryCinemaRetakeSheet(", caller)
            self.assertNotIn("StoryImageGenerator.generate", caller)
        self.assertIn("existingGalleryItemID: item.id", detail)
        self.assertIn("existingGalleryItemID: galleryItemID", inline)
        self.assertIn("automatic: !forceRestart", inline)
        for marker in ["StoryImageGalleryArchive.select(", "StoryImageGalleryArchive.append(",
                       "StoryCinemaShot.render(", "self.append(render.imageData", "take: render.take",
                       "item.record.isSelected", "origin.contentDigest == source.contentDigest", "old < current",
                       "for _ in 0..<count", "await self.io.isDeleted", "try Task.checkCancellation()",
                       "number < sequence", "runID", "generation > (appliedVersions"]:
            self.assertIn(marker, GALLERY)
        self.assertNotIn("StoryImageGenerator.generate", VARIANTS)
        self.assertIn("try await gallery.select(item)", VARIANTS)
        self.assertIn('openAccessibilityID: "story.imageGallery.detail.open"', VARIANTS)
        self.assertEqual(TEST.read_text(encoding="utf8").count("@Test func "), 6)

    def test_camera_reference_permissions_and_take_receipts(self):
        for marker in ["StorySceneContinuity.shot(", "StorySceneContinuity.moments(", "offset: retake.offset",
                       "StoryCharacterVisualStore.resolveSceneVisualContext(", "resolved.consistency.prompt",
                       "StoryInlineImageGuidance.sendReferenceImages(", "person.portraitReferencePath",
                       "StoryImageGenerator.generateDetailed(", "referenceImagePaths: prepared.paths",
                       "referenceLabels: prepared.labels", "preflight:", "delivery.submittedPrompt",
                       "delivery.referenceReceipt", "label(for: person.name, language: language)"]:
            self.assertIn(marker, SHOT)
        self.assertNotIn("allowTextFallback: true", SHOT)
        self.assertNotIn("prefix(2)", SHOT)
        self.assertIn("if canReference {", SHOT)
        guard = SHOT.split("if canReference {", 1)[1].split("if StoryInlineImageGuidance.mode", 1)[0]
        self.assertIn("paths.append(priorSetting)", guard)
        self.assertIn("paths.append(valid)", guard)
        self.assertIn("bodyIdentity != nil", guard)
        self.assertIn("!changedBody", guard)
        self.assertIn("styleReference: row.styleReference", ARCHIVE)
        self.assertIn("origin.contentDigest == destination.contentDigest", ARCHIVE)
        self.assertIn("StoryImageGalleryArchive.styleReferencePath", SHOT)
        self.assertIn("take: row.take", ARCHIVE)
        self.assertIn("imageIndex: scene.imageIndex", ARCHIVE)
        # Both entry points must expose the saved take, including the actual
        # receipt. Layout and nesting within the shared component can change.
        for view, prompt in [(VARIANTS, "submitted: item.prompt"), (CARDS, "submitted: submitted")]:
            self.assertIn("StoryCinemaEvidenceView(", view)
            self.assertIn(prompt, view)
        self.assertIn("StoryCinemaReceiptLine(take: take", EVIDENCE)
        self.assertIn("take.receipt.summary", RETAKES)
        self.assertIn("take.receipt.sent", RETAKES)
        self.assertIn("take.labels.enumerated()", RETAKES)
        self.assertIn("evidence.excerpt(in: submitted)", EVIDENCE)
        self.assertIn("story.cinema.correctShot", EVIDENCE)
        self.assertIn("StoryCinemaRetakeMenu(", VARIANTS)
        self.assertIn("StoryCinemaReferencePurpose.allCases", RETAKES)
        self.assertIn("StoryPortraitFiles.renderPhoto(", RETAKES)
        self.assertIn("StoryCinemaFrame.moments(", RETAKES)
        self.assertIn("choices?.adjacent(to: originalOffset)", RETAKES)
        self.assertIn("StoryPeople.uniqueIndex(name:", SHOT)
        self.assertIn("!assigned.contains(person.id)", SHOT)
        self.assertIn("generationStatuses[key] = .cancelled", GALLERY)
        self.assertIn("sequentialTail[sessionID]", GALLERY)

    def test_direct_prose_is_composed_once_below_both_callers(self):
        self.assertIn("StoryDirectCinema.resolve(", SHOT)
        self.assertIn("store.directCinemaPage(", SHOT)
        self.assertIn("display: display", GALLERY)
        self.assertIn("display: cinemaDisplay", CARDS)
        self.assertIn("source.identifies(current)", DIRECT)
        self.assertIn("source.contentDigest == current.contentDigest", DIRECT)
        self.assertIn("StoryInlineImageGuidance.directTag(", DIRECT)
        self.assertIn("StoryShotOrder(", DIRECT)
        self.assertNotIn("StoryModelTransport", DIRECT + SHOT)
        self.assertNotIn("StoryImageGenerator.generate", DIRECT + EVIDENCE)
        self.assertEqual(SHOT.count("StoryImageGenerator.generateDetailed("), 1)
        self.assertNotIn("StoryCinemaScope", GUIDANCE)
        self.assertIn("submitted: delivery.submittedPrompt", SHOT)
        self.assertIn("StoryCinemaEvidence?", SHOT)
        self.assertIn("StoryCinemaScope.load() != direct.scope", SHOT)

    def test_direct_selection_precedes_any_model_lookup(self):
        region = DIRECTOR.split("private static func direct(", 1)[1].split("public static func skipReason", 1)[0]
        local, professional = region.split("let configuration = try resolveModel()", 1)
        self.assertIn("try plan.directImage(", local)
        self.assertNotIn("StoryModelTransport", local)
        self.assertIn("StoryTaskScheduler.shared.run(.director", professional)
        self.assertIn("StoryModelTransport.complete(", professional)
        self.assertIn("requireDirectApproval: automatic", professional)
        self.assertIn("storyIllustrationContext(", professional)
        self.assertNotIn(".storyTurns(", professional)
        self.assertIn("current.credentialScope == expected.credentialScope", DIRECTOR)
        self.assertIn("planned != current", DIRECTOR)
        self.assertIn("usesPostProcessing", GUIDANCE)
        for token in ("f/1.4", "visible hand action", "torso angle", "one or two named subjects"):
            self.assertNotIn(token, DIRECTOR + GUIDANCE)
        self.assertNotIn("StoryImageGenerator.generate", DIRECTOR)

    def test_remapped_source_identity_and_failure_cleanup(self):
        store = (DOMAIN / "LibraryStore.swift").read_text(encoding="utf8")
        self.assertIn("where slot.reply", store)
        self.assertIn("remapped[slot.turn.sequence]", store)
        self.assertIn("through: sequence, remapped: remapped", store)
        for token in ["remapped: [Int: Int] = [:]", "Set(remapped.values).count == remapped.count",
                      "$0.key > sequence && $0.value > sequence", "remapped[location.sequence]",
                      "sourceSequence: row.sourceSequence ?? location.sequence",
                      "source: location.atSequence(number)", "previousImageID: row.previousImageID.flatMap"]:
            self.assertIn(token, ARCHIVE)
        self.assertIn("sourceSceneLabel", VARIANTS)
        self.assertIn("try? fm.removeItem(at: staging)", ARCHIVE)
        root = self.fixture()
        original = root / "original.image"
        original.write_bytes(b"immutable parent")
        with self.assertRaises(FileNotFoundError), tempfile.TemporaryDirectory(dir=root) as staging:
            os.link(original, Path(staging) / "version.image")
            shutil.copyfile(root / "absent.image", Path(staging) / "absent.image")
        self.assertEqual(list(root.iterdir()), [original])
        self.assertEqual(original.read_bytes(), b"immutable parent")


if __name__ == "__main__":
    unittest.main(verbosity=2)
