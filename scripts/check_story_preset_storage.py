"""v12 migration and production SQL, using only a disposable synthetic v11 catalog."""
from check_story_turn_storage import V10, V11, DOMAIN, SCHEMA, SESSION, SESSIONS
import re
import sqlite3
import tempfile
import unittest
from pathlib import Path

V12 = re.search(r'registerMigration\("v12-story-preset-versions"\).*?"""(.*?)"""', SCHEMA, re.S)[1]
SOURCE = (DOMAIN/'StoryPresetStore.swift').read_text(encoding='utf8')
SAVE, BIND = re.findall(r'db\.execute\(sql: """(.*?)"""', SOURCE, re.S)
GET = re.search(r'Data.fetchOne\(db, sql: "([^"]+)"', SOURCE)[1]
LIST = re.search(r'Row.fetchAll\(db, sql: "([^"]+)"', SOURCE)[1]
A, B, C = ('a'*64,'b'*64,'c'*64)

class PresetStorage(unittest.TestCase):
    def setUp(self):
        td=tempfile.TemporaryDirectory(); self.addCleanup(td.cleanup); self.path=Path(td.name)/'fixture.sqlite'
        self.open(); self.db.executescript("CREATE TABLE books(id TEXT PRIMARY KEY, versionID TEXT); INSERT INTO books VALUES('book','v');")
        self.db.executescript(V10+V11);self.session('old'); self.db.commit(); self.db.executescript(V12)

    def open(self):
        self.db=sqlite3.connect(self.path); self.addCleanup(self.db.close); self.db.execute('PRAGMA foreign_keys=ON')

    def session(self,key): self.db.execute(SESSION,(key,'book','v','书','canon','人','','开篇',0))
    def save(self,id,valid=True,name='same',snapshot=b'one'): self.db.execute(SAVE,(id,name,int(valid),snapshot,1))
    def bind(self,key,id):
        with self.db:
            self.session(key)
            if self.db.execute(BIND,(id,key,id)).rowcount!=1: raise ValueError('not selectable')

    def test_old_session_optional(self):
        self.assertEqual(self.db.execute(SESSIONS).fetchone()[-1],None);self.assertEqual(self.db.execute(LIST).fetchall(),[])

    def test_same_name_versions_and_reopen(self):
        self.save(A); self.bind('first',A); self.save(B,snapshot=b'two'); self.bind('second',B);self.db.close();self.open()
        self.assertEqual({(r[0],r[-1]) for r in self.db.execute(SESSIONS)},{('old',None),('first',A),('second',B)})
        self.assertEqual(self.db.execute(GET,(A,)).fetchone(),(b'one',));self.assertEqual(self.db.execute(GET,(B,)).fetchone(),(b'two',))

    def test_duplicate_bytes_keep_original(self):
        self.save(A);self.save(A,name='renamed',snapshot=b'different');self.assertEqual(self.db.execute(LIST).fetchall(),[(A,'same',1)])
        self.assertEqual(self.db.execute(GET,(A,)).fetchone(),(b'one',))

    def test_blocked_or_missing_rolls_back(self):
        self.save(C,False);self.db.commit()
        for id in (C,B):
            with self.assertRaises(ValueError):self.bind('bad',id)
        self.assertEqual([r[0] for r in self.db.execute(SESSIONS)],['old']);self.assertEqual(self.db.execute(LIST).fetchall(),[(C,'same',0)])

    def test_no_rebinding_and_catalog_survives_book_delete(self):
        self.save(A);self.save(B);self.bind('bound',A);self.assertEqual(self.db.execute(BIND,(B,'bound',B)).rowcount,0)
        self.db.execute('DELETE FROM books');self.assertEqual(self.db.execute(SESSIONS).fetchall(),[]);self.assertEqual(len(self.db.execute(LIST).fetchall()),2)

if __name__=='__main__':unittest.main(verbosity=2)
