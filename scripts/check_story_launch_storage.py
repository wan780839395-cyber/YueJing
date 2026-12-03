"""Offline execution of the actual story migration/insert/list SQL, not an iOS or GRDB test."""
from pathlib import Path
import re
import sqlite3
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
DOMAIN = ROOT / 'Sources/ReaderDomain'
SCHEMA = (DOMAIN/'LibrarySchema.swift').read_text(encoding='utf8')
SQL = (DOMAIN/'StorySession.swift').read_text(encoding='utf8')
MIGRATION = re.search(r'registerMigration\("v10-story-sessions"\).*?"""(.*?)"""', SCHEMA, re.S)[1]
INSERT = re.search(r'"""\s*(INSERT INTO storySessions.*?)"""', SQL, re.S)[1]
LIST = re.search(r'"""\s*(SELECT s\.\* FROM storySessions.*?)"""', SQL, re.S)[1]


class StoryStorage(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(); self.addCleanup(scratch.cleanup)
        self.path = Path(scratch.name)/'fixture.sqlite'
        self.open_db()
        # Reduced existing catalog fixture, not a recreation of historical GRDB migrations.
        self.db.executescript('''
            CREATE TABLE books(id TEXT PRIMARY KEY, versionID TEXT, title TEXT, lastReadAt REAL);
            CREATE TABLE progress(bookID TEXT, offset INTEGER);
            INSERT INTO books VALUES('a','v1','同名书',12),('b','v2','同名书',99);
            INSERT INTO progress VALUES('a',37);
        ''')
        self.db.executescript(MIGRATION)

    def open_db(self):
        self.db = sqlite3.connect(self.path); self.addCleanup(self.db.close)
        self.db.execute('PRAGMA foreign_keys=ON')

    def branch(self, id='s1', book='a', version='v1', kind='canon', at=1.0):
        self.db.execute(INSERT, (id,book,version,'同名书',kind,'时雨','守钟人','钟楼开门了。',at))

    def rows(self): return self.db.execute(LIST).fetchall()

    def test_migration_and_start_preserve_reading_state(self):
        self.assertEqual(self.rows(),[]); self.branch()
        self.assertEqual(self.db.execute('SELECT * FROM progress').fetchall(),[('a',37)])
        self.assertEqual(self.db.execute('SELECT lastReadAt FROM books ORDER BY id').fetchall(),[(12,),(99,)])

    def test_two_roles_and_versions_survive_reopen(self):
        self.branch(); self.branch('s2','a','v1','original',2); self.branch('s3','b','v2','original',3)
        rows = self.rows(); self.db.commit(); self.db.close(); self.open_db()
        self.assertEqual(self.rows(),rows)
        self.assertEqual([(r[0],r[1],r[4]) for r in rows],[('s3','b','original'),('s2','a','original'),('s1','a','canon')])
        self.assertEqual(rows[-1][5:8],('时雨','守钟人','钟楼开门了。'))

    def test_scoped_delete_and_reimport(self):
        self.branch(); self.branch('s2','b','v2'); self.db.execute('DELETE FROM books WHERE id=?',('a',))
        self.db.execute("INSERT INTO books VALUES('a','v1','同名书',NULL)")
        self.assertEqual([r[0] for r in self.rows()],['s2'])

    def test_version_changed_not_restored(self):
        self.branch(); self.db.execute("UPDATE books SET versionID='v2' WHERE id='a'")
        self.assertEqual(self.rows(),[])

    def test_invalid_kind_missing_parent_and_duplicate_id(self):
        self.branch()
        for kwargs in ({'id':'s2','kind':'invalid'}, {'id':'s2','book':'unknown'}, {}):
            with self.subTest(kwargs=kwargs), self.assertRaises(sqlite3.IntegrityError): self.branch(**kwargs)
        self.assertEqual(len(self.rows()),1)


if __name__ == '__main__': unittest.main(verbosity=2)
