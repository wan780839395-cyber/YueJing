"""Execute the production v10–v27 migrations and timeline statements. No user data or network.
Python supplies arguments and transactions. Swift Codable, GRDB and App behavior need native tests.
"""
import re
import json
import sqlite3
import tempfile
import unittest
from pathlib import Path

from check_story_launch_storage import DOMAIN, SCHEMA, INSERT, LIST
from check_story_generation_storage import CHECK, TURN, ORIGIN
from check_story_fork_storage import RECALL, SQL as FORK, DEPENDENTS
from check_story_memory_storage import SQL as MEMORY


def source(name):
    return (DOMAIN / ('Story' + name + '.swift')).read_text('utf-8')


def statement(name, prefix):
    blocks = re.findall(r'(?:sql: |SQL = )"""(.*?)"""', source(name), re.S)
    match, = (block for block in blocks if block.lstrip().startswith(prefix))
    return match


def migrate(db, version):
    code = SCHEMA.split('registerMigration("v' + str(version) + '-', 1)[1].split('migrator.registerMigration', 1)[0]
    blocks = [a or b for a, b in re.findall(r'try db.execute\(sql: (?:"""(.*?)"""|"([^"]+)")\)', code, re.S)]
    assert blocks, version
    if version == 15:
        blocks.append(RECALL)
    db.commit()
    if 'foreignKeyChecks: .deferred' in code:
        db.execute('PRAGMA foreign_keys=OFF')
    db.executescript('BEGIN;\n' + '\n'.join(blocks))
    assert not db.execute('PRAGMA foreign_key_check').fetchall()
    db.commit()
    db.execute('PRAGMA foreign_keys=ON')


REUNION = statement('ReunionRecall', 'WITH scope')
FRAME = statement('TimelineState', 'INSERT INTO storyTurnFrames')
SNAPSHOT = statement('TimelineState', 'INSERT INTO storyBranchSnapshots')
BEFORE = statement('TimelineState', 'SELECT b.payload')
SAVE_REPLY = statement('ReplyArchive', 'INSERT INTO storyReplyChoices')
RESTORE = statement('ReplyArchive', 'INSERT INTO storyTurns')
SELECT_REPLY = statement('ReplyRows', 'SELECT payload FROM storyReplyChoices')
HISTORY = statement('Turn', 'SELECT id, sequence')
CONTEXT = statement('Turn', 'SELECT s.roleName')
AUTHORSHIP = statement('GenerationRows', 'INSERT INTO storyTurns(id,sessionID,sequence,action,narration,consequence,messageJSON)')
FACTS = statement('BranchComparison', 'WITH ranked AS')
CHOICES = statement('ReplyRows', 'SELECT ordinal,payload FROM storyReplyChoices')


