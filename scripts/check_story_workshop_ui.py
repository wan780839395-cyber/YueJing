"""Local source contracts only. No UI, device, user content or script execution."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "App"


def source(component):
    return (APP / "Story" / f"Story{component}.swift").read_text(encoding="utf-8")


def section(component, start, end):
    text = source(component)
    return text[text.index(start):text.index(end, text.index(start) + len(start))]


class WorkshopUI(unittest.TestCase):
    def test_import_and_edit_cannot_restore_a_disabled_global_preset(self):
        raw = source("PresetWorkshopView")
        self.assertIn("disabled: globalPresetDisabled", raw)
        self.assertIn("pickAction: pickActionFor(version.summary)", raw)
        self.assertIn("story.preset.detail.pick", raw)
        self.assertIn("story.preset.enable.", raw)
        activation = section("PresetWorkshopView", "private func setGlobalPreset(", "private func pickActionFor(")
        self.assertIn("globalPresetDisabled = summary == nil", activation)
        self.assertIn("globalPresetID = summary?.id", activation)
        loading = section("PresetWorkshopView", "private func triggerImportPreset(", "private func confirmDeletePreset(")
        self.assertIn("service.importStoryPreset", loading)
        self.assertIn("private func applyUpdatedVersion", loading)
        for forbidden in ("globalPresetID =", "globalPresetDisabled =", "UserDefaults.standard.set", "setGlobalPreset("):
            self.assertNotIn(forbidden, loading)

    def test_diagnostics_do_not_compile_regexes_in_the_view_body(self):
        inspector, root = source("PresetWorkshopView").split("private struct StoryPresetDiagnosticsCard:", 1)
        # Denial stops processing, but all rule switches remain inspectable.
        self.assertIn("StoryPresetRegexInspector(rules: version.regexRules", inspector)
        self.assertIn(".task(id: input)", root)
        self.assertIn("rules: version.activePresetRegexRules", root)
        self.assertIn("entries: version.entries", root)
        self.assertEqual(root.count("StoryPresetDiagnostics.diagnose("), 1)
        self.assertLess(root.index("private nonisolated static func analyze"), root.index("StoryPresetDiagnostics.diagnose("))
        self.assertLess(root.index("let report = await Self.analyze"), root.index("guard !Task.isCancelled else"))
        self.assertLess(root.index("guard !Task.isCancelled else"), root.index("analyzed = (input, report)"))
        panel = source("PresetDependencyPanel")
        self.assertIn("guard failed || inspected != input || report == nil else { return }", panel)
        self.assertLess(panel.index("let value = try await Report.analyze("), panel.index("try Task.checkCancellation()"))
        self.assertLess(panel.index("try Task.checkCancellation()"), panel.index("inspected = input"))
        for block in [root, panel]:
            for marker in [".opacity(updating ? 0 : 1)", ".allowsHitTesting(!updating)",
                           ".accessibilityHidden(updating)", ".overlay(alignment: .topLeading)"]:
                self.assertIn(marker, block)
        self.assertIn("StoryPresetTriggerProbe(", panel)

    def test_world_book_has_one_filter_pass_and_accessible_scope_controls(self):
        raw = section("WorldBookManagerSheet", "private var filteredEntries:", "private func loadEntries()")
        self.assertEqual(raw.count("filteredEntries"), 2)  # declaration and one read
        for marker in ("LazyVStack", "entry.applies(to:", "entry.groupName?", "scopePickerBar", "searchBar",
                       "dynamicTypeSize.isAccessibilitySize", "StoryWorldBookScanPanel(", "StoryWorldBookExportButton(",
                       "story.worldbook.distill.open", "story.worldBook.scopePicker"):
            self.assertIn(marker, raw)
        row = section("WorldBookManagerSheet", "private struct StoryWorldBookEntryRow:", "private struct StoryWorldBookEntryEditorSheet:")
        for marker in ("entry.content", "onToggleEnabled", "onDelete", "onEdit", "ownerLabel", "sourceLabel", "showingFullText"):
            self.assertIn(marker, row)

    def test_all_install_paths_and_activation_controls_survive(self):
        raw = section("TavernWorkshopView", "struct StoryPluginListView:", "struct StoryXiaoBaiXSettingsView:")
        for action in ("importJson", "localPackage", "installUrl", "mapScript", "library", "universalHost",
                       "imported.panel.", "imported.button."):
            self.assertIn("story.tavern.plugins." + action, raw)
        for review in ("TavernPackageReview", "TavernJSONReview", "TavernLibraryReview", "PluginRollbackReview"):
            self.assertIn("Story" + review + "(", raw)
            self.assertIn("StoryWorkshopReviewList", source(review))
            self.assertIn("StoryWorkshopSourceText", source(review))
        self.assertIn("toggleImportedPlugin(id: plugin.id", raw)
        self.assertIn(".disabled(!plugin.enabled)", raw)

    def test_large_sources_open_as_plain_text_only_on_demand(self):
        view = source("WorkshopSourceText")
        for marker in ("private nonisolated static func read(", ".task(id: source)",
                       "view.isEditable = false", "view.dataDetectorTypes = []",
                       "view.adjustsFontForContentSizeCategory = true", "showingReplace: false"):
            self.assertIn(marker, view)
        self.assertNotIn("String(data:", source("TavernPackageReview"))
        update, configure = view.split("func updateUIView(", 1)[1].split("private func configure(", 1)
        self.assertNotIn("view.text =", update)
        self.assertIn("configure(view, context.coordinator)", update)
        self.assertEqual(view.count("view.text = "), 1)
        changed = configure.split("if cache.text?.utf8.elementsEqual(text.utf8) != true {", 1)[1].split("}", 1)[0]
        self.assertIn("cache.text = text", changed)
        self.assertIn("view.text = text", changed)
        review = section("TavernLibraryReview", ".task(id: file.id)", "private func save()")
        for operation in ("name = StoryTavernLibrary.suggestedName", "style = file.url", "StoryTavernLibrary.File.read"):
            self.assertLess(review.index("guard source == nil"), review.index(operation))
        for forbidden in ("WKWebView", "evaluateJavaScript", "URLSession", "JSContext(", "UIPasteboard"):
            self.assertNotIn(forbidden, view)

    def test_static_pack_choice_changes_discard_the_review_and_keep_independent_destinations(self):
        raw = source("CharacterCardPackView")
        choice = section("CharacterCardPackView", ".onChange(of: selection)", ".onChange(of: reviewed)")
        self.assertIn("reviewed = false", choice)
        self.assertIn("clearBuild()", choice)
        for marker in ("!reviewed || !selection.hasChanges", "StoryWorkshopSourceText", "saveNewVersion(output)",
                       "story.card.pack.prepare", "story.card.pack.save", "story.card.pack.export"):
            self.assertIn(marker, raw)

    def test_targeted_motion_and_large_type_fallback(self):
        self.assertIn("accessibilityReduceMotion", (APP / "YueInteraction.swift").read_text(encoding="utf-8"))
        metrics = source("WorkshopMetrics")
        self.assertIn("ViewThatFits(in: .horizontal)", metrics)
        self.assertIn(".accessibilityValue(", metrics)
        for component in ("WorkshopMetrics", "WorkshopReviewList", "WorkshopInstallLabel", "WorkshopSourceText"):
            raw = source(component)
            for forbidden in ("@Observable", "contentTransition(.numericText", ".sensoryFeedback(", ".bouncy",
                              "PhaseAnimator", ".scrollTransition(", ".symbolEffect("):
                self.assertNotIn(forbidden, raw)


if __name__ == "__main__":
    unittest.main(verbosity=2)
