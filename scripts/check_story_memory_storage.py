"""Windows: python -B scripts/check_story_memory_storage.py (set PI_SCRATCH_DIR).
Executes production SQLite statements on disposable synthetic catalogs. The driver supplies
transactions and injects faults; it does not run Swift validation, prompts or Task cancellation.
"""
import os
import re
import sqlite3
import tempfile
import unittest
from pathlib import Path

from check_story_generation_storage import DOMAIN, ORIGIN, SCHEMA, SESSION, TURN, V10, V11, V12, V13

V14 = re.search(r'registerMigration\("v14-story-memory"\).*?"""(.*?)"""', SCHEMA, re.S)[1]
V26 = re.search(r'registerMigration\("v26-story-memory-evidence"\).*?"""(.*?)"""', SCHEMA, re.S)[1]
ROWS = (DOMAIN / 'StoryMemoryRows.swift').read_text('utf8')
SQL = dict(re.findall(r'private static let (\w+)SQL = """(.*?)"""', ROWS, re.S))


class Cancelled(Exception):
    """Synthetic exception at the last pre-commit boundary, not a Swift Task."""


class MemoryRepairSource(unittest.TestCase):
    def test_confirmation_reuses_the_selected_configuration(self):
        source = (DOMAIN / 'StoryMemoryRepair.swift').read_text('utf8')
        preview, confirmation = source.split('func runConfirmedMemoryRepair(', 1)
        confirmation, batch = confirmation.split('func batchRepairPendingMemories(', 1)
        self.assertIn('let configuration: StoryModelConfiguration', preview)
        self.assertIn('sequence: turn.sequence, configuration: configuration', preview)
        self.assertIn('completion(draft.configuration, draft.body)', confirmation)
        self.assertNotIn('endpoint: draft.endpoint', confirmation)
        self.assertIn('memoryDraft(job,configuration:configuration)', batch)
        self.assertIn('submitRepair(draft,completion:completion)', batch)
        self.assertIn('try await submitRepair(draft,completion:completion)', confirmation)
        self.assertIn('StoryModelTransport.structuredAnswer(configuration:config,body:body)', batch)


