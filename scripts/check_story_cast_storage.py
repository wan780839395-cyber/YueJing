"""Exercise session, role-change and initial lore storage against disposable SQLite data.
Only the migration, session and cast SQL come from production. This harness supplies values,
transaction boundaries, GRDB-generated lore INSERTs and failures. It does not run Swift or UI.
"""
import re
import sqlite3
import unittest

from check_story_timeline_storage import CHECK, CONTEXT, FORK, INSERT, LIST, migrate, source, statement


def swift_update(file, prefix):
    matches = [s for s in re.findall(r'sql: "(UPDATE storySessions [^"]+)"', source(file)) if s.startswith(prefix)]
    statement, = matches
    return statement


CAST = swift_update("Cast", "UPDATE storySessions SET roleName=")
LOAD = statement("Cast", "SELECT s.* FROM storySessions")
CONNECTIONS = statement("CharacterCardConnections", "SELECT s.id,s.bookID,s.versionID,s.bookTitle")
PROFILE = swift_update("Session", "UPDATE storySessions SET profileJSON=")
LORE = """INSERT INTO storyWorldBookEntries
          (id,sessionID,keywords,content,constant,priority,scanDepth,position,enabled)
          VALUES (?,?,'[]',?,1,0,4,'beforeHistory',1)"""


class CastStorage(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.sql = self.db.execute
        self.db.executescript("""
            PRAGMA foreign_keys=ON;
            CREATE TABLE books(id TEXT PRIMARY KEY, versionID TEXT);
            INSERT INTO books VALUES('book', 'edition');
        """)
        for version in range(10, 25):
            migrate(self.db, version)
        with self.db:
            self.sql(INSERT, ("prior", "book", "edition", "旧书", "canon", "旧主角", "", "开篇", 1))
            self.sql(LORE, ("global", None, "全局资料"))
            self.sql(LORE, ("prior-lore", "prior", "旧局资料"))

    def start(self):
        self.sql(INSERT, ("new", None, None, "灯匠", "original", "执伞人", "", "", 2))
        self.sql(PROFILE, ('{"cast":{"name":"灯匠"}}', "  {{user}}，灯芯呢？\n", "new"))
        self.sql(LORE, ("local", "new", "新局卡内资料"))

    def lore(self):
        return set(self.sql("SELECT sessionID,content FROM storyWorldBookEntries"))

    def test_duplicate_lore_aborts_whole_creation(self):
        before = self.lore()
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.start()
            self.sql(LORE, ("global", "new", "重复键"))
        self.assertEqual(self.lore(), before)
        self.assertEqual([row[0] for row in self.sql(LIST)], ["prior"])

    def test_new_lore_follows_only_its_session(self):
        prior = self.lore()
        with self.db:
            self.start()
        self.assertEqual(self.lore() - prior, {("new", "新局卡内资料")})
        self.assertEqual([row[0] for row in self.sql(LIST)], ["new", "prior"])
        self.assertTrue(self.sql(CHECK, ("new", None, None, None, 0)).fetchone())
        self.assertEqual(self.sql(CONTEXT, ("new",)).fetchone(), ("执伞人", "original", "", ""))
        with self.db:
            self.sql("DELETE FROM storySessions WHERE id='new'")
        self.assertEqual(self.lore(), prior)

    def test_persona_change_updates_revision_without_mutating_opening_or_lore(self):
        with self.db:
            self.start()
        before = self.lore()
        revision = self.sql("SELECT historyRevision FROM storySessions WHERE id='new'").fetchone()[0]
        changed = '{"cast":{"name":"船夫"}}'
        with self.db:
            self.sql(CAST, ("掌镜人", changed, "new"))
        row = self.sql("SELECT roleName,profileJSON,customOpening,historyRevision FROM storySessions WHERE id='new'").fetchone()
        self.assertEqual(row, ("掌镜人", changed, "  {{user}}，灯芯呢？\n", revision + 1))
        self.assertEqual(self.sql(CONTEXT, ("prior",)).fetchone()[0], "旧主角")
        self.assertEqual(self.lore(), before)

    def test_no_partial_book_key_or_version_revival(self):
        for book, version in [("book", None), (None, "edition"), ("missing", "edition")]:
            with self.assertRaises(sqlite3.IntegrityError), self.db:
                self.sql(INSERT, ("bad", book, version, "无效", "original", "玩家", "", "", 3))
        with self.db:
            self.start()
            self.assertIsNotNone(self.sql(LOAD, ("prior",)).fetchone())
            self.sql("UPDATE books SET versionID='next' WHERE id='book'")
            self.assertIsNone(self.sql(LOAD, ("prior",)).fetchone())
            self.assertIsNotNone(self.sql(LOAD, ("new",)).fetchone())
            self.assertEqual(self.sql(FORK["session"], ("bad-fork", 3, 0, "prior")).rowcount, 0)
            self.assertEqual(self.sql(FORK["session"], ("child", 4, 0, "new")).rowcount, 1)
        self.assertEqual([row[:3] for row in self.sql(LIST)], [("child", None, None), ("new", None, None)])
        self.assertFalse(self.sql("PRAGMA foreign_key_check").fetchall())

    def test_connection_query_reads_roster_and_catalog_only(self):
        key = "a" * 64
        data = '{"cast":{"members":[{"card":{"name":"合成","sourceID":"' + key + '"}}]}}'
        with self.db:
            self.start()
            self.sql(PROFILE, (data, "开场", "prior"))
            self.sql(PROFILE, (data, "开场", "new"))

        def authorize(action, table, column, database, context):
            if action == sqlite3.SQLITE_READ:
                if table not in {"books", "storySessions"}:
                    return sqlite3.SQLITE_DENY
                if column in {"premise", "opening", "customOpening", "chatHeader"}:
                    return sqlite3.SQLITE_DENY
            return sqlite3.SQLITE_OK

        self.db.set_authorizer(authorize)
        self.assertEqual([r[0] for r in self.sql(CONNECTIONS, (key,))], ["new", "prior"])
        self.assertFalse(self.sql(CONNECTIONS, ("b" * 64,)).fetchall())
        self.db.set_authorizer(None)
        with self.db:
            self.sql("UPDATE books SET versionID='next' WHERE id='book'")
        self.assertEqual([r[0] for r in self.sql(CONNECTIONS, (key,))], ["new"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
