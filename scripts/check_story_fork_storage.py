"""python -B scripts/check_story_fork_storage.py (PI_SCRATCH_DIR). Real SQLite; no Swift execution.
The driver supplies transactions, IDs, control flow and one synthetic cancellation boundary.
DDL and all fork DML come from the production Swift files, including the recall schema.
"""
import os
import re
import sqlite3
import tempfile
import unittest
from pathlib import Path
from uuid import uuid4

from check_story_memory_storage import DOMAIN, SCHEMA, SESSION, TURN, ORIGIN, V10, V11, V12, V13, V14
from check_story_preset_storage import A, BIND, SAVE

V15 = re.search(r'registerMigration\("v15-story-forks"\).*?"""(.*?)"""\)\s*'
                r'try db.execute\(sql: StoryRecallClips.schemaSQL\)', SCHEMA, re.S)[1]
RECALL = re.search(r'let schemaSQL\s*=\s*#"""(.*?)"""#', (DOMAIN / 'StoryRecallClips.swift').read_text('utf8'), re.S)[1]
ROWS = (DOMAIN / 'StoryForkRows.swift').read_text('utf8')
SQL = dict(re.findall(r'private static let (\w+)SQL = """(.*?)"""', ROWS, re.S))
DEPENDENTS = re.findall(r'try db.execute\(sql: (\w+)SQL, arguments: pair\)', ROWS)


def key():
    return str(uuid4()).upper()


