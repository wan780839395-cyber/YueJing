"""Cross-check actual story SQL against an upgraded database, using only synthetic data.

Run from the repository root: python -B scripts/check_story_integration.py
This does not invoke Swift, GRDB, user files, scripts in imported content, or a model.
"""
import re
import sqlite3
import unittest

import check_story_timeline_storage as history


def statements():
    """Static query literals used by Story domain rows and their LibraryStore callers."""
    pattern = re.compile(r'(?:(?:sql:\s*)|(?:\b\w*(?:SQL|Sql|Statement)\s*=\s*))'
                         r'(?:"""(.*?)"""|"((?:[^"\\]|\\.)*)")', re.S)
    for path in [*sorted(history.DOMAIN.glob('Story*.swift')), history.DOMAIN / 'LibraryStore.swift']:
        source = path.read_text('utf-8')
        for match in pattern.finditer(source):
            sql = (match[1] or match[2] or '').strip()
            if not re.search(r'\bstory\w+', sql, re.I) or r'\(' in sql:
                continue
            if re.match(r'(?:SELECT|WITH|INSERT|DELETE|UPDATE|REPLACE)\b', sql, re.I):
                yield path.name, source.count('\n', 0, match.start()) + 1, sql


def production(unit, prefix):
    return history.statement(unit, prefix)


