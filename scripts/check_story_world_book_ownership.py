"""Offline owner checks. Exercise production SQLite v10–v24 plus the owner SQL.
Only synthetic rows are used. Python supplies transactions and GRDB insert/delete
substitutes. Source assertions are wiring checks, not Swift or device execution.
"""
import json
import re
import sqlite3
import unittest
from pathlib import Path

from check_story_timeline_storage import DOMAIN, INSERT, TURN, migrate, source, statement


APP = Path(__file__).resolve().parents[1] / "App" / "Story"
LOAD = statement("WorldBookOwnership", "SELECT s.* FROM storySessions")
ORDER = statement("WorldBookOwnership", "UPDATE storyWorldBookEntries SET tavernOrder=")
ACCESS = statement("WorldBookOwnership", "SELECT * FROM storyWorldBookEntries")
CLEAR = re.search(r'sql: "(DELETE FROM storyWorldBookActivations WHERE entryID=\?)"',
                  source("WorldBookOwnership"))[1]
ADD = """INSERT INTO storyWorldBookEntries
    (id,sessionID,keywords,content,constant,priority,scanDepth,position,enabled,triggers)
    VALUES (?,?,'[]','fixture',1,0,4,'beforeHistory',1,?)"""
ROWS = """SELECT id,sessionID,triggers,tavernOrder FROM storyWorldBookEntries
          ORDER BY priority,tavernOrder,rowid"""
TIMERS = "SELECT * FROM storyWorldBookActivations ORDER BY turnID,entryID"


