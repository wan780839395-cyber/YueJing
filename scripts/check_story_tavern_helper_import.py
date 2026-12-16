"""Offline wiring checks and optional read-only structural counts.

No default file discovery, private strings in output, JS execution or network.
The checks do not run the Swift importer, any plugins, or the application.
"""
from pathlib import Path
import argparse
import json
import re
import sys
import unittest


ROOT = Path(__file__).resolve().parents[1]
DOMAIN = ROOT / "Sources" / "ReaderDomain"
APP = ROOT / "App" / "Story"
MAPPER = (DOMAIN / "StoryTavernPluginMapper.swift").read_text(encoding="utf-8")
IMPORTER = (DOMAIN / "StoryTavernJSONImport.swift").read_text(encoding="utf-8")
REVIEW = (APP / "StoryTavernJSONReview.swift").read_text(encoding="utf-8")
WORKSHOP = (APP / "StoryTavernWorkshopView.swift").read_text(encoding="utf-8")


def region(source, start, end):
    begin = source.index(start)
    return source[begin:source.index(end, begin + len(start))]


# Use the production expression as text with a compatible Python pattern for
# synthetic fixtures. Only this fixed expression, never imported JS, is compiled.
ASSIGN = re.compile(region(MAPPER, 'private static let fetchAssignment', 'static func hasFetchAssignment')
                    .split('pattern: #"', 1)[1].split('"#', 1)[0])


def switch(value):
    return int(value) if isinstance(value, bool) else -1


def counts(data):
    item = json.loads(data.decode("utf-8-sig"))
    if not isinstance(item, dict) or not isinstance(item.get("content"), str):
        raise ValueError
    source = item["content"]
    group = item.get("button")
    if not isinstance(group, dict):
        group = {}
    rows = group.get("buttons")
    rows = [row for row in rows if isinstance(row, dict)] if isinstance(rows, list) else []
    visible = [row.get("name") for row in rows if row.get("visible") is not False]
    usable = set(name for name in visible if isinstance(name, str) and name.strip())
    seeded = item.get("data")
    return {
        "bytes": len(data),
        "script": int(item.get("type") == "script"),
        "enabled": switch(item.get("enabled")),
        "has_id": int(isinstance(item.get("id"), str) and bool(item["id"].strip())),
        "button_enabled": switch(group.get("enabled")),
        "button_rows": len(rows),
        "visible_rows": sum(row.get("visible") is True for row in rows),
        "visible_actions": 0 if group.get("enabled") is False else len(usable),
        "data_items": len(seeded) if isinstance(seeded, (dict, list)) else 0,
        "source_utf8": len(source.encode("utf-8")),
        "trim_loss_chars": len(source) - len(source.strip()),
        "fetch_assignment_markers": sum(1 for _ in ASSIGN.finditer(source)),
        "local_storage_markers": sum(1 for _ in re.finditer(r"\blocalStorage\b", source)),
        "session_storage_markers": sum(1 for _ in re.finditer(r"\bsessionStorage\b", source)),
        "indexed_db_markers": sum(1 for _ in re.finditer(r"\bindexedDB\b", source)),
        "xhr_markers": sum(1 for _ in re.finditer(r"\bXMLHttpRequest\b", source)),
    }


