"""Local, synthetic structural checks. No user files, WebKit, model, JS or Swift execution."""
import itertools
import json
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
DOMAIN = ROOT / "Sources" / "ReaderDomain"
APP = ROOT / "App" / "Story"
TESTS = ROOT / "Tests" / "ReaderDomainTests"


def source(folder, name):
    return (folder / (name + ".swift")).read_text(encoding="utf8")


REPORT = source(DOMAIN, "StoryPresetDependencies")
SCAN = source(DOMAIN, "StoryPresetScriptScan")
PROBE = source(DOMAIN, "StoryPresetExecution")
BROWSER = source(APP, "StoryTavernBrowserRuntime")
PANEL = source(APP, "StoryPresetDependencyPanel")
FIXTURES = source(TESTS, "StoryPresetDependencyTests")


class PresetDependencyChecks(unittest.TestCase):
    def test_projection_contains_no_execution_or_installation(self):
        text = REPORT + SCAN + PANEL
        for key in ["JSContext", "evaluateScript", "evaluateJavaScript", "WKWebView", "URLSession",
                    "StoryModelVault", "StoryModelTransport", "sourceDocument", "StoryTavernScriptRuntime.run",
                    "StoryTavernScriptState.load", "StoryTavernRemoteInstaller.install"]:
            self.assertNotIn(key, text)
        self.assertIn("StoryTavernRemoteInstaller.rewriteHostImports(in:", text)
        self.assertIn("Task.checkCancellation()", text)

    def test_synthetic_data_includes_gated_routes(self):
        fixture = re.search(r'private let sample = #"""(.*?)"""#', FIXTURES, re.S).group(1)
        data = json.loads(fixture)
        tasks = data["prompt_order"][0]["xiaobai_ext"]["scheduledTasks"]
        self.assertEqual(len(tasks), 6)
        self.assertIn("api", tasks[0]["x"]["LittleWhiteBox"])
        self.assertTrue(tasks[1]["buttonActivated"])
        self.assertTrue(tasks[2]["x"]["presetStart"])
        sp = data["extensions"]["SPreset"]
        self.assertTrue(sp["ToolBindings"]["A"]["code"] and sp["ToolBindings"]["A"]["form"])
        self.assertFalse(sp["OutputPreprocessing"]["consumeToolCalls"])
        self.assertEqual(len(data["extensions"]["regex_scripts"]), 3)
        # Check the registered cases and the specific behaviours owned here.
        # Adding a privacy regression should not break the dependency scan.
        from task3_test_inventory import FILES
        self.assertCountEqual(re.findall(r"@Test\s+func\s+(\w+)", FIXTURES),
                              FILES["ReaderDomainTests/StoryPresetDependencyTests.swift"].split())
        for name in ["configCopiesAreRemovedFromDormantAndActivePromptsButProseAndScriptsSurvive",
                     "oldUploadMirrorIsCleanedOnDiskWithoutResettingOrderEditsOrOriginalFile",
                     "compressedNamesAreOptionalStaticEvidenceEvenForDisabledHelpers",
                     "compressedInspectorRejectsNonUTF8TruncatedOrJoinedMembersAndDynamicSources",
                     "extensionMacroRegistrationsAreRecognizedAsHostReferences"]:
            self.assertIn("@Test func " + name, FIXTURES)

    def test_log_upload_notice_has_no_address_storage_or_host_route(self):
        data = json.loads(re.search(r'private let uploadSample = #"""(.*?)"""#', FIXTURES, re.S).group(1))
        self.assertIs(data["extensions"]["SPreset"]["LogUpload"]["enabled"], True)
        self.assertTrue(data["extensions"]["SPreset"]["LogUpload"]["url"].startswith("https://fixture.invalid/"))
        parser = source(DOMAIN, "StoryPresetParser")
        notice = parser.split("struct StoryPresetLogUploadNotice:", 1)[1].split("public struct StoryPresetVersion:", 1)[0]
        self.assertEqual(re.findall(r"public let (\w+): (\w+\??)", notice),
                         [("enabled", "Bool?"), ("hasAddress", "Bool")])
        self.assertIn('values?["url"]?.string', notice)
        self.assertLess(parser.index('sp.removeValue(forKey: "LogUpload")'),
                        parser.index("result.spresetJSON = StoryPresetJSON.object(sp).hostJSON"))
        archive = source(DOMAIN, "StoryPresetArchive")
        self.assertIn('"logupload"', archive.split("private static let connectionKeys:", 1)[1].split("]", 1)[0])
        self.assertIn("next.logUploadNotice = logUploadNotice", archive)
        self.assertIn("refreshed.logUploadNotice = notice", source(DOMAIN, "StoryPresetStore"))
        self.assertIn("logUploadNotice: preset.logUploadNotice", REPORT)
        self.assertIn("notice.explanation", PANEL)
        self.assertIn("notice.explanation", source(APP, "StoryPresetWorkshopView"))
        self.assertIn("阅境不启用此上传配置", source(APP, "StoryPresetDependencyLabels"))
        for runtime in (BROWSER, source(APP, "StoryPersistentWebHost"), source(DOMAIN, "StoryGeneration")):
            self.assertNotIn(".logUploadNotice", runtime)

    def test_fixed_lexer_on_synthetic_text(self):
        pattern = re.search(r'let lexer = .*?pattern:\s*#"(.*?)"#', SCAN, re.S).group(1)
        # Python 3.11 uses \Z for the ICU exact end anchor. This checks sample token
        # boundaries. It does not claim Apple Foundation or JavaScript equivalence.
        regex = re.compile(pattern.replace(r"\z", r"\Z"))
        text = """/* fetch('x') */ const v = 'TavernHelper.notCode()'; // XBTasks.list()
           eventOn(tavern_events.MESSAGE_RECEIVED, f); TavernHelper.test?.('escaped\\' value');"""
        words = regex.findall(text)
        self.assertNotIn("notCode", words)
        self.assertNotIn("fetch", words)
        self.assertNotIn("XBTasks", words)
        self.assertIn("MESSAGE_RECEIVED", words)
        self.assertIn("?.", words)
        self.assertEqual(sum(w == "TavernHelper" for w in words), 1)

    def test_inspector_and_runtime_settings_are_linked(self):
        for key in ["masterEnabledKey", "StoryTavernToolModeSettings.enabledKey", "virtualFetchBridgeEnabledKey",
                    "bypassVirtualBridgeKey", "allowExternalNetworkKey", "blockRenderEnabledKey",
                    "interactiveBridgeEnabledKey"]:
            self.assertIn(key, PANEL)
        self.assertIn("StoryPresetDependencyPanel(", source(APP, "StoryPresetWorkshopView"))
        editor = source(APP, "StoryPresetScheduleEditor")
        self.assertIn("service.editStoryPreset(updated, replacing: version)", editor)
        self.assertNotIn("automaticModelCallsAllowed =", editor)
        self.assertIn("correctingSchedule(every:", editor)
        self.assertIn("interval.matches(previous:", PANEL)
        self.assertIn("schedule.matches(previous:", PROBE)

    def test_processor_and_task_gates_have_runtime_wiring(self):
        for key in ["FinalRequestProcessing", "OutputPreprocessing", "toolCallFormatter", "consumeToolCalls",
                    "actionBody", "formatMessageBody", "presetStart"]:
            self.assertIn(key, REPORT)
            self.assertIn(key, BROWSER)
        for key in ["presetStart", "plugin_init", "app_ready", "chat_changed"]:
            self.assertIn(key, PROBE)
            self.assertIn(key, BROWSER)
        self.assertLess(BROWSER.index("binding.code?.trim()"), BROWSER.index("binding.form?.actionBody?.trim()"))
        self.assertIn("task.permitsScheduledModelCall", REPORT)
        self.assertIn("task.permitsScheduledModelCall", source(DOMAIN, "LibraryStore"))
        self.assertIn("task.hasLiteralNativeHook", REPORT)
        self.assertIn("StoryPluginBridgeSettings.isVirtualFetchBridgeActive()", source(DOMAIN, "StoryGeneration"))
        runtime = BROWSER + source(APP, "StoryPersistentWebHost")
        for section in ["helper", "context", "modules", "eventTypes"]:
            table = SCAN.split("private static let " + section + ":", 1)[1].split("private static let ", 1)[0]
            symbols = [name for labels in re.findall(r'"([^"]+)"', table) for name in labels.split()]
            self.assertTrue(symbols)
            for name in symbols:
                self.assertIsNotNone(re.search(r"(?<!\w)" + re.escape(name) + r"(?!\w)", runtime), name)

    def test_buttons_helpers_and_startup_have_distinct_routes(self):
        self.assertIn("if task.startsBrowserWithHost", REPORT)
        self.assertIn("if let interval = task.messageInterval", REPORT)
        self.assertIn("!buttonActivated &&", PROBE)
        self.assertIn("let schedule = messageInterval", PROBE)
        self.assertIn("!buttonActivated, helperScriptJSON == nil || !usesBrowserHost", PROBE)
        self.assertIn("!buttonActivated || presetStart || helperScriptJSON != nil",
                      source(DOMAIN, "StoryTavernHostPlan"))
        self.assertIn("if (!ref || ref.task.helper || !ref.task.autoRuns", BROWSER)
        self.assertIn("if (t.helper || t.presetStart ||", BROWSER)
        self.assertIn("($0.startsBrowserWithHost || $0.messageInterval != nil)",
                      source(DOMAIN, "StoryPresetSwitch"))
        self.assertIn("!helper.isDue(after: [pair])", FIXTURES)

    def test_scoped_writes_report_names_and_boundaries(self):
        shared = BROWSER.split("const sharedAPI=", 1)[1].split("Object.assign(window,sharedAPI)", 1)[0]
        for name in ["savePreset", "saveMetadata"]:
            self.assertIn(name, shared)
        self.assertNotIn("updateTavernRegexesWith", shared)
        self.assertIn("Object.assign(helper,contextualRegex)", BROWSER)
        self.assertIn('scoped && name == "updateTavernRegexesWith"', SCAN)
        for name in ["savePreset", "saveMetadata", "updateTavernRegexesWith"]:
            self.assertIn(f'apiNames.contains("{name}")', SCAN)
            self.assertIn(f"TavernHelper.{name}(", FIXTURES)
        self.assertIn("!scan.writeScopes.isEmpty", REPORT)
        self.assertIn("filter(scan.writeScopes.contains)", PANEL)
        labels = source(APP, "StoryPresetDependencyLabels")
        for key in ["selectedPrompts", "sessionRegex", "chatMetadata"]:
            self.assertIn("case ." + key, labels)
        for guard in ["g.character_id === 100001", "target!=='session' && target!=='global'", "!awaitingBinding.has(name) || boundChatBook"]:
            self.assertIn(guard, BROWSER)

    def test_interval_arithmetic_against_original_predicate(self):
        # Exhaust the small counterexamples independently from the source check above.
        for n, prior, u, a, cu, ca, timing in itertools.product(
                range(1, 8), range(20), [0, 1], [0, 1], [0, 1], [0, 1], ["any_message", "after_ai", "after_user"]):
            count = prior + u * cu
            before = ((u and cu and timing != "after_ai" and count % n == 0)
                      or (a and ca and timing != "after_user" and (count + 1) % n == 0))
            position = prior % n
            if u and cu:
                position = (position + 1) % n
            after = ((u and cu and timing != "after_ai" and position == 0)
                     or (a and ca and timing != "after_user" and position == n - 1))
            self.assertEqual(bool(before), bool(after))


if __name__ == "__main__":
    unittest.main(verbosity=2)