class Timeline(unittest.TestCase):
    def open(self):
        self.db = sqlite3.connect(self.path)
        self.addCleanup(self.db.close)
        self.db.execute('PRAGMA foreign_keys=ON')
        self.sql = self.db.execute

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / 'story.sqlite'
        self.open()
        self.db.executescript("CREATE TABLE books(id TEXT PRIMARY KEY,versionID TEXT); INSERT INTO books VALUES('b','v');")
        for version in range(10, 24):
            migrate(self.db, version)
        self.sql(INSERT, ('p', 'b', 'v', '合成书', 'original', '小满', '角色', '开篇', 1))
        self.sql("UPDATE storySessions SET customOpening='初见',profileJSON='{}' WHERE id='p'")
        for key, scope in [('local', 'p'), ('global', None)]:
            self.sql("INSERT INTO storyWorldBookEntries(id,sessionID,keywords,content,constant,priority,scanDepth,position,enabled) "
                     "VALUES(?,?,'[]','词条',1,1,2,'beforePreset',1)", (key, scope))
        self.sql("INSERT INTO storyRegexRules VALUES('r','p','name','a','b','display',1,1)")
        self.sql("INSERT INTO storyVariableSnapshots VALUES('p',?)", (b'{}',))
        for seq, name in enumerate(['小满', '秋霖'], 1):
            turn = 't' + str(seq)
            quote = name + '拿着钥匙。'
            self.sql(TURN, (turn, 'p', seq, '行动', quote, quote))
            self.sql(ORIGIN, (turn, 'mock'))
            self.sql(MEMORY['event'], (turn, 'possession', '钥匙', name, quote))
            self.sql(MEMORY['finish'], (turn,))
            self.sql("INSERT INTO storyRecallClips VALUES(?,?,?,0)", (turn, name, quote))
            for entry in ['local', 'global']:
                self.sql('INSERT INTO storyWorldBookActivations VALUES(?,?)', (turn, entry))
            self.sql("INSERT INTO storyAnalysisSummaries VALUES(?,?)", (turn, name))
            self.sql("INSERT INTO storyVectorMemory VALUES('p',?,?,'[1]','space')", (seq, name))
        self.db.commit()
        self.prior = self.contents()
        migrate(self.db, 24)
        self.db.close()
        self.open()

    def test_automatic_work_migration_only_adds_empty_local_reminders(self):
        migrate(self.db, 25)
        migrate(self.db, 26)
        before = self.contents()
        migrate(self.db, 27)
        after = self.contents()
        self.assertEqual(after.pop("storyAutomaticWork"), [])
        self.assertEqual(after, before)
        self.assertFalse(self.sql("PRAGMA foreign_key_check").fetchall())

    def test_scheduled_bindings_follow_snapshot_transactions_and_stay_branch_local(self):
        # Exercise the existing production snapshot statements. Swift tests cover
        # the Codable envelopes, actual task admission and value selection.
        store = (DOMAIN / 'LibraryStore.swift').read_text('utf-8')
        read, = re.findall(r'sql: "(SELECT snapshot FROM storyVariableSnapshots [^"]+)"', store)
        write, = re.findall(r'sql: """\s*(INSERT INTO storyVariableSnapshots\b.*?)"""', store, re.S)
        values = {'one.summary': '旧渡口', 'weather': '雨'}
        legacy = json.dumps(dict(sessionID='p', values=values)).encode()
        late = json.dumps(dict(sessionID='p', values=values, scheduledKeys=['one.summary'])).encode()
        child = json.dumps(dict(sessionID='c', values=values, scheduledKeys=['one.summary'])).encode()
        before = json.dumps(dict(variables=values, scheduledVariableKeys=['one.summary'])).encode()
        self.sql(write, ('p', legacy))
        for version in range(25, 28):
            migrate(self.db, version)
        self.assertEqual(self.sql(read, ('p',)).fetchone(), (legacy,))
        with self.db:
            self.sql(write, ('p', late))
            self.sql(SNAPSHOT, ('p', 'receipt', before))
            self.sql(FRAME, ('p', 2, 'receipt', 0))
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.sql(write, ('p', legacy))
            self.sql(FRAME, ('p', 2, 'receipt', 0))
        self.assertEqual(self.sql(read, ('p',)).fetchone(), (late,))
        with self.db:
            self.sql(FORK['session'], ('c', 3, 1, 'p'))
            self.sql(write, ('c', child))
            self.sql(write, ('p', legacy))
        self.db.close()
        self.open()
        self.assertEqual(self.sql(BEFORE, ('p', 2)).fetchone(), (before,))
        self.assertEqual(self.sql(read, ('p',)).fetchone(), (legacy,))
        self.assertEqual(self.sql(read, ('c',)).fetchone(), (child,))
        self.sql("DELETE FROM storySessions WHERE id='p'")
        self.assertEqual(self.sql(read, ('c',)).fetchone(), (child,))
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())

    def contents(self):
        return {table: self.sql('SELECT * FROM ' + table + ' ORDER BY 1,2').fetchall()
                for table, in self.sql("SELECT name FROM sqlite_master WHERE type='table'")}

    def frame(self, seq=2):
        self.sql(SNAPSHOT, ('p', 'key', b'prefix'))
        self.sql(FRAME, ('p', seq, 'key', 0))

    def test_hidden_and_named_transcript_metadata_remain_opaque_on_disk(self):
        # Supply raw envelope bytes, leaving their construction to native Codable tests.
        values = [b'{"kind":"system","hidden":true}', b'{"kind":"assistant","speaker":"A"}']
        header = b'{"chat_metadata":{"variables":{"bag":{"value":null}}},"opaque":[1,2]}'
        with self.db:
            self.sql(INSERT, ('x', None, None, '合成', 'original', '小满', '', '', 2))
            self.sql('UPDATE storySessions SET chatHeader=? WHERE id=?', (header, 'x'))
            self.sql(RESTORE, ('x1','x',1,'','隐藏','隐藏',None,None,values[0]))
            self.sql(AUTHORSHIP, ('x2','x',2,'','发言','发言',values[1]))
            self.sql(ORIGIN, ('x2','mock'))
            self.sql(FRAME, ('x',2,None,1))
            for index in (2,0):
                payload = json.dumps(dict(turn=dict(sequence=2, narration=str(index)))).encode()
                self.sql(SAVE_REPLY, ('x',2,index,payload))
        self.db.close()
        self.open()
        self.assertEqual([r[-1] for r in self.sql(HISTORY, ('x',))], values)
        self.assertEqual(self.sql('SELECT chatHeader FROM storySessions WHERE id=?',('x',)).fetchone()[0], header)
        self.assertEqual(self.sql(MEMORY['pending'], ('x',)).fetchall(), [('x2',2,'','发言','mock',values[1])])
        self.assertEqual([json.loads(r[1])['turn']['narration'] for r in self.sql(CHOICES,('x',2))], ['0','2'])
        self.assertEqual(self.sql(MEMORY['pending'], ('p',)).fetchall(), [])
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())

    def test_branch_comparison_shows_latest_verified_fact_and_its_quote(self):
        rows = self.sql(FACTS, ('p',)).fetchall()
        self.assertEqual(len(rows), 1)
        kind, subject, holder, quote, sequence, state = rows[0]
        self.assertEqual(state, 'done')
        self.assertEqual((kind, subject, sequence), ('possession','钥匙',2))
        self.assertIn(holder, quote)
        self.assertIn(quote, self.sql('SELECT narration FROM storyTurns WHERE id=?',('t2',)).fetchone()[0])
        self.assertEqual(self.sql(FACTS, ('missing',)).fetchall(), [])

    def test_partial_repair_replaces_only_its_verified_slot_in_comparison_and_rolls_back(self):
        migrate(self.db, 25)
        # v26 must preserve a pre-existing candidate, its selected frame, and
        # the two earlier owners without rewriting their turns.
        with self.db:
            self.frame()
            self.sql(SAVE_REPLY, ('p', 2, 1, b'other-reply'))
        prior = self.contents()
        migrate(self.db, 26)
        self.assertEqual(self.contents(), prior)
        old = self.sql(FACTS, ('p',)).fetchall()
        self.assertEqual(old, [('possession', '钥匙', '秋霖', '秋霖拿着钥匙。', 2, 'done')])
        quote = '林月拿着钥匙。'
        place = '林月来到石桥。'
        with self.db:
            self.sql(TURN, ('t3', 'p', 3, '观察', quote + place, '到达'))
            self.sql(ORIGIN, ('t3', 'mock'))
            self.sql(MEMORY['event'], ('t3', 'possession', '钥匙', '林月', quote))
        current = [('possession', '钥匙', '林月', quote, 3, 'pending')]
        self.assertEqual(self.sql(FACTS, ('p',)).fetchall(), current)
        self.assertEqual(self.sql(MEMORY['partial'], ('p', 3)).fetchall(),
                         [('t3', 3, 'possession', '钥匙', '林月', quote)])
        self.assertEqual(self.sql(MEMORY['partial'], ('p', 2)).fetchall(), [])
        self.assertEqual(self.sql(MEMORY['latest'], ('p', 2)).fetchone()[2], '秋霖')
        with self.assertRaisesRegex(RuntimeError, 'cancelled'), self.db:
            self.sql(MEMORY['event'], ('t3', 'location', '林月', '石桥', place))
            self.sql(MEMORY['finish'], ('t3',))
            raise RuntimeError('cancelled')
        self.db.close()
        self.open()
        self.assertEqual(self.sql(FACTS, ('p',)).fetchall(), current)
        self.assertEqual(self.sql(SELECT_REPLY, ('p', 2, 1)).fetchone(), (b'other-reply',))
        with self.db:
            self.sql(MEMORY['event'], ('t3', 'location', '林月', '石桥', place))
            self.sql(MEMORY['finish'], ('t3',))
        self.assertEqual(self.sql(FACTS, ('p',)).fetchall(), [
            ('location', '林月', '石桥', place, 3, 'done'),
            ('possession', '钥匙', '林月', quote, 3, 'done')])
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())

    def test_aba_same_turn_and_cast_never_reuses_a_revision(self):
        def revision():
            return self.sql("SELECT historyRevision FROM storySessions WHERE id='p'").fetchone()[0]
        before = revision()
        with self.db:
            for profile in ('{"name":"后"}','{}'):
                self.sql("UPDATE storySessions SET profileJSON=? WHERE id='p'", (profile,))
        self.assertEqual(revision(), before + 2)
        with self.db:
            self.sql(FRAME, ('p',3,None,0))
            self.sql(AUTHORSHIP, ('new','p',3,'','甲','甲',b'{}'))
            self.sql("DELETE FROM storyTurns WHERE id='new'")
            self.sql(AUTHORSHIP, ('new','p',3,'','甲','甲',b'{}'))
        self.assertEqual(revision(), before + 5)
        self.assertEqual(self.sql("SELECT COUNT(*) FROM storyTurnFrames WHERE sessionID='p' AND sequence=3").fetchone(), (1,))

    def test_upgrade_populated_dependencies_reopen_and_constraints(self):
        after = self.contents()
        for key, rows in self.prior.items():
            self.assertEqual([r[:len(rows[0])] for r in after[key]] if rows else after[key], rows, key)
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())
        with self.assertRaisesRegex(sqlite3.IntegrityError, 'immutable recall source'):
            self.sql("UPDATE storyTurns SET narration='错' WHERE id='t1'")
        with self.assertRaises(sqlite3.IntegrityError):
            self.sql(TURN, ('bad', 'p', 3, '', 'x', 'x'))
        self.assertEqual(self.sql('PRAGMA integrity_check').fetchone(), ('ok',))

    def test_bookless_survives_book_cascade_and_unpaired_messages(self):
        with self.db:
            self.sql(INSERT, ('chat', None, None, '空白', 'original', '我', '', '', 2))
            self.sql(RESTORE, ('g', 'chat', 1, '', '初次见面', '开场', None, None, b'{"kind":"assistant"}'))
            self.sql(RESTORE, ('u', 'chat', 2, '你好', '', '你好', None, None, b'{"kind":"user"}'))
        self.assertEqual([r[0] for r in self.sql(LIST)], ['chat', 'p'])
        self.assertTrue(self.sql(CONTEXT, ('chat',)).fetchone())
        self.assertTrue(self.sql(CHECK, ('chat', None, None, None, 2)).fetchone())
        self.assertEqual(self.sql(MEMORY['snapshot'], ('chat',)).fetchone(), (2, 0))
        with self.assertRaises(sqlite3.IntegrityError):
            self.sql(INSERT, ('broken', None, 'v', '标题', 'original', '我', '', '', 3))
        with self.db:
            self.sql("DELETE FROM books WHERE id='b'")
        self.assertEqual([r[0] for r in self.sql(LIST)], ['chat'])
        self.assertEqual([r[0] for r in self.sql(HISTORY, ('chat',))], ['g', 'u'])
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())

    def test_replacing_cascades_old_evidence_and_restores_quoted_candidate(self):
        with self.db:
            self.frame()
            self.sql(SAVE_REPLY, ('p', 2, 0, b'first'))
            self.sql("UPDATE storyTurnFrames SET selected=1 WHERE sessionID='p' AND sequence=2")
            self.sql("DELETE FROM storyTurns WHERE id='t2'")
            self.sql(TURN, ('other', 'p', 2, '行动', '无人出声。', '静'))
            self.sql(ORIGIN, ('other', 'mock'))
        self.db.close()
        self.open()
        self.assertEqual(self.sql(SELECT_REPLY, ('p', 2, 0)).fetchone(), (b'first',))
        self.assertEqual(self.sql(BEFORE, ('p', 2)).fetchone(), (b'prefix',))
        self.assertEqual(self.sql(MEMORY['latest'], ('p', 2)).fetchone()[2], '小满')
        for table in ['storyRecallClips', 'storyMemoryJobs', 'storyMemoryEvents', 'storyAnalysisSummaries', 'storyWorldBookActivations']:
            self.assertFalse(self.sql('SELECT 1 FROM ' + table + " WHERE turnID='t2'").fetchall())
        with self.db:
            self.sql("DELETE FROM storyTurns WHERE id='other'")
            self.sql(RESTORE, ('restored', 'p', 2, '行动', '秋霖拿着钥匙。', '归还', None, None, None))
            self.sql(ORIGIN, ('restored', 'mock'))
            self.sql(MEMORY['event'], ('restored', 'possession', '钥匙', '秋霖', '秋霖拿着钥匙。'))
            self.sql(MEMORY['finish'], ('restored',))
            self.sql("INSERT INTO storyRecallClips VALUES('restored','秋霖','秋霖拿着钥匙。',0)")
        self.assertEqual(self.sql(MEMORY['latest'], ('p', 2)).fetchone()[2], '秋霖')
        self.assertEqual(self.sql("SELECT historyRevision FROM storySessions WHERE id='p'").fetchone(), (4,))
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())

    def test_failed_replacement_and_incomplete_replacement_roll_back(self):
        with self.db:
            self.frame()
        original = self.contents()
        for broken in [True, False]:
            with self.assertRaises(sqlite3.IntegrityError), self.db:
                self.sql(SAVE_REPLY, ('p', 2, 0, b'old'))
                self.sql("DELETE FROM storyTurns WHERE id='t2'")
                if broken:
                    self.sql(TURN, ('oops', 'p', 2, '行动', '正文', '结果'))
                    self.sql(ORIGIN, ('oops', 'mock'))
                    self.sql(MEMORY['event'], ('oops', 'possession', '锁', '人', '不存在的原句'))
            self.assertEqual(self.contents(), original)

    def test_cut_excludes_future_reunion_trigger(self):
        self.sql(TURN, ('last', 'p', 3, '向前', '又见小满。', '重逢'))
        self.assertFalse(self.sql(REUNION, ('p', 2, '走', 2)).fetchall())
        self.assertEqual(self.sql(REUNION, ('p', 2, '走', 3)).fetchone()[0], 't1')

    def test_fork_keeps_prefix_timers_vectors_and_one_global(self):
        with self.db:
            self.sql(FORK['session'], ('c', 3, 1, 'p'))
            self.sql("INSERT INTO storyWorldBookEntries(id,sessionID,keywords,content,constant,priority,scanDepth,position,enabled) "
                     "VALUES('child-local','c','[]','词条',1,1,2,'beforePreset',1)")
            self.sql(FORK['turn'], ('clone', 'c', 't1'))
            for name in DEPENDENTS + ['summaries']:
                self.sql(FORK[name], ('clone', 't1'))
            for entry in ['child-local', 'global', 'local']:
                self.sql(FORK['activation'], ('clone', entry, 'c'))
            self.sql(FORK['vectors'], ('c', 'p', 1))
            self.sql("DELETE FROM storySessions WHERE id='p'")
        self.assertEqual(set(self.sql("SELECT entryID FROM storyWorldBookActivations")), {('child-local',), ('global',)})
        self.assertEqual(self.sql('SELECT text FROM storyAnalysisSummaries').fetchall(), [('小满',)])
        self.assertEqual(self.sql('SELECT turnSequence FROM storyVectorMemory').fetchall(), [(1,)])
        self.assertEqual(self.sql(MEMORY['latest'], ('c', 1)).fetchone()[2], '小满')
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())

    def test_deleted_local_timer_is_recovered_only_for_its_own_branch(self):
        timer = statement('TimelineState', 'SELECT a.entryID,MAX(t.sequence)')
        restore = statement('TimelineState', 'INSERT INTO storyWorldBookActivations')
        self.assertEqual(self.sql(timer, ('p', 1)).fetchall(), [('local', 1)])
        self.assertEqual(self.sql(timer, ('p', None)).fetchall(), [('local', 2)])
        with self.db:
            self.sql("DELETE FROM storyWorldBookEntries WHERE id='local'")
            self.assertEqual(self.sql(timer, ('p', None)).fetchall(), [])
            self.sql("INSERT INTO storyWorldBookEntries(id,sessionID,keywords,content,constant,priority,scanDepth,position,enabled) "
                     "VALUES('local','p','[]','本局',1,1,1,'beforePreset',1)")
            for entry in ['global', 'local', 'local']:
                self.sql(restore, ('p', 1, entry))
            self.sql(restore, ('not-this-branch', 2, 'local'))
        self.assertEqual(self.sql(timer, ('p', None)).fetchall(), [('local', 1)])
        self.assertEqual(self.sql("SELECT count(*) FROM storyWorldBookActivations WHERE entryID='global'").fetchone(), (2,))

    def test_legacy_baseline_freezes_once_in_the_matching_slot(self):
        freeze = statement('TimelineState', 'UPDATE storyTurnFrames SET legacyBaseline')
        key = ('p', 2)
        with self.db:
            self.sql("INSERT INTO storyTurnFrames(sessionID,sequence,selected) VALUES(?,?,1)", key)
            self.sql(freeze, (b'original', *key))
            self.sql(freeze, (b'later', *key))
            self.frame(1)
            self.sql(freeze, (b'never', 'p', 1))
        self.db.close()
        self.open()
        self.assertEqual(self.sql("SELECT sequence,selected,legacyBaseline FROM storyTurnFrames ORDER BY sequence").fetchall(),
                         [(1, 0, None), (2, 1, b'original')])

    def test_source_rules_preserve_legacy_rows_cascade_and_the_shared_order_clock(self):
        insert = ("INSERT INTO storyRegexRules(id,sessionID,name,pattern,replacement,stage,priority,enabled) "
                  "VALUES(?,?,?,?,?,?,1,?)")
        read = "SELECT rowid,* FROM storyRegexRules ORDER BY rowid"
        clock = "SELECT lastOrder FROM storyTavernOrderClock WHERE id=1"
        with self.db:
            self.sql(insert, ('g', None, '全局', 'b', 'c', 'promptHistory', 0))
            self.sql("UPDATE storyRegexRules SET rowid=42 WHERE id='g'")
            with self.assertRaises(sqlite3.IntegrityError):
                self.sql(insert, ('src', 'p', '写入', '桥', '石桥', 'source', 1))
        old = self.sql(read).fetchall()
        before = self.sql(clock).fetchone()[0]
        migrate(self.db, 25)
        self.assertEqual(self.sql(read).fetchall(), old)
        self.assertEqual(self.sql(clock).fetchone()[0], before)
        with self.db:
            self.sql(insert, ('src', 'p', '写入', '桥', '石桥', 'source', 1))
            with self.assertRaises(sqlite3.IntegrityError):
                self.sql(insert, ('x', None, '错误', 'a', 'b', 'unknown', 1))
            with self.assertRaises(sqlite3.IntegrityError):
                self.sql(insert, ('x', 'missing', '错误', 'a', 'b', 'display', 1))
            self.sql("INSERT INTO storyWorldBookEntries(id,keywords,content,constant,priority,scanDepth,position,enabled) "
                     "VALUES('after-rule','[]','词条',1,1,2,'beforePreset',1)")
        self.db.close()
        self.open()
        self.assertEqual(self.sql("SELECT stage,tavernOrder FROM storyRegexRules WHERE id='src'").fetchone(),
                         ('source', before + 1))
        self.assertEqual(self.sql("SELECT tavernOrder FROM storyWorldBookEntries WHERE id='after-rule'").fetchone(),
                         (before + 2,))
        with self.db:
            self.sql("DELETE FROM storySessions WHERE id='p'")
        self.assertEqual(self.sql(read).fetchall(), [row for row in old if row[2] is None])
        self.assertFalse(self.sql("PRAGMA foreign_key_check").fetchall())

    def test_legacy_and_new_rules_keep_tie_order_across_delete_reinsert_and_reopen(self):
        migrate(self.db, 25)
        select = "SELECT id,tavernOrder FROM storyRegexRules WHERE sessionID IS NULL OR sessionID='p' ORDER BY priority,tavernOrder,rowid"
        create = ("INSERT INTO storyRegexRules(id,sessionID,name,pattern,replacement,stage,priority,enabled) "
                  "VALUES(?,?,?,?,?,'display',1,1)")
        with self.db:
            self.sql(create, ('g', None, '第二步', 'b', 'c'))
            first, second = self.sql(select).fetchall()
            self.assertEqual((first[0], second[0]), ('r', 'g'))
            self.assertLess(first[1], second[1])
            self.sql("DELETE FROM storyRegexRules WHERE id='r'")
            self.sql(create, ('r', 'p', '第一步', 'a', 'b'))
            self.sql("UPDATE storyRegexRules SET tavernOrder=? WHERE id=?", (first[1], first[0]))
        self.db.close()
        self.open()
        self.assertEqual(self.sql(select).fetchall(), [first, second])
        self.assertEqual(self.sql("SELECT id FROM storyWorldBookEntries ORDER BY priority,tavernOrder").fetchall(),
                         [('local',), ('global',)])

    def test_shared_frames_prune_only_when_last_reference_is_removed(self):
        with self.db:
            self.frame(1)
            self.frame(2)
            self.sql(SAVE_REPLY, ('p', 2, 0, b'choice'))
            self.sql("DELETE FROM storyTurnFrames WHERE sessionID='p' AND sequence=2")
        self.assertEqual(self.sql('SELECT count(*) FROM storyBranchSnapshots').fetchone()[0], 1)
        self.assertFalse(self.sql('SELECT * FROM storyReplyChoices').fetchall())
        with self.db:
            self.sql("DELETE FROM storySessions WHERE id='p'")
        for table in ['storyBranchSnapshots', 'storyTurnFrames', 'storyReplyChoices']:
            self.assertFalse(self.sql('SELECT * FROM ' + table).fetchall())
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())


if __name__ == '__main__':
    unittest.main(verbosity=2)
