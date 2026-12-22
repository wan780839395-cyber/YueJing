"""Run the Swift migration and turn SQL on a disposable SQLite catalog. No app/GRDB execution."""
from pathlib import Path
import re
import sqlite3
import tempfile
import unittest
from uuid import uuid4

from check_story_launch_storage import DOMAIN, SCHEMA, MIGRATION as V10, INSERT as SESSION, LIST as SESSIONS

V11 = re.search(r'registerMigration\("v11-story-turns"\).*?"""(.*?)"""', SCHEMA, re.S)[1]
SOURCE = (DOMAIN / 'StoryTurn.swift').read_text(encoding='utf8')


def statement(prefix):
    blocks = re.findall(r'sql: """\s*(.*?)"""', SOURCE, re.S)
    [sql] = [sql for sql in blocks if sql.startswith(prefix)]
    return sql


CONTEXT = statement('SELECT s.roleName')
STATE = statement('SELECT history.n')
INSERT = statement('INSERT INTO storyTurns')
LIST = statement('SELECT id, sequence')


class TurnStorage(unittest.TestCase):
    def connect(self):
        db = sqlite3.connect(self.path, timeout=0)
        self.addCleanup(db.close)
        db.execute('PRAGMA foreign_keys=ON')
        db.execute('PRAGMA reverse_unordered_selects=ON')
        return db

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name) / 'turns.sqlite'
        self.db = self.connect()
        self.db.executescript('''
            CREATE TABLE books(id TEXT PRIMARY KEY, versionID TEXT, title TEXT, lastReadAt REAL);
            INSERT INTO books VALUES('a','1','同名',12),('b','1','同名',21);
            CREATE TABLE progress(bookID TEXT, offset INT);
            INSERT INTO progress VALUES('a',37);
        ''')
        self.db.executescript(V10)
        for key, book in [('s', 'a'), ('sibling', 'a'), ('other', 'b')]:
            self.db.execute(SESSION, (key, book, '1', '同名', 'canon', key, '身份', f'{key}的开篇', 17))
        self.db.commit()
        self.before = self.db.execute(SESSIONS).fetchall()
        self.db.executescript(V11)
        # Run the v11 constraint fixture with the additive v24 message metadata projection.
        self.db.execute('ALTER TABLE storyTurns ADD COLUMN messageJSON BLOB')

    def rows(self, key='s'):
        return self.db.execute(LIST, (key,)).fetchall()

    def state(self, key, expected, db=None):
        return (db or self.db).execute(STATE, (key, expected, key)).fetchone()

    def append(self, key, expected, action, consequence):
        with self.db:
            self.db.execute('BEGIN IMMEDIATE')
            self.assertIsNotNone(self.db.execute(CONTEXT, (key,)).fetchone())
            n, _ = self.state(key, expected)
            row = (str(uuid4()).upper(), n + 1, action, f'第一段：{action}。\n\n第二段：{consequence}。')
            self.db.execute(INSERT, (row[0], key, *row[1:], consequence))
        return (*row, None)

    def test_v10_upgrade_preserves_existing_sessions_and_catalog(self):
        self.assertEqual(len(self.before), 3)
        self.assertEqual(self.db.execute(SESSIONS).fetchall(), self.before)
        self.assertEqual(self.rows(), [])
        self.assertEqual(self.state('s', 0), (0, None))
        self.assertEqual(self.db.execute(CONTEXT, ('s',)).fetchone(), ('s', 'canon', '身份', 's的开篇'))
        self.assertEqual(self.db.execute('PRAGMA foreign_key_check').fetchall(), [])

    def test_two_actions_reopen_exact_order_and_consequence(self):
        first = self.append('s', 0, '问：“谁先到？”', '留下证词')
        self.append('sibling', 0, '等待', '未开口')
        self.assertEqual(self.state('s', 1), (1, '留下证词'))
        self.db.close()
        self.db = self.connect()
        second = self.append('s', 1, '循声查看', '辨出回声')
        self.assertEqual(self.rows(), [first, second])
        self.db.close()
        self.db = self.connect()
        self.assertEqual(self.rows(), [first, second])
        self.assertEqual(self.state('s', 2), (2, '辨出回声'))
        self.assertEqual(self.db.execute('SELECT * FROM progress').fetchall(), [('a', 37)])
        self.assertEqual(self.db.execute('SELECT lastReadAt FROM books ORDER BY id').fetchall(), [(12,), (21,)])

    def test_stale_writers_and_rollback_after_insert(self):
        other = self.connect()
        row = ('id', 's', 1, '听', '叙述', '细响')
        self.assertEqual(self.state('s', 0, other), (0, None))
        with self.assertRaisesRegex(RuntimeError, 'abort'), self.db:
            self.db.execute('BEGIN IMMEDIATE')
            self.db.execute(INSERT, row)
            self.assertEqual(self.state('s', 1), (1, '细响'))
            self.assertEqual(other.execute(LIST, ('s',)).fetchall(), [])
            with self.assertRaises(sqlite3.OperationalError):
                other.execute('BEGIN IMMEDIATE')
            raise RuntimeError('abort')  # Simulate a throw after insertion, before commit.
        self.assertEqual(self.rows(), [])
        self.assertEqual(self.state('s', 0), (0, None))
        committed = self.append('s', 0, '听', '细响')
        for stale in (-1, 0, 2):
            self.assertIsNone(self.state('s', stale, other))
        self.assertEqual(self.rows(), [committed])

    def test_invalid_row_and_duplicate_constraints(self):
        first = self.append('s', 0, '问', '证词')
        valid = ['new', 's', 2, '去', '回答', '见证']
        for index, invalid in [(0, first[0]), (1, 'orphan'), (2, 1), (2, 0), (2, 65), (2, 1.5),
                               (3, ''), (3, ' \t\n'), (4, ''), (5, '')]:
            args = valid.copy()
            args[index] = invalid
            with self.subTest(index=index, invalid=invalid), self.assertRaises(sqlite3.IntegrityError), self.db:
                self.db.execute(INSERT, args)
            self.assertEqual(self.rows(), [first])

    def test_parent_version_cascade_and_reimport_isolation(self):
        self.append('s', 0, '问', '证词')
        self.append('sibling', 0, '看', '线索')
        unaffected = self.append('other', 0, '走', '另一条路')
        with self.db:
            self.db.execute("UPDATE books SET versionID='2' WHERE id='a'")
            for key in ['s', 'sibling', 'never-existed']:
                self.assertIsNone(self.db.execute(CONTEXT, (key,)).fetchone())
            self.assertIsNotNone(self.db.execute(CONTEXT, ('other',)).fetchone())
            self.db.execute("DELETE FROM books WHERE id='a'")
            self.db.execute("INSERT INTO books VALUES('a','1','同名',NULL)")
        self.assertEqual(self.rows('s'), [])
        self.assertEqual(self.rows('sibling'), [])
        self.assertIsNone(self.db.execute(CONTEXT, ('s',)).fetchone())
        self.assertEqual(self.rows('other'), [unaffected])


if __name__ == '__main__':
    unittest.main(verbosity=2)