class OfflineChecks(unittest.TestCase):
    def test_assignment_expression_does_not_confuse_equality_calls_or_arrow_functions(self):
        self.assertEqual(len(ASSIGN.findall("ref.fetch = wrap; target['fetch']=w;")), 2)
        self.assertIsNone(ASSIGN.search("fetch === prior; fetch == old; fetch => f; fetch('test');"))

    def test_group_gate_duplicates_and_hidden_rows(self):
        value = {"type": "script", "enabled": True, "content": "  localStorage.clear();\n", "id": "  ",
                 "button": {"enabled": False, "buttons": [
                     {"name": "a", "visible": True}, {"name": "a"}, {"name": "b", "visible": False}]}}
        off = counts(json.dumps(value).encode())
        self.assertEqual([off[key] for key in ("enabled", "has_id", "button_rows", "visible_actions")],
                         [1, 0, 3, 0])
        value["button"]["enabled"] = True
        on = counts(b"\xef\xbb\xbf" + json.dumps(value).encode())
        self.assertEqual([on[key] for key in ("visible_actions", "trim_loss_chars", "local_storage_markers")],
                         [1, 3, 1])
        self.assertIn("guard enabled != false", IMPORTER)
        self.assertIn('row["visible"] as? Bool != false', IMPORTER)
        self.assertIn("seen.insert(name).inserted", IMPORTER)

    def test_only_fixed_counter_keys_escape(self):
        canary = "private_example_string"
        report = counts(json.dumps({"content": canary, "id": canary, "data": {canary: canary}}).encode())
        self.assertNotIn(canary, json.dumps(report))
        self.assertTrue(all(type(value) is int for value in report.values()))

    def test_large_synthetic_input_and_fast_path(self):
        body = "(() => {" + "void 0;\n" * 550_000 + "ctx.fetch=next;})();\r\n"
        report = counts(json.dumps({"type": "script", "content": body}).encode())
        self.assertGreater(report["source_utf8"], 4 * 1024 * 1024)
        self.assertEqual(report["fetch_assignment_markers"], 1)
        scan = region(MAPPER, "mutating func analyzeScript", "mutating func finish")
        self.assertLess(scan.index("capturedScriptSource = source"), scan.index("Script.mayStartCommand"))
        self.assertLess(scan.index("Script.browserMarkers"), scan.index("var script = Script(source)"))
        self.assertIn("if !Script.mayStartCommand(source, format: format)", scan)
        gate = region(MAPPER, "static func mayStartCommand", "private static let browserPattern")
        self.assertLess(gate.index('token == "import" || token == "export"'), gate.index("format == .tavernHelperScript"))
        self.assertIn("stop.pointee = true", gate)
        self.assertNotIn("trimmingCharacters", scan)
        self.assertNotIn("decodeDeclarativeSpec(cleaned)", MAPPER)
        self.assertIn("try Task.checkCancellation()", IMPORTER)

    def test_both_json_entry_points_require_the_same_review_and_target_check(self):
        entry = region(WORKSHOP, "private func handlePluginRulePickerOutcome", "private func handlePluginScriptPickerOutcome")
        alternate = WORKSHOP[WORKSHOP.index("private func handlePluginScriptPickerOutcome"):]
        self.assertIn("localPluginJSON = .init(url: url)", entry)
        self.assertLess(alternate.index("localPluginJSON = .init(url: url)"), alternate.index("scriptImport = ScriptImport("))
        finish = region(alternate, "private func finishScriptImport", "private func handleRemoteInstallResults")
        self.assertIn(".task(id: scriptImport?.id)", WORKSHOP)
        self.assertLess(finish.index("try await StoryTavernJSONImport.inspectScript(request.url)"),
                        finish.index("guard !Task.isCancelled, scriptImport?.id == request.id"))
        self.assertLess(finish.index("localPluginJSON = .init(url: request.url)"), finish.index("try upsertImportedPlugin"))
        self.assertLess(finish.index("guard request.installations[item.id] =="), finish.index("try upsertImportedPlugin"))
        self.assertIn("enableNew: request.enableNew && enableNew && mapping.format.allowsInitialActivation", finish)
        self.assertIn("StoryTavernJSONReview(file: file, enableNew: $enableNew, install: installJSONPlugins)", WORKSHOP)
        self.assertIn("StoryNewPluginChoice(enableNew: $enableNew)", REVIEW)
        self.assertIn("if replacementCount > 0 { confirmReplacement = true }", REVIEW)
        self.assertIn("enableNew: enableNew && mapping.format.allowsInitialActivation(of: mapping.spec)", entry)
        self.assertIn("self == .tavernHelperScript || self == .declarativeSpec) && !spec.enabled", MAPPER)
        self.assertIn("try await StoryTavernJSONImport.inspect(file.url)", REVIEW)
        self.assertLess(REVIEW.index("try file.checkTarget(target)"), REVIEW.index("install(reviewed)"))
        self.assertIn("seen.insert(target).inserted", REVIEW)
        self.assertIn("bundle: mapping.helperBundle", entry)
        self.assertIn("metadata.helperSummary = mapping.helperSummary", entry)
        self.assertNotIn("recordImportCheckLog", entry)
        self.assertNotIn("error.localizedDescription", entry)

    def test_id_and_metadata_are_bound_to_installation(self):
        self.assertIn("StoryTavernHostData.helperJSON(normalized)", MAPPER)
        self.assertIn("digest.update(data: Data(fields.utf8))", IMPORTER)
        self.assertIn("digest.update(data: Data(source.utf8))", IMPORTER)
        self.assertIn("helperScriptJSON: mapping.helperScriptJSON", IMPORTER)
        self.assertIn("mapping.helperSummary?.derivedID == true", IMPORTER)
        self.assertIn("guard ids.insert(spec.id).inserted", IMPORTER)
        for source in (IMPORTER, REVIEW, MAPPER):
            self.assertNotIn("evaluateJavaScript(", source)
            self.assertNotIn("URLSession.", source)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", nargs="+", type=Path, help="only files explicitly supplied, output counts only")
    args = parser.parse_args()
    if not args.samples:
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(OfflineChecks)
        return 0 if unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful() else 1
    failed = False
    for number, path in enumerate(args.samples, 1):
        try:
            if path.is_symlink() or not path.is_file():
                raise ValueError
            result = counts(path.read_bytes())
        except (OSError, UnicodeError, ValueError, RecursionError):
            failed = True
            result = {"invalid": 1}
        print(json.dumps({"sample": number, **result}, sort_keys=True))
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