class Integration(unittest.TestCase):
    def setUp(self):
        self.fixture = history.Timeline()
        self.addCleanup(self.fixture.doCleanups)
        self.fixture.setUp()
        self.db = self.fixture.db
        self.sql = self.db.execute
        for version in (25, 26, 27):
            history.migrate(self.db, version)

    def test_migrated_database_can_prepare_every_static_story_statement(self):
        files = set()
        total = 0
        for path, line, sql in statements():
            files.add(path)
            with self.subTest(file=path, line=line):
                self.sql('EXPLAIN ' + sql, [None] * sql.count('?')).fetchall()
                total += 1
        self.assertFalse({'StoryReplyRows.swift', 'StoryAnalysisInvalidation.swift', 'StoryMemoryRows.swift',
                          'StoryGenerationRows.swift', 'StoryTimelineState.swift', 'LibraryStore.swift'} - files)
        self.assertEqual(self.sql('PRAGMA integrity_check').fetchone(), ('ok',))
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())
        print(f'Prepared {total} static story queries across {len(files)} source files.')

    @staticmethod
    def store_method(method):
        source = (history.DOMAIN / 'LibraryStore.swift').read_text('utf-8')
        return source.split('func ' + method + '(', 1)[1].split('    }\n\n', 1)[0]

    def store_query(self, method, prefix):
        block = self.store_method(method)
        matches = [query for path, _, query in statements()
                   if path == 'LibraryStore.swift' and query in block and query.startswith(prefix)]
        self.assertEqual(len(set(matches)), 1, method)
        return matches[0]

    def test_pending_work_recovers_oldest_origin_and_rejects_late_receipts(self):
        put = production('AutomaticWork', 'INSERT INTO storyAutomaticWork(')
        read = production('AutomaticWork', 'SELECT w.slot, w.status')
        retry = production('AutomaticWork', 'UPDATE storyAutomaticWork SET status=')
        finish = production('AutomaticWork', 'DELETE FROM storyAutomaticWork WHERE sessionID=? AND slot=? AND review=')
        with self.db:
            self.sql(put, ('p', 'person.1', 't1', 'queued', 'r1'))
            self.sql(put, ('p', 'world', 't1', 'queued', 'r1'))
            self.sql(retry, ('partial', 1, 'p', 'world', 'r1'))
            self.sql(put, ('p', 'world', 't2', 'queued', 'r2'))
            self.sql(put, ('p', 'person.1', 't2', 'queued', 'r2'))
            self.sql(put, ('p', 'stage.hash', 't2', 'queued', 'r2'))
            self.sql(retry, ('budget', None, 'p', 'world', 'r2'))
            self.sql(finish, ('p', 'person.1', 'r2'))
            self.assertEqual(self.sql(finish, ('p', 'world', 'r1')).rowcount, 0)
            self.assertEqual(self.sql(retry, ('changed', 2, 'p', 'world', 'r1')).rowcount, 0)
        self.db.close()
        self.fixture.open()
        self.db = self.fixture.db
        self.sql = self.db.execute
        self.assertEqual(self.sql(read, ('p',)).fetchall(), [
            ('world', 'budget', 1, 1, 't1', 'r2'), ('stage.hash', 'queued', None, 2, 't2', 'r2')])
        with self.assertRaisesRegex(RuntimeError, 'cancel'), self.db:
            self.sql(finish, ('p', 'world', 'r2'))
            raise RuntimeError('cancel')
        self.assertEqual(len(self.sql(read, ('p',)).fetchall()), 2)
        with self.db:
            self.sql(finish, ('p', 'stage.hash', 'r2'))
            self.sql(finish, ('p', 'world', 'r2'))
        self.assertEqual(self.sql(read, ('p',)).fetchall(), [])

    def test_scene_ticket_is_bound_to_the_saved_tip_without_retargeting_a_paid_reply(self):
        tip = self.store_query('pendingStoryAssistance', 'SELECT id FROM storyTurns')
        put = production('AutomaticWork', 'INSERT INTO storyAutomaticWork(')
        read = production('AutomaticWork', 'SELECT w.slot, w.status')
        finish = production('AutomaticWork', 'DELETE FROM storyAutomaticWork WHERE sessionID=? AND slot=? AND review=')
        with self.db:
            self.sql(history.TURN, ('t3', 'p', 3, '登船', '遇到船主', '船主'))
            self.sql(put, ('p', 'scene.cast', 't3', 'partial', 'initial'))
            self.assertEqual(self.sql(tip, ('p',)).fetchone(), ('t3',))
            self.sql(history.TURN, ('t4', 'p', 4, '渡江', '到岸', '到岸'))
            self.assertEqual(self.sql(tip, ('p',)).fetchone(), ('t4',))
            self.assertEqual(self.sql(read, ('p',)).fetchall(), [('scene.cast', 'partial', None, 3, 't3', 'initial')])
            self.assertIn('$0.slot == StoryAutomaticTicket.cast && $0.origin != tip',
                          self.store_method('pendingStoryAssistance'))
            with self.assertRaises(sqlite3.IntegrityError):
                self.sql("UPDATE storyAutomaticWork SET turnID='t4' WHERE sessionID='p'")
            self.assertEqual(self.sql(finish, ('p', 'scene.cast', 'initial')).rowcount, 1)
            self.sql(put, ('p', 'scene.cast', 't4', 'queued', 'next'))
            self.assertEqual(self.sql(finish, ('p', 'scene.cast', 'initial')).rowcount, 0)
            self.assertEqual(self.sql(read, ('p',)).fetchall(), [('scene.cast', 'queued', None, 4, 't4', 'next')])

    def test_capacity_skip_protects_newer_reviews_siblings_and_committed_story(self):
        put = production('AutomaticWork', 'INSERT INTO storyAutomaticWork(')
        skip = production('AutomaticWork', 'DELETE FROM storyAutomaticWork WHERE status=?')
        read = production('AutomaticWork', 'SELECT w.slot, w.status')
        before = self.sql('SELECT * FROM storyTurns ORDER BY sequence').fetchall()
        with self.db:
            self.sql(put, ('p', 'stage.3.a', 't1', 'context', 'v1'))
            self.sql(put, ('p', 'world', 't1', 'budget', 'v1'))
            self.sql(put, ('p', 'stage.5.b', 't2', 'context', 'v2'))
            self.sql(put, ('p', 'stage.3.a', 't2', 'queued', 'v2'))
            for group, key, origin, rev in [('p', 'stage.3.a', 't1', 'v1'), ('p', 'stage.3.a', 't1', 'v2'),
                                             ('q', 'stage.5.b', 't2', 'v2'), ('p', 'stage.5.b', 't1', 'v2')]:
                self.assertEqual(self.sql(skip, ('context', group, key, origin, rev)).rowcount, 0)
            accepted = ('context', 'p', 'stage.5.b', 't2', 'v2')
            self.assertEqual(self.sql(skip, accepted).rowcount, 1)
            self.assertEqual(self.sql(skip, accepted).rowcount, 0)
        self.assertEqual([r[0] for r in self.sql(read, ('p',))], ['stage.3.a', 'world'])
        self.assertEqual(before, self.sql('SELECT * FROM storyTurns ORDER BY sequence').fetchall())

    def test_waiting_cancellation_follows_the_same_need_across_review_only(self):
        put = production('AutomaticWork', 'INSERT INTO storyAutomaticWork(')
        live = production('AutomaticWork', 'SELECT slot FROM storyAutomaticWork')
        cancel = production('AutomaticWork', 'DELETE FROM storyAutomaticWork WHERE sessionID=? AND slot=? AND turnID=')
        slots = lambda token: {row[0] for row in self.sql(live, ('p', token))}
        with self.db:
            self.sql(put, ('p', 'person.1', 't1', 'queued', 'older'))
            self.sql(put, ('p', 'person.1', 't2', 'queued', 'newer'))
            self.sql(put, ('p', 'world', 't2', 'queued', 'newer'))
            self.assertEqual(slots('older'), set())
            self.assertEqual(slots('newer'), {'person.1', 'world'})
            self.assertEqual(self.sql(cancel, ('p', 'person.1', 't1')).rowcount, 1)
            self.assertEqual(slots('newer'), {'world'})
            self.sql(put, ('p', 'person.1', 't2', 'queued', 'other'))
            self.assertEqual(self.sql(cancel, ('p', 'person.1', 't1')).rowcount, 0)
            self.assertEqual(slots('other'), {'person.1'})

    def test_pending_work_is_branch_owned_and_follows_replacement_and_rewind(self):
        put = production('AutomaticWork', 'INSERT INTO storyAutomaticWork(')
        read = production('AutomaticWork', 'SELECT w.slot, w.status')
        absent = production('AutomaticWork', 'UPDATE storyAutomaticWork SET review=')
        with self.db:
            self.sql(history.INSERT, ('q', None, None, '另一分支', 'original', '小满', '', '', 3))
            self.sql(history.TURN, ('q1', 'q', 1, '行动', '另一条线', '另一条线'))
            self.sql(put, ('q', 'world', 'q1', 'queued', 'qreview'))
            self.sql(put, ('p', 'world', 't1', 'queued', 'r1'))
            self.sql(put, ('p', 'stage.hash', 't2', 'queued', 'r1'))
            self.sql(put, ('p', 'person.1', 't2', 'queued', 'r1'))
            self.sql(absent, ('r2', 'absent', 'p', 'person.1'))
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.sql(put, ('p', 'wrong-branch', 'q1', 'queued', 'r2'))
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.sql("UPDATE storyAutomaticWork SET turnID='q1' WHERE sessionID='p'")
        self.assertIn(('person.1', 'absent', None, 2, 't2', 'r2'), self.sql(read, ('p',)).fetchall())
        with self.db:
            self.sql("UPDATE storyTurns SET action=action WHERE id='t2'")
            self.assertEqual(len(self.sql(read, ('p',)).fetchall()), 3)
            self.sql("UPDATE storyTurns SET action='回头' WHERE id='t2'")
            self.assertEqual(self.sql(read, ('p',)).fetchall(), [('world', 'queued', None, 1, 't1', 'r1')])
            self.sql(put, ('p', 'person.2', 't2', 'queued', 'r3'))
            self.sql("DELETE FROM storyTurns WHERE id='t2'")
            self.assertEqual(self.sql(read, ('p',)).fetchall(), [('world', 'queued', None, 1, 't1', 'r1')])
            self.sql("DELETE FROM storySessions WHERE id='p'")
        self.assertEqual(self.sql(read, ('p',)).fetchall(), [])
        self.assertEqual(self.sql(read, ('q',)).fetchall(), [('world', 'queued', None, 1, 'q1', 'qreview')])
        self.assertFalse(self.sql("PRAGMA foreign_key_check").fetchall())

    def test_director_or_variable_only_edits_restore_reminders_without_authorizing_old_inputs(self):
        put = production('AutomaticWork', 'INSERT INTO storyAutomaticWork(')
        read = production('AutomaticWork', 'SELECT w.slot, w.status')
        live = production('AutomaticWork', 'SELECT slot FROM storyAutomaticWork')
        restore = production('AutomaticWork', 'INSERT OR IGNORE INTO storyAutomaticWork(')
        annotate = self.store_query('attachStoryIllustration', 'UPDATE storyTurns SET narration=')
        variable = production('MessageVariables', 'UPDATE storyTurns SET messageJSON=')
        for name in ('MessageVariables', 'PluginTranscript'):
            self.assertIn('StoryAutomaticRows.updatingMetadata(', history.source(name))
        self.assertIn('StoryAutomaticRows.updatingMetadata(', self.store_method('attachStoryIllustration'))
        with self.db:
            self.sql(history.TURN, ('t3', 'p', 3, '翻页', '雨声', '雨声'))
            self.sql(put, ('p', 'world', 't2', 'budget', 'r0'))
            self.sql(put, ('p', 'person.1', 't3', 'budget', 'r0'))
        for index, (query, args) in enumerate([
                (annotate, ('雨声 [img: rain]', 'p', 't3', '雨声 [img: rain]')),
                (variable, (b'{"variables":{"color":"blue"}}', 'p', 't3', 3))]):
            with self.db:
                held = [row for row in self.sql(read, ('p',)) if row[3] >= 3]
                self.assertEqual(self.sql(query, args).rowcount, 1)
                self.assertEqual(self.sql(read, ('p',)).fetchall(), [('world', 'budget', None, 2, 't2', 'r0')])
                for slot, _, attempt, _, origin, _ in held:
                    self.sql(restore, ('p', slot, origin, 'changed', attempt, 'r' + str(index + 1)))
                self.assertEqual(self.sql(live, ('p', 'r0')).fetchall(), [('world',)])
                self.assertEqual(self.sql(live, ('p', 'r' + str(index + 1))).fetchall(), [('person.1',)])
        self.assertFalse(self.sql(live, ('p', 'r1')).fetchall())
        self.assertEqual(self.sql(read, ('p',)).fetchall()[-1], ('person.1', 'changed', None, 3, 't3', 'r2'))

    def test_pending_work_before_the_edit_is_kept_but_later_slots_are_retired(self):
        put = production('AutomaticWork', 'INSERT INTO storyAutomaticWork(')
        read = production('AutomaticWork', 'SELECT w.slot, w.status')
        self.sql(history.TURN, ('t3', 'p', 3, '继续', '旧线', '旧线'))
        for index in range(1, 4):
            self.sql(put, ('p', 'person.' + str(index), 't' + str(index), 'queued', 'r1'))
        with self.db:
            self.sql("UPDATE storyTurns SET messageJSON=? WHERE id='t2'", (b'{}',))
        self.assertEqual(self.sql(read, ('p',)).fetchall(), [('person.1', 'queued', None, 1, 't1', 'r1')])
        with self.db:
            self.sql(put, ('p', 'world', 't3', 'queued', 'r2'))
            self.sql("DELETE FROM storyTurns WHERE id='t2'")
        self.assertEqual(self.sql(read, ('p',)).fetchall(), [('person.1', 'queued', None, 1, 't1', 'r1')])

    def test_portrait_position_follows_local_turns_and_distinguishes_empty_from_deleted(self):
        position = self.store_query('currentStorySequence', 'SELECT COALESCE')
        self.sql(history.INSERT, ('q', None, None, '空档', 'original', '小满', '', '', 3))
        self.assertEqual(self.sql(position, ('q',)).fetchone(), (0,))
        self.assertEqual(self.sql(position, ('p',)).fetchone(), (2,))
        self.sql(history.TURN, ('other-3', 'q', 3, '行动', '另一条线', '另一条线'))
        self.assertEqual(self.sql(position, ('q',)).fetchone(), (3,))
        self.assertEqual(self.sql(position, ('p',)).fetchone(), (2,))
        self.sql("DELETE FROM storyTurns WHERE sessionID='q'")
        self.assertEqual(self.sql(position, ('q',)).fetchone(), (0,))
        self.sql("DELETE FROM storySessions WHERE id='q'")
        self.assertIsNone(self.sql(position, ('q',)).fetchone())

    def test_stage_analysis_uses_the_original_revision_and_entire_committed_tail(self):
        validation = self.store_query('analysisRevision', 'SELECT historyRevision')
        self.assertIn('owner.isSameCast(as: try StoryWorldBookOwnership.session(owner.id, in: db))',
                      self.store_method('analysisRevision'))
        self.assertIn('analysisRevision(owner: owner, count: count, in: db) == revision',
                      self.store_method('validateStoryAnalysis'))
        pending = self.store_method('currentAutomaticWork')
        self.assertIn('Self.analysisRevision(owner: batch.owner, count: batch.turn.sequence, in: db)', pending)
        self.assertIn('StoryWorldJournal.isDirectorAnnotation(tip, in: frame, sessionID: batch.sessionID,', pending)
        self.assertIn(r'return slots.subtracting(batch.rules.map(\.slot))', pending)
        self.sql(history.INSERT, ('j', None, None, '整理', 'original', '小满', '', '', 3))
        self.sql(history.TURN, ('j1', 'j', 1, '过桥', '雨桥', '雨桥'))
        self.sql(history.TURN, ('j2', 'j', 2, '歇息', '山门', '山门'))
        original = self.sql(validation, ('j', 2)).fetchone()[0]
        self.assertIsNone(self.sql(validation, ('j', 1)).fetchone())
        self.sql("UPDATE storyTurns SET narration='旧线已被改写' WHERE sessionID='j' AND sequence=1")
        changed = self.sql(validation, ('j', 2)).fetchone()[0]
        self.assertGreater(changed, original)
        self.sql(history.TURN, ('j3', 'j', 3, '动作', '下一幕', '下一幕'))
        self.assertIsNone(self.sql(validation, ('j', 2)).fetchone())
        self.assertIsNotNone(self.sql(validation, ('j', 3)).fetchone())
        self.assertIsNone(self.sql(validation, ('missing', 0)).fetchone())

    def test_queued_shot_and_world_job_can_detect_same_slot_rewrites_and_rewind(self):
        check = self.store_method('isCurrentIllustrationSource')
        self.assertIn('Self.illustrationSource(sessionID, source.sequence, in: db)', check)
        self.assertIn('source.identifies(current) && source.contentDigest == current.contentDigest', check)
        # Queued checks and the pre-send cinema projection must read the
        # same saved reply, including its current speaker and swipe.
        self.assertIn('illustrationTurn(sessionID, sequence, in: db).map { StoryIllustrationSource(turn: $0) }',
                      self.store_method('illustrationSource'))
        projection = self.store_method('directCinemaPage')
        self.assertIn('Self.illustrationTurn(sessionID, source.sequence, in: db)', projection)
        self.assertIn('source.identifies(current), source.contentDigest == current.contentDigest', projection)
        prose = self.store_query('illustrationTurn', 'SELECT narration')
        revision = self.store_query('worldTip', 'SELECT historyRevision')
        tip = self.store_query('worldTip', 'SELECT id FROM storyTurns')
        self.sql(history.INSERT, ('q', None, None, '分支', 'original', '小满', '', '', 3))
        self.sql(history.TURN, ('q1', 'q', 1, '继续', '雨桥', '雨桥'))
        self.sql(history.TURN, ('q2', 'q', 2, '继续', '山门', '山门'))
        old = self.sql(revision, ('q',)).fetchone()[0]
        self.assertEqual(self.sql(tip, ('q',)).fetchone(), ('q2',))
        self.assertEqual(self.sql(prose, ('q', 1)).fetchone(), ('雨桥', 'q1', 1, '继续', None))
        self.sql("UPDATE storyTurns SET narration='雪桥' WHERE id='q1'")
        self.assertGreater(self.sql(revision, ('q',)).fetchone()[0], old)
        self.assertEqual(self.sql(prose, ('q', 1)).fetchone(), ('雪桥', 'q1', 1, '继续', None))
        self.sql("UPDATE storyTurns SET messageJSON=? WHERE id='q1'", (b'{"speakerName":"new speaker"}',))
        self.assertEqual(self.sql(prose, ('q', 1)).fetchone(),
                         ('雪桥', 'q1', 1, '继续', b'{"speakerName":"new speaker"}'))
        self.assertEqual(self.sql(prose, ('p', 1)).fetchone()[:3], ('小满拿着钥匙。', 't1', 1))
        self.assertEqual(self.sql(tip, ('q',)).fetchone(), ('q2',))
        self.sql("DELETE FROM storyTurns WHERE id='q2'")
        self.assertEqual(self.sql(tip, ('q',)).fetchone(), ('q1',))
        self.assertIsNone(self.sql(prose, ('q', 2)).fetchone())
        self.assertEqual(self.sql(tip, ('p',)).fetchone(), ('t2',))

    def test_director_reads_preceding_moments_in_order_and_never_the_future_or_a_neighbor(self):
        preceding = self.store_query('storyIllustrationContext', 'SELECT id, sequence')
        self.sql(history.INSERT, ('q', None, None, '分支', 'original', '小满', '', '', 3))
        self.sql(history.TURN, ('q1', 'q', 1, '继续', '不在此线', '不在此线'))
        self.sql(history.TURN, ('t3', 'p', 3, '继续', '未来', '未来'))
        self.assertEqual([row[0] for row in self.sql(preceding, ('p', 3))], ['t2', 't1'])
        self.assertEqual([row[0] for row in self.sql(preceding, ('p', 2))], ['t1'])
        self.assertEqual(self.sql(preceding, ('p', 1)).fetchall(), [])
        self.assertEqual([row[0] for row in self.sql(preceding, ('q', 99))], ['q1'])

    def test_extension_metadata_projection_and_tip_follow_cutoff_not_activity_at_tip(self):
        get = production('TavernChatMetadata', 'SELECT chatHeader,browserMetadata')
        save, = (sql for path, _, sql in statements() if path == 'StoryTavernChatMetadata.swift'
                 and sql.startswith('UPDATE storySessions SET browserMetadata='))
        raw = b'{"chat_metadata":{"archived":true}}'
        self.sql("UPDATE storySessions SET chatHeader=? WHERE id='p'", (raw,))
        self.assertEqual(self.sql(get, (None, 'p')).fetchone(), (raw, None, 't2'))
        self.assertEqual(self.sql(get, (0, 'p')).fetchone(), (raw, None, None))
        self.assertEqual(self.sql(get, (1, 'p')).fetchone(), (raw, None, 't1'))
        with self.db:
            self.assertEqual(self.sql(save, (b'{}', 'p')).rowcount, 1)
            self.assertEqual(self.sql(save, (b'{}', 'missing')).rowcount, 0)
            self.assertIsNone(self.sql(get, (None, 'missing')).fetchone())
        self.db.close()
        self.fixture.open()
        self.assertEqual(self.fixture.sql(get, (None, 'p')).fetchone(), (raw, b'{}', 't2'))

    def test_failed_turn_does_not_commit_script_metadata_or_change_inactive_user_rows(self):
        get = production('TavernChatMetadata', 'SELECT chatHeader,browserMetadata')
        save, = (sql for path, _, sql in statements() if path == 'StoryTavernChatMetadata.swift'
                 and sql.startswith('UPDATE storySessions SET browserMetadata='))
        update, = (sql for path, _, sql in statements() if path == 'StoryMessageVariables.swift'
                   and sql.startswith('UPDATE storyReplyChoices SET payload='))
        with self.db:
            self.fixture.frame()
            self.sql(history.SAVE_REPLY, ('p', 2, 1, b'user-A'))
            self.sql(history.SAVE_REPLY, ('p', 2, 2, b'user-B'))
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.sql(save, (b'{"proposed":"draft"}', 'p'))
            self.assertEqual(self.sql(update, (b'changed', 'p', 2, 1)).rowcount, 1)
            self.sql(history.TURN, ('t2', 'p', 2, 'duplicate', 'duplicate', 'duplicate'))
        self.assertEqual(self.sql(get, (None, 'p')).fetchone(), (None, None, 't2'))
        self.assertEqual(self.sql(history.CHOICES, ('p', 2)).fetchall(), [(1, b'user-A'), (2, b'user-B')])
        with self.db:
            self.sql(save, (b'{"confirmed":true}', 'p'))
            self.assertEqual(self.sql(update, (b'changed', 'p', 2, 1)).rowcount, 1)
        self.assertEqual(self.sql(get, (None, 'p')).fetchone(), (None, b'{"confirmed":true}', 't2'))
        self.assertEqual(self.sql(history.CHOICES, ('p', 2)).fetchall(), [(1, b'changed'), (2, b'user-B')])

    def test_editing_older_text_repoints_only_later_references_to_shared_state(self):
        self.fixture.frame(1)
        self.sql(history.FRAME, ('p', 2, 'key', 0))
        self.sql(history.SAVE_REPLY, ('p', 1, 3, b'older'))
        self.sql(history.SAVE_REPLY, ('p', 2, 1, b'descendant'))
        find = production('AnalysisInvalidation', 'SELECT DISTINCT beforeDigest')
        choices = production('AnalysisInvalidation', 'SELECT sequence, ordinal')
        repoint = production('AnalysisInvalidation', 'UPDATE storyTurnFrames SET beforeDigest=')
        prune = production('AnalysisInvalidation', 'DELETE FROM storyBranchSnapshots')
        self.assertEqual(self.sql(find, ('p', 1)).fetchall(), [('key',)])
        self.assertEqual(self.sql(choices, ('p', 1)).fetchall(), [(2, 1)])
        with self.db:
            self.sql(history.SNAPSHOT, ('p', 'after', b'corrected'))
            self.assertEqual(self.sql(repoint, ('after', 'p', 1, 'key')).rowcount, 1)
            self.assertEqual(self.sql(prune, ('p', 'key', 'p', 'key')).rowcount, 0)
        self.assertEqual(self.sql(history.BEFORE, ('p', 1)).fetchone(), (b'prefix',))
        self.assertEqual(self.sql(history.BEFORE, ('p', 2)).fetchone(), (b'corrected',))
        with self.db:
            self.sql('DELETE FROM storyTurnFrames WHERE sessionID=? AND sequence=?', ('p', 1))
        self.assertEqual(self.sql('SELECT digest FROM storyBranchSnapshots').fetchall(), [('after',)])
        self.assertEqual(self.sql('SELECT payload FROM storyReplyChoices').fetchall(), [(b'descendant',)])
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())

    def test_director_annotation_keeps_evidence_and_locked_clips(self):
        annotate, = [sql for name, _, sql in statements() if name == 'LibraryStore.swift'
                     and sql.startswith('UPDATE storyTurns SET narration=?') and 'storyMemoryEvents' in sql]
        def apply(text, target='t3'):
            return self.sql(annotate, (text, 'p', target, text)).rowcount

        picture = '小满拿着钥匙。\n[img: 灯]\n'
        self.assertEqual(apply(picture, 't1'), 0)
        self.sql(history.TURN, ('t3', 'p', 3, '行动', '小满拿着钥匙。', '持有'))
        self.sql(history.ORIGIN, ('t3', 'mock'))
        self.sql(history.MEMORY['event'], ('t3', 'possession', '钥匙', '小满', '小满拿着钥匙。'))
        self.sql(history.MEMORY['finish'], ('t3',))
        self.sql("INSERT INTO storyAnalysisSummaries VALUES('t3','持有')")
        self.sql("INSERT INTO storyVectorMemory VALUES('p',3,'小满','[1]','space')")
        self.assertEqual(apply('小满\n[img: 灯]\n拿着钥匙。'), 0)
        before = self.sql("SELECT historyRevision FROM storySessions WHERE id='p'").fetchone()[0]
        self.assertEqual(apply(picture), 1)
        self.assertEqual(self.sql("SELECT historyRevision FROM storySessions WHERE id='p'").fetchone()[0], before + 1)
        self.assertEqual(self.sql("SELECT narration FROM storyTurns WHERE id='t3'").fetchone()[0], picture)
        self.assertEqual(self.sql("SELECT evidence FROM storyMemoryEvents WHERE turnID='t3'").fetchone()[0], '小满拿着钥匙。')
        for table in ('storyAnalysisSummaries', 'storyVectorMemory', 'storyMemoryEvents'):
            self.assertEqual(self.sql('SELECT count(*) FROM ' + table).fetchone(), (3,))
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())

    def test_summary_and_vector_suffix_is_branch_local_and_atomic(self):
        summaries = production('AnalysisInvalidation', 'DELETE FROM storyAnalysisSummaries')
        vectors, = [sql for name, _, sql in statements()
                    if name == 'StoryAnalysisInvalidation.swift' and sql.startswith('DELETE FROM storyVectorMemory')]
        with self.db:
            self.sql(history.INSERT, ('c', None, None, '空白开局', 'original', '甲', '', '', 2))
            self.sql(history.TURN, ('c1', 'c', 1, '停步', '钟响', '钟响'))
            self.sql('INSERT INTO storyAnalysisSummaries VALUES(?,?)', ('c1', '钟响'))
            self.sql("INSERT INTO storyVectorMemory VALUES('c',1,'钟响','[1]','space')")
        old = self.fixture.contents()
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.sql(summaries, ('p', 2))
            self.sql(vectors, ('p', 2))
            self.sql(history.FRAME, ('p', 1, 'missing', 0))
        self.assertEqual(old, self.fixture.contents())
        with self.db:
            self.assertEqual(self.sql(summaries, ('p', 2)).rowcount, 1)
            self.assertEqual(self.sql(vectors, ('p', 2)).rowcount, 1)
        self.assertEqual(self.sql('SELECT turnID FROM storyAnalysisSummaries ORDER BY turnID').fetchall(),
                         [('c1',), ('t1',)])
        self.assertEqual(self.sql('SELECT sessionID, turnSequence FROM storyVectorMemory ORDER BY 1').fetchall(),
                         [('c', 1), ('p', 1)])
        self.assertEqual(self.sql('SELECT COUNT(*) FROM storyMemoryEvents').fetchone(), (2,))
        self.assertEqual(self.sql('SELECT COUNT(*) FROM storyRecallClips').fetchone(), (2,))

    def test_profile_or_opening_edits_advance_the_revision_even_if_the_change_is_undone(self):
        def revision():
            return self.sql("SELECT historyRevision FROM storySessions WHERE id='p'").fetchone()[0]
        before = revision()
        with self.db:
            self.sql("UPDATE storySessions SET customOpening='别的问候' WHERE id='p'")
            self.sql("UPDATE storySessions SET customOpening='初见' WHERE id='p'")
            self.sql("UPDATE storySessions SET profileJSON=? WHERE id='p'", ('{"name":"乙"}',))
            self.sql("UPDATE storySessions SET profileJSON='{}' WHERE id='p'")
        self.assertEqual(revision(), before + 4)
        with self.db:
            self.sql("UPDATE storySessions SET profileJSON=profileJSON, customOpening=customOpening WHERE id='p'")
        self.assertEqual(revision(), before + 4)

    def test_hearing_and_reply_envelopes_commit_together_and_expire_the_old_preview(self):
        statements_here = [sql for path, _, sql in statements() if path == 'StoryHearing.swift']
        change, = (sql for sql in statements_here if sql.startswith('UPDATE storyTurns SET messageJSON'))
        alternate, = (sql for sql in statements_here if sql.startswith('UPDATE storyReplyChoices'))
        revision, = (sql for sql in statements_here if sql.startswith('SELECT historyRevision'))
        self.fixture.frame()
        self.sql(history.SAVE_REPLY, ('p', 2, 1, b'old-alt'))
        self.db.commit()
        previous = self.fixture.contents()
        version, = self.sql(revision, ('p',)).fetchone()
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.sql(change, (b'new', 'p', 't2', 2))
            self.sql(alternate, (b'new-alt', 'p', 2, 1))
            self.sql(history.TURN, ('t2', 'p', 2, 'duplicate', 'duplicate', 'duplicate'))
        self.assertEqual(self.fixture.contents(), previous)
        with self.db:
            self.assertEqual(self.sql(change, (b'wrong', 'p', 't2', 1)).rowcount, 0)
            self.assertEqual(self.sql(change, (b'new', 'p', 't2', 2)).rowcount, 1)
            self.assertEqual(self.sql(alternate, (b'new-alt', 'p', 2, 1)).rowcount, 1)
        self.fixture.db.close()
        self.fixture.open()
        query = self.fixture.sql
        self.assertEqual(query(revision, ('p',)).fetchone(), (version + 1,))
        self.assertEqual([row[-1] for row in query(history.HISTORY, ('p',))], [None, b'new'])
        self.assertEqual(query(history.CHOICES, ('p', 2)).fetchall(), [(1, b'new-alt')])
        for table in ('storyMemoryEvents', 'storyVectorMemory', 'storyRecallClips', 'storyWorldBookActivations'):
            self.assertEqual(self.fixture.contents()[table], previous[table])
        self.assertFalse(query('PRAGMA foreign_key_check').fetchall())

    def test_connect_book_only_matches_an_independent_child_of_the_requested_chat(self):
        origin = production('BookConnection', 'SELECT historyRevision')
        attach = production('BookConnection', 'UPDATE storySessions SET bookID')
        with self.db:
            for key in ('room', 'branch', 'other'):
                self.sql(history.INSERT, (key, None, None, '未绑定', 'original', '小满', '', '', 2))
            self.sql("UPDATE storySessions SET parentSessionID='room', forkSequence=0 WHERE id='branch'")
        args = ('b', 'v', '书', '合成段落')
        self.assertIsNone(self.sql(origin, ('p',)).fetchone())
        self.assertEqual(self.sql(origin, ('room',)).fetchone(), (0,))
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.sql(attach, ('missing', 'v', '书', '段落', 'branch', 'room'))
        with self.db:
            self.assertEqual(self.sql(attach, (*args, 'room', 'room')).rowcount, 0)
            self.assertEqual(self.sql(attach, (*args, 'branch', 'other')).rowcount, 0)
            self.assertEqual(self.sql(attach, (*args, 'branch', 'room')).rowcount, 1)
            self.assertEqual(self.sql(attach, (*args, 'branch', 'room')).rowcount, 0)
        self.assertEqual(self.sql("SELECT bookID,versionID,bookTitle,opening FROM storySessions WHERE id='branch'").fetchone(), args)
        self.assertEqual(self.sql(origin, ('room',)).fetchone(), (0,))
        with self.db:
            self.sql("DELETE FROM storySessions WHERE id='room'")
        self.assertEqual(self.sql("SELECT opening FROM storySessions WHERE id='branch'").fetchone(), ('合成段落',))
        with self.db:
            self.sql("DELETE FROM books WHERE id='b'")
        self.assertEqual(self.sql('SELECT id FROM storySessions').fetchall(), [('other',)])
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())

    def test_legacy_first_rewrite_cannot_replace_a_captured_baseline(self):
        save = production('TimelineState', 'UPDATE storyTurnFrames SET legacyBaseline=')
        read = production('TimelineState', 'SELECT legacyBaseline')
        with self.db:
            self.sql("INSERT INTO storyTurnFrames(sessionID,sequence,selected) VALUES('p',1,0)")
            self.fixture.frame(2)
            self.assertEqual(self.sql(save, (b'first', 'p', 1)).rowcount, 1)
            self.assertEqual(self.sql(save, (b'late', 'p', 1)).rowcount, 0)
            self.assertEqual(self.sql(save, (b'late', 'p', 2)).rowcount, 0)
        self.assertEqual(self.sql(read, ('p', 1)).fetchone(), (b'first',))
        self.assertIsNone(self.sql(read, ('p', 2)).fetchone()[0])


if __name__ == '__main__':
    unittest.main(verbosity=2)