class MemoryStorage(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(dir=os.environ['PI_SCRATCH_DIR'])
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / 'synthetic.sqlite'
        self.open()
        self.db.executescript("CREATE TABLE books(id TEXT PRIMARY KEY,versionID TEXT);"
                              "INSERT INTO books VALUES('book','v');" + V10 + V11 + V12 + V13)
        for branch in ('a', 'b'):
            self.db.execute(SESSION, (branch, 'book', 'v', '合成', 'canon', '同名', '', '开篇', 1))
        self.turn('a', 1, '旧模型回合')
        self.db.executescript(V14)
        # The v24 read query retains message authorship. Keep every historical row as NULL.
        self.db.execute('ALTER TABLE storyTurns ADD COLUMN messageJSON BLOB')

    def open(self):
        self.db = sqlite3.connect(self.path)
        self.addCleanup(self.db.close)
        self.db.execute('PRAGMA foreign_keys=ON')

    def reopen(self):
        self.db.close()
        self.open()

    def turn(self, branch, seq, narration):
        tid = f'{branch}{seq}'
        with self.db:
            self.db.execute(TURN, (tid, branch, seq, '行动', narration, '结果'))
            self.db.execute(ORIGIN, (tid, '合成模型'))
        return tid

    def query(self, name, *args):
        if name in ('latest', 'gaps'):
            args = (*args, self.db.execute('SELECT COUNT(*) FROM storyTurns WHERE sessionID=?', (args[-1],)).fetchone()[0])
        return self.db.execute(SQL[name], args).fetchall()

    def test_reroll_ranks_only_the_retained_prefix(self):
        self.apply('a', self.turn('a', 2, '小满拿着钥匙。'), '小满拿着钥匙。',
                   [('possession', '钥匙', '小满', '小满拿着钥匙。')])
        self.apply('a', self.turn('a', 3, '秋霖拿着钥匙。'), '秋霖拿着钥匙。',
                   [('possession', '钥匙', '秋霖', '秋霖拿着钥匙。')])
        self.turn('a', 4, '未采用的版本')
        self.assertEqual(self.db.execute(SQL['latest'], ('a', 2)).fetchall(), [('possession', '钥匙', '小满', 2)])
        self.assertEqual(self.db.execute(SQL['latest'], ('a', 0)).fetchall(), [])
        self.assertEqual(self.db.execute(SQL['gaps'], (8192, 'a', 3)).fetchall(), [])
        self.assertEqual(self.query('latest', 'a'), [('possession', '钥匙', '秋霖', 3)])
        self.assertEqual(self.query('snapshot', 'a'), [(4, 2)])

    def apply(self, branch, tid, narration, facts=(), cancel=False):
        # The transaction and if/throw are the Python harness. All reads/writes are extracted SQL.
        with self.db:
            status = self.query('admission', branch, tid, narration.encode())
            if not status:
                raise ValueError('no matching job/body')
            if status == [('done',)]:
                return
            self.db.executemany(SQL['event'], [(tid, *fact) for fact in facts])
            self.assertEqual(self.db.execute(SQL['finish'], (tid,)).rowcount, 1)
            if cancel:
                raise Cancelled

    def test_v13_model_and_offline_not_backfilled(self):
        self.assertEqual(self.db.execute('SELECT * FROM storyModelOrigins').fetchall(), [('a1', '合成模型')])
        self.assertEqual(self.query('snapshot', 'a'), [(1, 0)])
        self.assertEqual(self.query('pending', 'a'), [])
        with self.assertRaises(ValueError):
            self.apply('a', 'a1', '旧模型回合')
        with self.db:
            self.db.execute(TURN, ('offline', 'a', 2, '行动', '离线', '结果'))
        self.turn('a', 3, '新回合')
        self.reopen()
        self.assertEqual(self.query('pending', 'a'), [('a3', 3, '行动', '新回合', '合成模型', None)])

    def test_v26_preserves_legacy_evidence_and_replays_only_verified_rows(self):
        old = '甲拿着钥匙。'
        tid = self.turn('a', 2, old)
        self.apply('a', tid, old, [('possession', '钥匙', '甲', old)])
        evidence = '林月来到石桥，林月浑身湿透。'
        pending = self.turn('a', 3, evidence)
        self.db.executescript('BEGIN;' + V26 + 'COMMIT;')
        self.assertEqual(self.query('latest', 'a'), [('possession', '钥匙', '甲', 2)])
        self.assertEqual(self.query('eventRevision', 'a'), [(1,)])
        with self.db:
            for kind, value in [('location', '石桥'), ('state', '浑身湿透')]:
                self.db.execute(SQL['event'], (pending, kind, '林月', value, evidence))
        self.reopen()
        self.assertEqual(self.query('eventRevision', 'a'), [(3,)])
        partial = [('a3', 3, kind, '林月', value, evidence) for kind, value in
                   [('location', '石桥'), ('state', '浑身湿透')]]
        self.assertEqual(self.query('partial', 'a', 3), partial)
        self.assertEqual(self.query('partial', 'a', 2), [])
        self.assertEqual(self.query('partial', 'b', 3), [])
        self.assertEqual(self.query('preview', 3, 'a'), [('a3', 3, '林月来', None, 2)])
        self.assertEqual(self.query('gaps', 8192, 'a'), [(3, evidence)])
        for args in [(pending, 'other', '林月', '猜测', evidence),
                     (pending, 'location', '林月', '码头', evidence),
                     (pending, 'event', '林月', '拾起灯笼', '不存在的证据'),
                     (tid, 'event', '甲', '拿着钥匙', old)]:
            with self.subTest(args=args), self.assertRaises(sqlite3.IntegrityError), self.db:
                self.db.execute(SQL['event'], args)
        for bad in ['DELETE FROM storyMemoryEvents', "UPDATE storyMemoryEvents SET value='替换'"]:
            with self.subTest(sql=bad), self.assertRaises(sqlite3.IntegrityError), self.db:
                self.db.execute(bad)
        with self.db:
            self.db.execute(SQL['event'], (pending, 'event', '林月', '来到石桥', evidence))
            self.db.execute(SQL['finish'], (pending,))
        self.assertEqual(self.query('partial', 'a', 3), [])
        self.assertEqual(len(self.query('latest', 'a')), 4)
        with self.db:
            self.db.execute("DELETE FROM storySessions WHERE id='a'")
        self.assertEqual(self.db.execute('SELECT * FROM storyMemoryEvents').fetchall(), [])
        self.assertEqual(self.db.execute('PRAGMA foreign_key_check').fetchall(), [])

    def test_pending_insert_fault_rolls_back_turn_and_origin(self):
        self.db.execute("CREATE TEMP TRIGGER fault BEFORE INSERT ON storyMemoryJobs BEGIN SELECT RAISE(ABORT,'fault'); END")
        with self.assertRaisesRegex(sqlite3.IntegrityError, 'fault'):
            self.turn('a', 2, '未提交')
        self.reopen()
        self.assertEqual(self.query('snapshot', 'a'), [(1, 0)])
        self.assertEqual(self.db.execute('SELECT turnID FROM storyModelOrigins').fetchall(), [('a1',)])
        self.assertEqual(self.query('pending', 'a'), [])

    def test_exchange_return_late_replay_and_sibling(self):
        first = '甲把钥匙交给乙。乙把地图交给甲。'
        last = '乙把钥匙还给甲。甲把地图还给乙。'
        self.turn('a', 2, first)
        self.turn('a', 3, last)
        other = '甲拿着地图。'
        self.turn('b', 1, other)
        self.apply('b', 'b1', other, [('possession', '地图', '甲', other)])
        returned = [('possession', '钥匙', '甲', '乙把钥匙还给甲。'), ('possession', '地图', '乙', '甲把地图还给乙。')]
        self.apply('a', 'a3', last, returned)
        self.apply('a', 'a2', first, [('possession', '钥匙', '乙', '甲把钥匙交给乙。'),
                                       ('possession', '地图', '甲', '乙把地图交给甲。')])
        self.apply('a', 'a3', last, returned)
        self.reopen()
        self.assertEqual(set(self.query('latest', 'a')), {(k, s, v, 3) for k, s, v, _ in returned})
        self.assertIn((2, 'possession', '钥匙', '甲把钥匙交给乙。'), self.query('history', 'a', 4, '钥匙', '钥匙'))
        self.assertEqual(self.query('latest', 'b'), [('possession', '地图', '甲', 1)])
        self.assertEqual(self.query('snapshot', 'a'), [(3, 2)])
        self.assertEqual(self.query('snapshot', 'b'), [(1, 1)])

    def test_knowledge_holders_namesakes_and_promises(self):
        heard = '【东村阿青】知道钥匙在南门。'
        agreed = '【东村阿青】答应甲明日在码头会面。'
        text = heard + agreed + '西村阿青不在场。'
        facts = [('knowledge', '东村阿青｜钥匙｜在｜南门', '已知', heard),
                 ('promise', '东村阿青｜甲｜明日｜码头｜会面', '已约定', agreed)]
        self.turn('b', 1, text)
        self.apply('b', 'b1', text, facts)
        later = '【西村阿青】知道地图在北门。'
        self.turn('b', 2, later)
        self.apply('b', 'b2', later, [('knowledge', '西村阿青｜地图｜在｜北门', '已知', later)])
        self.assertEqual(set(self.query('latest', 'b')), {(k, s, v, 1) for k, s, v, _ in facts} |
                         {('knowledge', '西村阿青｜地图｜在｜北门', '已知', 2)})
        self.assertEqual(self.query('latest', 'a'), [])

    def test_relay_and_sight_do_not_promote_location_or_populate_absentee(self):
        # SQLite projection test, not a surrogate for the Swift sentence verifier or UI.
        relay = ('knowledge', '我｜转述｜阿朔｜《雾钟校时簿》藏在木箱中', '听闻未证', '我听阿朔说，《雾钟校时簿》藏在木箱中。')
        sight = ('knowledge', '我｜亲见｜《雾钟校时簿》放在桌上', '亲见', '我亲眼看见《雾钟校时簿》放在桌上。')
        for seq, fact in [(1, relay), (2, sight)]:
            body = ('阿绫还在楼下擦拭钟摆。' if seq == 1 else '') + fact[3]
            self.apply('b', self.turn('b', seq, body), body, [fact])
        for seq in range(3, 11):
            self.apply('b', self.turn('b', seq, '钟摆掠过刻线。'), '钟摆掠过刻线。')
        self.reopen()
        self.assertEqual(set(self.query('latest', 'b')), {(*relay[:3], 1), (*sight[:3], 2)})
        self.assertEqual(set(self.query('history', 'b', 3, '阿绫', '阿绫')),
                         {(1, relay[0], relay[1], relay[3]), (2, sight[0], sight[1], sight[3])})
        self.assertEqual(self.query('latest', 'a'), [])
        self.assertEqual(self.query('snapshot', 'b'), [(10, 10)])

    def test_forged_utf8_body_evidence_duplicates_atomic(self):
        text = '她留下了café。'
        self.turn('a', 2, text)
        for branch, tid, body in [('b', 'a2', text), ('a', 'wrong', text), ('a', 'a2', text.replace('é', 'e\u0301'))]:
            with self.subTest(branch=branch, tid=tid, body=body), self.assertRaises(ValueError):
                self.apply(branch, tid, body)
        good = ('knowledge', '她', 'café', 'café')
        for bad in [('promise', '她', '咖啡', 'cafe\u0301'), good, ('possession', '杯子', '她', '杜撰')]:
            with self.subTest(bad=bad), self.assertRaises(sqlite3.IntegrityError):
                self.apply('a', 'a2', text, [good, bad])
            self.assertEqual(self.db.execute('SELECT * FROM storyMemoryEvents').fetchall(), [])
            self.assertEqual(self.query('snapshot', 'a'), [(2, 0)])
            self.assertEqual(len(self.query('pending', 'a')), 1)

    def test_cancellation_after_done_rolls_back_and_can_retry(self):
        self.turn('b', 1, '舟收信。')
        fact = ('possession', '信', '舟', '舟收信')
        with self.assertRaises(Cancelled):
            self.apply('b', 'b1', '舟收信。', [fact], cancel=True)
        self.reopen()
        self.assertEqual(self.db.execute('SELECT * FROM storyMemoryEvents').fetchall(), [])
        self.assertEqual(self.query('pending', 'b'), [('b1', 1, '行动', '舟收信。', '合成模型', None)])
        self.assertEqual(self.query('snapshot', 'b'), [(1, 0)])
        self.apply('b', 'b1', '舟收信。', [fact])
        self.assertEqual(self.query('snapshot', 'b'), [(1, 1)])
        for invalid in ["UPDATE storyMemoryJobs SET state='pending'", 'DELETE FROM storyMemoryJobs',
                        'DELETE FROM storyMemoryEvents', "UPDATE storyMemoryEvents SET value='别人'"]:
            with self.subTest(sql=invalid), self.assertRaises(sqlite3.IntegrityError), self.db:
                self.db.execute(invalid)

    def test_old_pending_gap_full_original_or_over_budget_recover_after_reopen(self):
        huge = '远' * 3000
        for i, body in enumerate(['舟拾信。', '未整理的小回合。', huge] + ['后续'] * 8, 1):
            self.turn('b', i, body)
            if i == 1:
                self.apply('b', 'b1', body, [('possession', '信', '舟', body)])
            elif 4 <= i <= 10:
                self.apply('b', f'b{i}', body)
        self.reopen()
        self.assertEqual(self.query('snapshot', 'b'), [(11, 8)])
        self.assertEqual(self.query('latest', 'b'), [('possession', '信', '舟', 1)])
        # NULL for an old turn signals mandatory refusal, not an empty or truncated excerpt.
        self.assertEqual(self.query('gaps', 8192, 'b'), [(2, '未整理的小回合。'), (3, None), (11, '后续')])
        self.assertEqual(self.query('gaps', 8192, 'a'), [])  # same book, different session
        self.assertEqual(self.query('gaps', 5, 'b')[-1], (11, None))  # recent also bounded in UTF-8, never truncated
        self.assertEqual([r[1] for r in self.query('pending', 'b')], [2, 3, 11])
        self.apply('b', 'b3', huge)
        self.assertEqual(self.query('gaps', 8192, 'b'), [(2, '未整理的小回合。'), (11, '后续')])
        self.apply('b', 'b2', '未整理的小回合。')
        self.apply('b', 'b11', '后续')
        self.assertEqual(self.query('gaps', 8192, 'b'), [])
        self.assertEqual(self.query('snapshot', 'b'), [(11, 11)])

    def test_cascade_pending_done_and_late_completion(self):
        for branch, seq in [('a', 2), ('b', 1)]:
            tid = self.turn(branch, seq, '舟收信。')
            self.apply(branch, tid, '舟收信。', [('possession', '信', '舟', '舟收信')])
        self.turn('a', 3, '尚待整理')
        with self.db:
            self.db.execute('DELETE FROM storySessions WHERE id=?', ('a',))
        self.reopen()
        self.assertEqual(self.query('snapshot', 'a'), [])
        with self.assertRaises(ValueError):
            self.apply('a', 'a3', '尚待整理')
        self.assertEqual(self.db.execute('SELECT turnID,state FROM storyMemoryJobs').fetchall(), [('b1', 'done')])
        self.assertEqual(self.db.execute('SELECT turnID FROM storyMemoryEvents').fetchall(), [('b1',)])
        self.assertEqual(self.query('latest', 'b'), [('possession', '信', '舟', 1)])
        self.assertEqual(self.db.execute('PRAGMA foreign_key_check').fetchall(), [])


if __name__ == '__main__':
    unittest.main(verbosity=2)