class OwnershipStorage(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.sql = self.db.execute
        self.db.executescript("""
            PRAGMA foreign_keys=ON;
            CREATE TABLE books(id TEXT PRIMARY KEY,versionID TEXT);
            INSERT INTO books VALUES('b','v');
        """)
        for version in range(10, 25):
            migrate(self.db, version)
        with self.db:
            self.sql(INSERT, ("room", None, None, "test", "original", "Player", "", "", 1))
            self.sql(INSERT, ("linked", "b", "v", "book", "original", "Player", "", "scene", 2))
            self.sql(ADD, ("local", "room", json.dumps({"sourceCard": "same", "speakerID": "A"})))
            self.sql(ADD, ("shared", None, None))
            self.sql(TURN, ("one", "room", 1, "step", "reply", "result"))
            for key in ("local", "shared"):
                self.sql("INSERT INTO storyWorldBookActivations VALUES('one',?)", (key,))

    def test_live_session_checks_both_book_keys(self):
        self.assertIsNotNone(self.sql(LOAD, ("room",)).fetchone())
        self.assertIsNotNone(self.sql(LOAD, ("linked",)).fetchone())
        self.sql("UPDATE books SET versionID='next'")
        self.assertIsNone(self.sql(LOAD, ("linked",)).fetchone())
        self.assertIsNone(self.sql(LOAD, ("unknown",)).fetchone())

    def test_prior_activation_query_and_restore_exclude_later_hits_and_other_scopes(self):
        latest = statement("TimelineState", "SELECT a.entryID,MAX(t.sequence) AS started")
        restore = statement("TimelineState", "INSERT INTO storyWorldBookActivations(turnID,entryID)")
        with self.db:
            self.sql(ADD, ("sibling", "linked", None))
            self.sql(TURN, ("two", "room", 2, "again", "reply", "result"))
            self.sql(TURN, ("three", "room", 3, "later", "reply", "result"))
            self.sql(TURN, ("elsewhere", "linked", 1, "step", "reply", "result"))
            for turn, entry in [("two", "local"), ("three", "local"), ("elsewhere", "sibling")]:
                self.sql("INSERT INTO storyWorldBookActivations VALUES(?,?)", (turn, entry))
            self.assertEqual(dict(self.sql(latest, ("room", None))), {"local": 3})
            self.assertEqual(dict(self.sql(latest, ("room", 2))), {"local": 2})
            self.assertEqual(dict(self.sql(latest, ("room", 1))), {"local": 1})
            self.assertEqual(dict(self.sql(latest, ("room", 0))), {})
            # Removing the present entry cascades every live timer. Rewinding
            # may restore only the earlier hit recorded in the matching frame.
            self.sql("DELETE FROM storyWorldBookEntries WHERE id='local'")
            self.assertEqual(dict(self.sql(latest, ("room", None))), {})
            self.sql(ADD, ("local", "room", None))
            for entry in ("local", "local", "sibling", "shared"):
                self.sql(restore, ("room", 2, entry))
            self.assertEqual(self.sql(TIMERS).fetchall(), [
                ("elsewhere", "sibling"), ("one", "shared"), ("two", "local")])
        self.assertIsNotNone(self.sql(LOAD, ("room",)).fetchone())

    def test_transfer_preserves_order_and_cascades_only_old_scope(self):
        initial = self.sql(ROWS).fetchall()
        with self.db:
            self.sql(ADD, ("new", None, json.dumps({"sourceCard": "same", "speakerCardID": "digest"})))
            self.assertEqual(self.sql(ORDER, ("local", "new")).rowcount, 1)
            self.sql("DELETE FROM storyWorldBookEntries WHERE id='local'")
        self.assertEqual(self.sql(TIMERS).fetchall(), [("one", "shared")])
        updated = self.sql(ROWS).fetchall()
        self.assertEqual(updated[0][0:2], ("new", None))
        self.assertEqual(json.loads(updated[0][2]), {"sourceCard": "same", "speakerCardID": "digest"})
        self.assertEqual(updated[0][3], initial[0][3])
        self.assertEqual(updated[1], initial[1])
        self.sql("DELETE FROM storySessions WHERE id='room'")
        self.assertEqual(self.sql(ROWS).fetchall(), updated)
        self.assertFalse(self.sql("PRAGMA foreign_key_check").fetchall())

    def test_failed_move_restores_prior_row_sort_and_timer(self):
        before = self.sql(ROWS).fetchall(), self.sql(TIMERS).fetchall()
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.sql(ADD, ("new", None, None))
            self.sql(ORDER, ("local", "new"))
            self.sql("DELETE FROM storyWorldBookEntries WHERE id='local'")
            self.sql(ADD, ("shared", None, None))
        self.assertEqual((self.sql(ROWS).fetchall(), self.sql(TIMERS).fetchall()), before)

    def test_rebind_clears_only_its_timer_and_survives_reopen(self):
        replacement = json.dumps({"sourceCard": "same", "personaID": "B"})
        with self.db:
            self.assertEqual(self.sql(CLEAR, ("local",)).rowcount, 1)
            self.sql("UPDATE storyWorldBookEntries SET triggers=? WHERE id='local'", (replacement,))
        reopened = sqlite3.connect(":memory:")
        self.addCleanup(reopened.close)
        self.db.backup(reopened)
        self.assertEqual(reopened.execute(ROWS).fetchone()[2], replacement)
        self.assertEqual(reopened.execute(TIMERS).fetchall(), [("one", "shared")])

    def test_live_authority_read_excludes_siblings_and_sees_concurrent_change(self):
        self.db.row_factory = sqlite3.Row
        def observed():
            return {row["id"]: (row["triggers"], row["enabled"]) for row in self.sql(ACCESS, ("room",))}
        with self.db:
            self.sql(ADD, ("hidden", "linked", json.dumps({"speakerID": "A"})))
        first = observed()
        self.assertEqual(set(first), {"local", "shared"})
        with self.db:
            self.sql("UPDATE storyWorldBookEntries SET triggers=? WHERE id='local'",
                     (json.dumps({"speakerID": "B"}),))
        second = observed()
        self.assertNotEqual(first["local"], second["local"])
        self.assertEqual(first["shared"], second["shared"])
        with self.db:
            self.sql("UPDATE storyWorldBookEntries SET enabled=0 WHERE id='local'")
        self.assertEqual(observed()["local"][1], 0)
        with self.db:
            self.sql("DELETE FROM storyWorldBookEntries WHERE id='local'")
        self.assertEqual(observed(), {"shared": first["shared"]})


class OwnershipWiring(unittest.TestCase):
    def test_player_edit_retracts_only_its_own_timer_from_descendant_states(self):
        edit = source("ReplyRows").split("static func revise(", 1)[1]
        self.assertIn("let actionChanged = !(action ?? turn.action).utf8.elementsEqual(turn.action.utf8)", edit)
        self.assertIn("actionChanged: actionChanged", edit)
        archive = source("ReplyArchive").split("mutating func revise(", 1)[1]
        self.assertIn("if !newAction.utf8.elementsEqual(turn.action.utf8) {\n            activations = []", archive)
        reset = source("AnalysisInvalidation")
        self.assertIn("where started == sequence", reset)
        self.assertIn("activations[id] = priorActivations[id]", reset)
        self.assertIn("SELECT sequence, ordinal FROM storyReplyChoices WHERE sessionID=? AND sequence>?", reset)
        for owner in ("choice.state?", "next", "previous"):
            self.assertIn(owner + ".invalidateAnalysis(from: sequence, baseline: baseline, priorActivations: priorActivations)", reset)
        prior = source("TimelineState").split("static func priorActivations(", 1)[1].split("func restoreActivations(", 1)[0]
        self.assertLess(prior.index("frame.activations"), prior.index("legacy.activations"))
        self.assertLess(prior.index("legacy.activations"), prior.index("through: sequence - 1"))

    def test_identity_checks_precede_scan_plugin_tool_and_task_inputs(self):
        scan = source("WorldBookScan")
        self.assertLess(scan.index("entry.matchesOwner(context?.identity)"), scan.index("let ordered ="))
        self.assertLess(scan.index("let ordered ="), scan.index("let secrets ="))
        preview = source("WorldBookPreview")
        self.assertIn("session.selectingSpeaker(for:", preview)
        self.assertIn("session: selected", preview)
        self.assertIn("turns: transcript, generationType:", preview)
        self.assertIn("through: history.count, expectedCount: transcript.count", preview)
        self.assertIn("trial.entries.map", (APP / "StoryWorldBookScanPanel.swift").read_text(encoding="utf-8"))
        generation = source("Generation")
        for path in ("worldBook.entries", "storedWorldBookEntries"):
            occurrence = generation.index("tavern." + path + ".removeAll { !$0.applies(to: session) }")
            for boundary in ("let worldBookSnapshots =", "worldBook.references(", "initialToolState: .init("):
                self.assertLess(occurrence, generation.index(boundary))
        self.assertIn("$0.enabled && $0.applies(to: session)", source("PresetParser"))
        # Both a standalone summary and a merged one must start from the
        # public projection. A second, unbound copy cannot reveal a guarded row.
        stage = source("StageAnalysis")
        ownership = source("StagePrivacy").split("static func records(", 1)[1].split("static func visible(", 1)[0]
        self.assertIn("$0.spoilerGuard || $0.isIdentityBound || $0.triggers?.wasIdentityBound == true", ownership)
        self.assertIn("row.sessionID == owner.id.uuidString, row.enabled", ownership)
        self.assertIn("!guarded.contains(content)", ownership)
        self.assertIn("scan.accepts(row.entry.triggers)", ownership)
        self.assertLess(stage.index("local = StoryStagePrivacy.records(all, for: owner)"), stage.index('"entries": local.map'))
        self.assertIn("let allowed = StoryStagePrivacy.records(all, for: owner)", stage)
        self.assertIn("prepared.canShare", source("AutomaticRequest"))
        runtime = (APP / "StoryTavernBrowserRuntime.swift").read_text(encoding="utf-8")
        self.assertIn("applicableStoryWorldBookEntries(sessionID:", runtime)
        self.assertIn("applicableStoryWorldBookEntries(sessionID: sessionID, for: session)", runtime)
        visible = (DOMAIN / "LibraryStore.swift").read_text(encoding="utf-8").split(
            "public func applicableStoryWorldBookEntries(", 1)[1].split("public func saveOwnedStoryWorldBookEntry", 1)[0]
        chain = ("queue.read", "StoryWorldBookOwnership.session(", "session.isSameCast(as: stored)",
                 "$0.applies(to: session)", "session.firstRestrictedSequence(in: db)", "rows.excludingAnalysis(from: first)")
        positions = [visible.index(step) for step in chain]
        self.assertEqual(positions, sorted(positions))
        self.assertEqual(visible.count("queue.read"), 1)

    def test_card_opt_in_ownership_persistence_and_editor_wiring(self):
        cast = source("Cast")
        self.assertIn("!existing.contains(member.id), member.importBookOnJoin == true", cast)
        self.assertIn("local[index].triggers.speakerID = memberID", cast)
        self.assertIn("members[index].importBookOnJoin = nil", cast)
        self.assertIn("copy.triggers = row.triggers", source("TimelineState"))
        owner = source("WorldBookOwnership")
        self.assertLess(owner.index("key: proposed.id) == original"), owner.index("try moved.insert(db)"))
        self.assertIn("!proposed.worldBookOwner.isSelectable(in: current)", owner)
        form = (APP / "StoryWorldBookManagerSheet.swift").read_text(encoding="utf-8")
        self.assertIn("StoryWorldBookOwnerPicker(", form)
        self.assertIn("triggers.assignOwner(owner)", form)
        self.assertIn("saveOwnedStoryWorldBookEntry(", form)
        self.assertIn("entry.applies(to:", form)
        self.assertIn("importBookOnJoin", (APP / "StoryCastManagerView.swift").read_text(encoding="utf-8"))
        bridge = source("TavernWorldbookBridge")
        for key in ("speakerID", "personaID", "speakerCardID"):
            self.assertNotIn('"' + key + '":', bridge)

    def test_same_validation_precedes_transport_and_writer_rewind(self):
        generation = source("Generation")
        owner = source("WorldBookOwnership")
        store = (DOMAIN / "LibraryStore.swift").read_text(encoding="utf-8")
        rows = source("GenerationRows")
        self.assertIn("StoryWorldBookAccess(entries: entries, sessionID: id", store)
        self.assertIn("tavern.worldBookAccess?.projected(for: session)", generation)
        send = generation.split("let key = draft.session.id", 1)[1]
        self.assertLess(send.index("store.checkGenerationDraft(draft)"), send.index("await completion("))
        self.assertIn("d.worldBookAccess?.validate(for: s, in: db)", rows)
        self.assertLess(rows.index("try check(d, in: db)"), rows.index("StoryReplyRows.prepareCommit(d, in: db)"))
        activation = store.split("for entryID in worldBookActivations.union(previousHits)", 1)[1]
        self.assertLess(activation.index("StoryWorldBookAccess.canActivate("),
                        activation.index("INSERT INTO storyWorldBookActivations"))
        self.assertIn("!session.isNarratorGeneration", owner)
        self.assertIn("session.speakerCard", source("WorldBookScan"))
        self.assertNotIn("session.profile?.tavernCard", source("PresetExecution"))
        self.assertIn("session.isNarratorGeneration ? nil : profile.tavernCard", source("PresetParser"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
