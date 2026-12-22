"""Offline checks for the World Info export boundary, using only synthetic data.

The SQL case executes production migrations and the applicable-record query.
The remaining cases inspect the Swift schema and route wiring, not a Swift build.
"""

import base64
import json
from pathlib import Path
import re
import sqlite3
import unittest

from check_story_timeline_storage import DOMAIN, INSERT, migrate, source
from check_story_world_book_ownership import ADD

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "App" / "Story"
FIXTURES = (ROOT / "Tests" / "ReaderDomainTests" / "StoryWorldBookExportTests.swift").read_text(encoding="utf8")
SERIALIZER = source("WorldBookJSON")
FLOW = source("WorldBookExport")
PARSER = source("WorldBook")
STORE = (DOMAIN / "LibraryStore.swift").read_text(encoding="utf8")
FIELDS = set(re.findall(r'output\["(\w+)"\]\s*=', SERIALIZER))


class ExportBoundary(unittest.TestCase):
    def test_fixture_fields_have_explicit_export_and_import_paths(self):
        fixtures = [json.loads(s) for s in re.findall(r'#"""(.*?)"""#', FIXTURES, re.S)]
        self.assertEqual(len(fixtures), 3)
        self.assertEqual(fixtures[1]["preventRecursion"], True)
        self.assertIn("authorMemo", fixtures[2]["entries"][0])
        self.assertFalse(set(fixtures[0]["entries"]["37"]) - FIELDS)
        for key in FIELDS - {"displayIndex"}:
            self.assertIn('"' + key + '"', PARSER)
        self.assertTrue(FIELDS.isdisjoint({"speakerID", "speakerCardID", "personaID", "sessionID",
                                           "sourceBook", "analysisHistory", "sourceCard", "wasIdentityBound"}))
        for name in ["keysecondary", "outletName", "delayUntilRecursion", "ignoreBudget", "excludeRecursion"]:
            self.assertIn(name, FIELDS)

    def test_legacy_and_new_json_in_same_table_use_the_current_session_only(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript("PRAGMA foreign_keys=ON; CREATE TABLE books(id TEXT PRIMARY KEY, versionID TEXT);")
        for version in range(10, 25):
            migrate(db, version)
        raw = json.dumps({"color": "blue"}).encode()
        fields = {"originalPlacement": 6, "authorFields": base64.b64encode(raw).decode()}
        for key in ("one", "two"):
            db.execute(INSERT, (key, None, None, key, "original", "Player", "", "", 1))
        db.execute(ADD, ("shared", None, None))
        db.execute(ADD, ("local", "one", json.dumps(fields)))
        db.execute(ADD, ("foreign", "two", "{}"))
        query = re.search(r'try R.fetchAll\(db, sql: "(SELECT \* FROM .*?ORDER BY priority, tavernOrder, rowid)"', STORE)[1]
        query = query.replace(r"\(R.databaseTableName)", "storyWorldBookEntries")
        db.row_factory = sqlite3.Row
        one = {entry["id"]: entry["triggers"] for entry in db.execute(query, ("one",))}
        self.assertEqual(set(one), {"shared", "local"})
        self.assertIsNone(one["shared"])
        self.assertEqual(base64.b64decode(json.loads(one["local"])["authorFields"]), raw)
        self.assertEqual([entry["id"] for entry in db.execute(query, (None,))], ["shared"])

    def test_scope_and_verification_are_enforced_at_both_export_steps(self):
        self.assertIn("active?.accepts(row.worldBookOwner)", FLOW)
        self.assertIn("row.worldBookOwner == owner", FLOW)
        self.assertIn("rows.count == ids.count", FLOW)
        self.assertIn("preview.identity == identity", FLOW)
        self.assertIn("current.data == preview.data", FLOW)
        self.assertIn("_ = try confirmStoryWorldBookExport(preview", FLOW)
        self.assertIn("if extras, let data = t.authorFields", SERIALIZER)
        self.assertNotIn("JSONEncoder().encode(row)", SERIALIZER)
        for file in ["StoryWorldBookManagerSheet", "StoryTavernWorkshopView"]:
            self.assertIn("StoryWorldBookExportButton(", (APP / (file + ".swift")).read_text(encoding="utf8"))
        ui = (APP / "StoryWorldBookTransfer.swift").read_text(encoding="utf8")
        self.assertLess(ui.index("try await store.confirmStoryWorldBookExport"), ui.index("exporting = true"))
        self.assertIn("requiresConsent && !acknowledged", ui)
        self.assertIn("!$0.spoilerGuard", ui)

    def test_both_importers_route_private_rows_to_explicit_owner_selection(self):
        card = source("TavernCardParser").split("func importTavernWorldBook(", 1)[1]
        self.assertLess(card.index("requiresScopeConfirmation"), card.index("insertStoryWorldBookEntries"))
        workshop = (APP / "StoryTavernWorkshopView.swift").read_text(encoding="utf8")
        importer = workshop.split("private func handleWorldBookPickerOutcome", 1)[1]
        self.assertLess(importer.index("wasIdentityBound"), importer.index("saveStoryWorldBookEntry(record)"))
        self.assertIn("StoryWorldBookImportReview(", workshop)
        config = (APP / "StoryConfigCenterView.swift").read_text(encoding="utf8")
        self.assertIn("catch StoryWorldBookExportError.requiresScopeConfirmation", config)
        self.assertIn("StoryWorldBookImportReview(", config)
        self.assertIn("guard current.allows(owner)", FLOW)
        self.assertIn("entry.triggers.assignOwner(owner)", FLOW)
        self.assertNotIn('row["speakerID"]', PARSER)


if __name__ == "__main__":
    unittest.main(verbosity=2)
