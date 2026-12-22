"""Real v13 SQL on synthetic SQLite data only. No network, credentials, or Swift execution."""
import re, sqlite3, tempfile, unittest
from pathlib import Path
from check_story_preset_storage import V10,V11,V12,SOURCE as _,DOMAIN,SCHEMA,SESSION

V13=re.search(r'registerMigration\("v13-story-model-turns"\).*?"""(.*?)"""',SCHEMA,re.S)[1]
_statements = re.findall(r'sql: """(.*?)"""', (DOMAIN/'StoryGenerationRows.swift').read_text('utf8'), re.S)

def _statement(prefix):
    # Match by purpose so adding a lookup (e.g. reroll's latest-turn check) cannot shift the bindings.
    matches = [s for s in _statements if s.lstrip().startswith(prefix)]
    if len(matches) != 1:
        raise ValueError(f"Expected one {prefix} statement, found {len(matches)}")
    return matches[0]

ORIGINS = _statement("SELECT o.turnID, o.modelName FROM storyModelOrigins")
CHECK = _statement("SELECT 1 FROM storySessions")
TURN = _statement("INSERT INTO storyTurns(id,sessionID,sequence,action,narration,consequence)")
ORIGIN = _statement("INSERT INTO storyModelOrigins(")

class ModelStorage(unittest.TestCase):
    def setUp(self):
        folder=tempfile.TemporaryDirectory(); self.addCleanup(folder.cleanup);self.path=Path(folder.name)/'test.sqlite'; self.open()
        self.db.executescript("CREATE TABLE books(id TEXT PRIMARY KEY,versionID TEXT); INSERT INTO books VALUES('b','v');"+V10+V11+V12)
        self.db.execute(SESSION,('s','b','v','书','canon','书客','','开篇',1))
        self.db.execute(TURN,('old','s',1,'读','旧离线正文','旧结果'));self.db.commit();self.db.executescript(V13)

    def open(self):
        self.db=sqlite3.connect(self.path);self.addCleanup(self.db.close);self.db.execute('PRAGMA foreign_keys=ON')

    def gate(self,n,preset=None):return self.db.execute(CHECK,('s','b','v',preset,n)).fetchone()

    def test_upgrade_reopen_and_source(self):
        self.assertFalse(self.db.execute(ORIGINS,('s',)).fetchall());self.assertTrue(self.gate(1))
        with self.db:
            self.db.execute(TURN,('new','s',2,'问','模型故事','事'));self.db.execute(ORIGIN,('new','fixture-model'))
        self.db.close();self.open();self.assertEqual(self.db.execute(ORIGINS,('s',)).fetchall(),[('new','fixture-model')]);self.assertFalse(self.gate(1));self.assertTrue(self.gate(2))

    def test_changed_branch_refuses_late_commit(self):
        self.assertFalse(self.gate(1,'wrong'));self.db.execute("UPDATE books SET versionID='v2'");self.assertFalse(self.gate(1))

    def test_invalid_origin_rolls_back_whole_turn(self):
        with self.assertRaises(sqlite3.IntegrityError),self.db:
            self.db.execute(TURN,('bad','s',2,'动','正文','果'));self.db.execute(ORIGIN,('bad',''))
        self.assertTrue(self.gate(1));self.assertFalse(self.db.execute(ORIGINS,('s',)).fetchall())

    def test_deleted_branch_cascades(self):
        self.db.execute(ORIGIN,('old','fixture'));self.db.execute("DELETE FROM books");self.assertFalse(self.gate(0));self.assertEqual(self.db.execute('SELECT COUNT(*) FROM storyModelOrigins').fetchone(),(0,))

    def test_delete_one_session_preserves_sibling_book_and_preset_after_reopen(self):
        from check_story_preset_storage import A, BIND, SAVE, GET
        store = (DOMAIN/'LibraryStore.swift').read_text('utf8')
        delete = re.search(r'func deleteStorySession\(id: UUID\).*?db.execute\(sql: "([^"]+)", arguments: \[id.uuidString\]', store, re.S)[1]
        with self.db:
            self.db.execute('ALTER TABLE books ADD COLUMN progress INTEGER DEFAULT 173')
            self.db.execute(SESSION, ('t','b','v','书','canon','书客','','开篇',1))
            self.db.execute(SAVE,(A,'shared',1,b'unchanged',1))
            for sid in ('s','t'):
                self.db.execute(BIND,(A,sid,A))
            self.db.execute(TURN,('kept','t',1,'问','另一局','果'))
            for tid in ('old','kept'):
                self.db.execute(ORIGIN,(tid,'fixture-model'))
        with self.db:
            self.assertEqual(self.db.execute(delete,('s',)).rowcount,1)
            self.assertEqual(self.db.execute(delete,('s',)).rowcount,0)
        self.db.close(); self.open()
        self.assertEqual(self.db.execute('SELECT id,presetID FROM storySessions').fetchall(),[('t',A)])
        self.assertEqual(self.db.execute('SELECT id,sessionID FROM storyTurns').fetchall(),[('kept','t')])
        self.assertEqual(self.db.execute('SELECT turnID FROM storyModelOrigins').fetchall(),[('kept',)])
        self.assertEqual(self.db.execute(GET,(A,)).fetchone(),(b'unchanged',))
        self.assertEqual(self.db.execute('SELECT * FROM books').fetchall(),[('b','v',173)])
        self.assertFalse(self.gate(1,A))  # a delayed completion cannot append to the deleted branch

if __name__=='__main__': unittest.main(verbosity=2)
