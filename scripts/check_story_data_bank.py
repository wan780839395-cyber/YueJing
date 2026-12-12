"""Exercise production data-bank statements on a v23-to-v24 synthetic SQLite database."""
import sqlite3
import unittest

import check_story_timeline_storage as timeline
from check_story_integration import statements

QUERIES = [sql for name, _, sql in statements() if name == 'StoryDataBankRows.swift']


def statement(prefix):
    match, = [sql for sql in QUERIES if sql.startswith(prefix)]
    return match


LINKS = statement('SELECT l.id')
READ = statement('SELECT number')
INSERT_FILE = statement('INSERT INTO storyDataBankFiles')
INSERT_BLOCK = statement('INSERT INTO storyDataBankBlocks')
INSERT_LINK = statement('INSERT INTO storyDataBankLinks')
UPDATE = statement('UPDATE storyDataBankLinks')
REMOVE = statement('DELETE FROM storyDataBankLinks')
COPIES = statement('SELECT cardKey,title')
LIMIT = next(sql for sql in QUERIES if sql.startswith('INSERT INTO storyDataBankPreferences') and 'VALUES' in sql)
COPY_LIMIT = next(sql for sql in QUERIES if sql.startswith('INSERT INTO storyDataBankPreferences') and 'SELECT' in sql)


class Attachments(unittest.TestCase):
    def setUp(self):
        self.fixture = timeline.Timeline()
        self.addCleanup(self.fixture.doCleanups)
        self.fixture.setUp()
        self.db = self.fixture.db
        self.sql = self.db.execute
        self.sql(timeline.INSERT, ('c', None, None, '独立', 'original', '小满', '', '', 2))
        self.body('one')
        self.sql(INSERT_LINK, ('local', 'v1', 'p', None, '本局', 'related', 'one'))
        self.sql(INSERT_LINK, ('member', 'v1', 'p', 'M', '成员', 'always', 'one'))
        self.sql(INSERT_LINK, ('character', 'v1', None, 'A', '角色', 'related', 'one'))
        self.sql(INSERT_LINK, ('global', 'v1', None, None, '全局', 'off', 'one'))
        self.db.commit()

    def body(self, digest):
        self.assertEqual(self.sql(INSERT_FILE, (digest, 7, 3)).rowcount, 1)
        for number, offset, text in [(1, 0, '甲🌙'), (2, 3, 'e\u0301\r\n')]:
            self.sql(INSERT_BLOCK, (digest, number, offset, text))

    def visible(self, session, key):
        return [row[0] for row in self.sql(LINKS, (session, key))]

    def test_card_and_member_boundaries(self):
        self.assertEqual(self.visible('p', 'A'), ['local', 'character', 'global'])
        self.assertEqual(self.visible('p', 'M'), ['local', 'member', 'global'])
        self.assertEqual(self.visible('p', None), ['local', 'global'])
        self.assertEqual(self.visible('c', 'M'), ['global'])
        self.assertEqual(self.visible('c', 'A'), ['character', 'global'])
        self.assertEqual(self.visible('c', 'B'), ['global'])

    def test_immutable_blocks_are_not_duplicated_and_offsets_reopen_verbatim(self):
        self.assertEqual(self.sql(INSERT_FILE, ('one', 7, 3)).rowcount, 0)
        self.db.close()
        self.fixture.open()
        rows = self.fixture.sql(READ, ('one',)).fetchall()
        self.assertEqual(rows, [(1, 0, '甲🌙'), (2, 3, 'e\u0301\r\n')])
        self.assertEqual(sum(len(row[2].encode('utf-16-le')) for row in rows) // 2, 7)
        self.assertEqual(self.fixture.sql('SELECT count(*) FROM storyDataBankBlocks').fetchone(), (2,))

    def test_copy_limits_and_links_then_edit_without_touching_the_source(self):
        with self.db:
            self.sql(LIMIT, ('p', None))
            self.sql(COPY_LIMIT, ('c', 'p'))
            for seq, row in enumerate(self.sql(COPIES, ('p',)).fetchall()):
                self.sql(INSERT_LINK, ('c' + str(seq), 'start', 'c', *row))
            self.body('two')
            self.assertEqual(self.sql(UPDATE, ('new', 'c', None, '独立正文', 'related', 'two', 'c0', 'start')).rowcount, 1)
            self.assertEqual(self.sql(UPDATE, ('stale', None, None, '错误', 'always', 'one', 'c0', 'start')).rowcount, 0)
            self.assertEqual(self.sql(REMOVE, ('c0', 'start')).rowcount, 0)
            self.sql(LIMIT, ('c', 12))
        self.assertEqual(self.visible('c', 'M'), ['global', 'c0', 'c1'])
        self.assertEqual(self.sql("SELECT digest FROM storyDataBankLinks WHERE id='local'").fetchone(), ('one',))
        self.assertEqual(dict(self.sql("SELECT sessionID,relatedCount FROM storyDataBankPreferences")), {'c': 12, 'p': None})
        with self.db:
            self.sql("DELETE FROM storySessions WHERE id='c'")
        self.assertEqual(self.sql('SELECT digest FROM storyDataBankFiles').fetchall(), [('one',)])
        self.assertFalse(self.sql(READ, ('two',)).fetchall())
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())

    def test_update_rolls_back_after_collision_and_last_release_prunes_content(self):
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.body('new')
            self.sql(UPDATE, ('v2', 'p', None, '试改', 'always', 'new', 'local', 'v1'))
            self.sql(INSERT_LINK, ('local', 'v3', None, None, '冲突', 'off', 'new'))
        self.assertEqual(self.sql('SELECT digest FROM storyDataBankFiles').fetchall(), [('one',)])
        with self.db:
            self.sql("DELETE FROM storySessions WHERE id='p'")
            self.assertEqual(len(self.sql(READ, ('one',)).fetchall()), 2)
            self.sql(REMOVE, ('global', 'v1'))
            self.assertEqual(len(self.sql(READ, ('one',)).fetchall()), 2)
            self.sql(REMOVE, ('character', 'v1'))
        self.assertFalse(self.sql(READ, ('one',)).fetchall())
        self.assertFalse(self.sql('PRAGMA foreign_key_check').fetchall())


if __name__ == '__main__':
    unittest.main(verbosity=2)
