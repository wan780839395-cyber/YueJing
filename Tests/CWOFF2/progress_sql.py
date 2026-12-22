"""Exercise real publish SQL/constraints, not GRDB, Swift validation or filesystem Ready code."""
import json
import os
from pathlib import Path
import re
import sqlite3
import tempfile
import unittest
from contextlib import closing

ROOT = Path(__file__).resolve().parents[2]
DOMAIN = ROOT / 'Sources/ReaderDomain'
STORE = (DOMAIN / 'LibraryStore.swift').read_text(encoding='utf8')
PUBLISH = STORE.split('func publishEPUBReady(', 1)[1].split('func storedEPUBSnapshot(', 1)[0]
WRITES = re.findall(r'db\.execute\(sql: "([^"\n]+)"', PUBLISH)
DDL = (DOMAIN / 'LibrarySchema.swift').read_text(encoding='utf8').split('registerMigration("v6-epub")', 1)[1].split('"""')[1]
SAVE = STORE.split('private static func saveEPUBRow(', 1)[1].split('db.execute(sql: """')[1].split('"""')[0]
UNIT = 'epub-text-node-utf16-v1'

class SQLBoundary(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=os.environ['PI_SCRATCH_DIR']); self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name) / 'synthetic.db'
        self.anchor = json.dumps(dict(bookID='B', versionID='B:v', unit=UNIT, path='OPS/two.xhtml',
                                      node=1, utf16Offset=3, viewportOffset=-12.5)).encode()
        self.progress = ('B','B:v',UNIT,self.anchor,'previous-session',7)
        with closing(self.open()) as db, db:
            db.execute('CREATE TABLE books(id TEXT PRIMARY KEY)');db.execute("INSERT INTO books VALUES('B')")
            db.executescript(DDL)
            db.execute('CREATE TABLE epubReadyVersions(bookID TEXT PRIMARY KEY REFERENCES books(id),directory TEXT NOT NULL UNIQUE)')
            db.execute("INSERT INTO epubPackages VALUES('B','B:v',?,NULL)",(b'old',))
            db.execute("INSERT INTO epubReadyVersions VALUES('B','old-dir')"); db.execute(SAVE,self.progress)
    def open(self):
        db = sqlite3.connect(self.path); db.execute('PRAGMA foreign_keys=ON'); return db
    def assert_reopened(self,version,directory):
        with closing(self.open()) as db:
            self.assertEqual(db.execute('SELECT * FROM epubProgress').fetchall(),[self.progress]);
            self.assertEqual(db.execute('SELECT versionID,metadata FROM epubPackages').fetchall(),[('B:v',version)])
            self.assertEqual(db.execute('SELECT directory FROM epubReadyVersions').fetchone(),(directory,))
    def publish(self,db):
        self.assertEqual(PUBLISH.count('db.execute('),len(WRITES)); self.assertEqual(len(WRITES),2)
        db.execute(WRITES[0],(b'new','B')); db.execute(WRITES[1],('B','new-dir'))
    def test_commit_and_reopen(self):
        with closing(self.open()) as db, db: self.publish(db)
        self.assert_reopened(b'new','new-dir')
    def test_second_write_aborts_and_reopens_old(self):
        with closing(self.open()) as db:
            db.execute("CREATE TEMP TRIGGER fail_ready BEFORE UPDATE ON epubReadyVersions BEGIN SELECT RAISE(ABORT,'test rollback'); END")
            with self.assertRaisesRegex(sqlite3.IntegrityError,'test rollback'), db: self.publish(db)
        self.assert_reopened(b'old','old-dir')
    def test_interrupted_after_both_writes(self):
        with closing(self.open()) as db:
            with self.assertRaisesRegex(RuntimeError,'before commit'), db:
                self.publish(db); raise RuntimeError('before commit')
        self.assert_reopened(b'old','old-dir')

if __name__ == '__main__': unittest.main(verbosity=2)