class ForkStorage(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(dir=os.environ['PI_SCRATCH_DIR'])
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / 'fixture.sqlite'
        self.open()
        self.db.executescript("CREATE TABLE books(id TEXT PRIMARY KEY,versionID TEXT, lastReadAt REAL);"
                              "INSERT INTO books VALUES('b','v',9); CREATE TABLE progress(bookID TEXT, offset INTEGER);"
                              "INSERT INTO progress VALUES('b',317);" + V10 + V11 + V12 + V13)
        self.root = key()
        self.db.execute(SESSION, (self.root, 'b', 'v', '合成', 'original', '甲', '值守', '原开篇', 1))
        self.db.execute(SAVE, (A, '锁版', 1, b'locked', 1))
        self.db.execute(BIND, (A, self.root, A))
        self.legacy = self.turn(self.root, 1, '旧正文。')
        self.db.executescript(V14)
        self.offline = self.turn(self.root, 2, '离线正文。', model=False)
        self.done = self.turn(self.root, 3, '阿青拿着地图。')
        self.db.execute("INSERT INTO storyMemoryEvents VALUES(?, 'possession','地图','阿青','阿青拿着地图。')", (self.done,))
        self.db.execute("UPDATE storyMemoryJobs SET state='done' WHERE turnID=?", (self.done,))
        self.pending = self.turn(self.root, 4, '钟楼开门了。')
        self.db.executescript('BEGIN;\n' + V15 + RECALL + '\nCOMMIT;')
        self.db.execute('ALTER TABLE storyTurns ADD COLUMN messageJSON BLOB')
        self.future = self.turn(self.root, 5, '次日阿青离开。')
        for tid, quote, offset in [(self.done, '阿青拿着地图。', 0), (self.future, '阿青离开。', 6)]:
            self.db.execute('INSERT INTO storyRecallClips(turnID,entity,quote,byteStart) VALUES(?,?,?,?)',
                            (tid, '阿青', quote, offset))
        self.db.commit()

    def open(self):
        self.db = sqlite3.connect(self.path)
        self.addCleanup(self.db.close)
        self.db.execute('PRAGMA foreign_keys=ON')

    def turn(self, branch, n, text, model=True):
        tid = key()
        self.db.execute(TURN, (tid, branch, n, '行动' + str(n), text, '结果' + str(n)))
        if model:
            self.db.execute(ORIGIN, (tid, 'model-' + str(n)))
        return tid

    def fork(self, source, cut, expected, cancel=False):
        child = key()
        with self.db:
            self.db.execute('BEGIN IMMEDIATE')
            if not 0 <= cut <= expected:
                raise ValueError('bounds')
            if self.db.execute(SQL['history'], (source, expected)).fetchone() != (expected,):
                raise ValueError('stale or gap')
            if self.db.execute(SQL['session'], (child, 2, cut, source)).rowcount != 1:
                raise ValueError('unavailable')
            for (original,) in self.db.execute(SQL['prefix'], (source, cut)).fetchall():
                clone = key()
                self.db.execute(SQL['turn'], (clone, child, original))
                for statement in DEPENDENTS:
                    self.db.execute(SQL[statement], (clone, original))
            if cancel:
                raise InterruptedError('precommit')
        return child

    def turns(self, branch):
        return self.db.execute('SELECT id,sequence,action,narration,consequence,sourceSessionID,sourceTurnID '
                               'FROM storyTurns WHERE sessionID=? ORDER BY sequence', (branch,)).fetchall()

    def payload(self, tid):
        return [self.db.execute(f'SELECT {fields} FROM {table} WHERE turnID=? ORDER BY 1', (tid,)).fetchall()
                for fields, table in [('modelName', 'storyModelOrigins'), ('state', 'storyMemoryJobs'),
                                      ('kind,subject,value,evidence', 'storyMemoryEvents'),
                                      ('entity,quote,byteStart', 'storyRecallClips')]]

    def snapshot(self):
        return list(self.db.iterdump())

    def test_prefix_exact_private_copies_legacy_and_future_exclusion(self):
        before = self.turns(self.root)
        child = self.fork(self.root, 4, 5)
        copied = self.turns(child)
        self.assertEqual(len(copied), 4)
        self.assertTrue({r[0] for r in before}.isdisjoint(r[0] for r in copied))
        for old, new in zip(before, copied):
            self.assertEqual(old[1:5], new[1:5])
            self.assertEqual(new[5:], (self.root, old[0]))
            self.assertEqual(self.payload(new[0]), self.payload(old[0]))
        self.assertEqual(self.payload(copied[0][0])[:2], [[('model-1',)], []])
        self.assertEqual(self.payload(copied[1][0]), [[], [], [], []])
        self.assertEqual(self.payload(copied[3][0])[1], [('pending',)])
        self.assertEqual(self.turns(self.root), before)
        self.assertEqual(self.payload(self.future)[1], [('pending',)])  # ordinary v15 model still enqueues
        self.assertEqual(self.db.execute('SELECT * FROM progress').fetchall(), [('b', 317)])
        self.assertEqual(self.db.execute('SELECT * FROM books').fetchall(), [('b', 'v', 9)])

    def test_nested_survives_both_parent_deletions_and_independent_repair(self):
        child = self.fork(self.root, 4, 5)
        local = self.turn(child, 5, '子局新增。')
        self.db.commit()
        nested = self.fork(child, 5, 5)
        rows = self.turns(nested)
        self.assertEqual([r[5:] for r in rows], [(self.root, tid) for tid in
                         (self.legacy, self.offline, self.done, self.pending)] + [(child, local)])
        self.assertTrue({r[0] for r in self.turns(child)}.isdisjoint(r[0] for r in rows))
        with self.db:
            self.db.execute("UPDATE storyMemoryJobs SET state='done' WHERE turnID=?", (rows[3][0],))
            self.assertEqual(self.payload(self.pending)[1], [('pending',)])
            self.assertEqual(self.payload(self.turns(child)[3][0])[1], [('pending',)])
            payloads = [self.payload(r[0]) for r in rows]
            self.db.execute('DELETE FROM storySessions WHERE id IN (?,?)', (self.root, child))
        self.db.close()
        self.open()
        self.assertEqual(self.turns(nested), rows)
        self.assertEqual([self.payload(r[0]) for r in rows], payloads)
        self.assertEqual(self.db.execute('SELECT parentSessionID,forkSequence FROM storySessions').fetchall(), [(child, 5)])
        self.assertEqual(self.db.execute('PRAGMA foreign_key_check').fetchall(), [])

    def test_opening_and_locked_preset_from_session_not_reselected(self):
        child = self.fork(self.root, 0, 5)
        self.assertEqual(self.turns(child), [])
        self.assertEqual(self.db.execute('SELECT bookID,versionID,bookTitle,roleKind,roleName,premise,opening,presetID,'
                                         'parentSessionID,forkSequence FROM storySessions WHERE id=?', (child,)).fetchone(),
                         ('b', 'v', '合成', 'original', '甲', '值守', '原开篇', A, self.root, 0))
        self.assertEqual(self.db.execute('SELECT parentSessionID,forkSequence FROM storySessions WHERE id=?',
                                         (self.root,)).fetchone(), (None, None))
        self.assertEqual(self.db.execute('SELECT snapshot FROM storyPresetVersions').fetchall(), [(b'locked',)])
        self.assertEqual(self.turns(self.fork(child, 0, 0)), [])

    def test_stale_invalid_bounds_gap_and_version_rejected_even_at_opening(self):
        for cut, expected in [(0, 4), (-1, 5), (6, 5), (0, -1), (0, 65)]:
            with self.subTest(cut=cut, expected=expected):
                before = self.snapshot()
                with self.assertRaises(ValueError):
                    self.fork(self.root, cut, expected)
                self.assertEqual(self.snapshot(), before)
        for sql, expected in [("UPDATE books SET versionID='v2'", 5),
                              ("DELETE FROM storyTurns WHERE sequence=4", 4)]:
            with self.db:
                self.db.execute(sql)
            before = self.snapshot()
            with self.assertRaisesRegex(ValueError, 'unavailable' if expected == 5 else 'stale or gap'):
                self.fork(self.root, 0, expected)
            self.assertEqual(self.snapshot(), before)

    def test_error_mid_snapshot_and_precommit_cancel_rollback(self):
        before = self.snapshot()
        self.db.execute("CREATE TEMP TRIGGER fault BEFORE INSERT ON storyMemoryEvents "
                        "BEGIN SELECT RAISE(ABORT,'injected'); END")
        with self.assertRaisesRegex(sqlite3.IntegrityError, 'injected'):
            self.fork(self.root, 4, 5)
        self.assertEqual(self.snapshot(), before)
        self.db.execute('DROP TRIGGER fault')
        with self.assertRaisesRegex(InterruptedError, 'precommit'):
            self.fork(self.root, 4, 5, cancel=True)
        self.db.close()
        self.open()
        self.assertEqual(self.snapshot(), before)

    def test_preset_delete_unbinds_all_branches_and_preserves_history(self):
        child = self.fork(self.root, 4, 5)
        before = [(self.turns(branch), [self.payload(t[0]) for t in self.turns(branch)])
                  for branch in (self.root, child)]
        source = (DOMAIN / 'StoryPresetStore.swift').read_text('utf8')
        unbind, delete = re.findall(r'try db.execute\(sql: "([^"]+)"', source.split('static func delete(')[1].split('static func list(')[0])
        with self.db:
            self.assertEqual(self.db.execute(unbind, (A,)).rowcount, 2)
            self.assertEqual(self.db.execute(delete, (A,)).rowcount, 1)
            self.assertEqual(self.db.execute(delete, (A,)).rowcount, 0)
        self.db.close()
        self.open()
        self.assertEqual(self.db.execute('SELECT presetID FROM storySessions').fetchall(), [(None,), (None,)])
        after = [(self.turns(branch), [self.payload(t[0]) for t in self.turns(branch)])
                 for branch in (self.root, child)]
        self.assertEqual(before, after)

    def test_v15_to_v19_preserves_populated_dependencies_and_allows_turn_65(self):
        for n in range(6, 65):
            self.turn(self.root, n, '正文。', model=False)
        self.db.commit()
        child = self.fork(self.root, 64, 64)
        def migration(version):
            return re.search(rf'registerMigration\("v{version}-[^"\n]+"[^)]*\).*?"""(.*?)"""', SCHEMA, re.S)[1]
        for version in (16, 17, 18):
            self.db.executescript(migration(version))
        self.db.execute("INSERT INTO storyWorldBookEntries VALUES('w',?,'[]','lore',1,0,0,'beforePreset',1)", (child,))
        self.db.execute("INSERT INTO storyRegexRules VALUES('r',?,'name','a','b','display',0,1)", (child,))
        self.db.execute('INSERT INTO storyVariableSnapshots VALUES(?,?)', (child, b'{}'))
        self.db.execute("INSERT INTO storyAnalysisSummaries VALUES(?,'summary')", (self.done,))
        self.db.execute("INSERT INTO storyVectorMemory VALUES(?,3,'snippet','[1]','local')", (self.root,))
        self.db.commit()

        def contents():
            return {name: sorted(self.db.execute(f'SELECT * FROM {name}').fetchall())
                    for (name,) in self.db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        def triggers():
            return {name: ' '.join(sql.split()) for name, sql in self.db.execute(
                "SELECT name,sql FROM sqlite_master WHERE type='trigger'")}
        before, original_triggers = contents(), triggers()
        # Mirror GRDB's .deferred migration: FK OFF outside BEGIN, check before COMMIT.
        self.db.execute('PRAGMA foreign_keys=OFF')
        self.db.executescript('BEGIN;\n' + migration(19))
        # v19 rebuilds this table. Restore the same all-NULL metadata projection used by
        # today's fork INSERT on the input side; populated v24 metadata is covered separately.
        self.db.execute('ALTER TABLE storyTurns ADD COLUMN messageJSON BLOB')
        self.assertEqual(self.db.execute('PRAGMA foreign_key_check').fetchall(), [])
        self.db.commit()
        self.db.close()
        self.open()
        self.assertEqual(contents(), before)
        self.assertEqual(triggers(), original_triggers)
        with self.assertRaisesRegex(sqlite3.IntegrityError, 'immutable recall source'):
            self.db.execute("UPDATE storyTurns SET narration='changed' WHERE id=?", (self.done,))
        tid = self.turn(self.root, 65, '第六十五幕。')
        self.assertEqual(self.payload(tid)[1], [('pending',)])
        self.db.commit()
        nested = self.fork(self.root, 65, 65)
        self.assertEqual([r[1] for r in self.turns(nested)], list(range(1, 66)))
        self.assertEqual(self.turns(nested)[-1][-2:], (self.root, tid))
        self.db.executescript(migration(20))
        self.assertEqual(triggers(), original_triggers)
        self.assertEqual(self.db.execute('SELECT DISTINCT customOpening,profileJSON FROM storySessions').fetchall(), [(None, None)])
        profile = '{"identity":"守门人","personality":"沉静","background":"山城","entryHook":"来信"}'
        self.db.execute('UPDATE storySessions SET customOpening=?,profileJSON=? WHERE id=?', ('序幕', profile, nested))
        self.db.commit()
        self.db.close()
        self.open()
        self.assertEqual(self.db.execute('SELECT customOpening,profileJSON FROM storySessions WHERE id=?', (nested,)).fetchone(), ('序幕', profile))
        self.assertEqual(self.turns(nested)[-1][-2:], (self.root, tid))
        self.assertEqual(self.db.execute('PRAGMA foreign_key_check').fetchall(), [])


if __name__ == '__main__':
    unittest.main(verbosity=2)
