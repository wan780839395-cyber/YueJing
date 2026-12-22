import GRDB

enum LibrarySchema {
    static func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-books") { db in
            try db.create(table: "books") { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("encodingRaw", .text).notNull()
                t.column("versionID", .text).notNull()
                t.column("byteCount", .integer).notNull()
                t.column("utf16Count", .integer).notNull()
                t.column("addedAt", .double).notNull()
                t.column("lastReadAt", .double)
            }
        }
        migrator.registerMigration("v2-reading-state") { db in
            try db.alter(table: "books") { $0.add(column: "activeSession", .text) }
            try db.create(table: "progress") { t in
                t.primaryKey("bookID", .text).references("books", onDelete: .cascade)
                t.column("versionID", .text).notNull()
                t.column("unit", .text).notNull()
                t.column("rawByteOffset", .integer).notNull()
                t.column("lineFraction", .double).notNull()
                t.column("sessionID", .text).notNull()
                t.column("sequence", .integer).notNull()
            }
            try db.create(table: "preferences") { t in
                t.primaryKey("id", .integer)
                t.column("data", .blob).notNull()
            }
        }
        migrator.registerMigration("v3-derived-pointers") { db in
            try db.create(table: "derivedArtifacts") { t in
                t.primaryKey("bookID", .text).references("books", onDelete: .cascade)
                t.column("versionID", .text).notNull()
                t.column("generation", .text).notNull()
                t.column("manifestSHA256", .text).notNull()
                t.column("byteCount", .integer).notNull()
            }
        }
        migrator.registerMigration("v4-bookmarks") { db in
            try db.execute(sql: """
                CREATE TABLE bookmarks (
                    id TEXT NOT NULL PRIMARY KEY,
                    bookID TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                    versionID TEXT NOT NULL,
                    unit TEXT NOT NULL CHECK (unit = 'raw-byte-v1'),
                    rawByteOffset INTEGER NOT NULL CHECK (rawByteOffset >= 0),
                    createdAt DOUBLE NOT NULL,
                    chapterTitleSnapshot TEXT,
                    UNIQUE (bookID, versionID, unit, rawByteOffset)
                );
                CREATE INDEX bookmarks_book_created_id ON bookmarks(bookID, createdAt DESC, id ASC);
                """)
        }
        migrator.registerMigration("v5-bookmark-names") { db in
            try db.alter(table: "bookmarks") { $0.add(column: "customName", .text) }
        }
        migrator.registerMigration("v6-epub") { db in
            try db.execute(sql: """
                CREATE TABLE bookFormats (
                    bookID TEXT NOT NULL PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
                    format TEXT NOT NULL DEFAULT 'txt' CHECK(format IN ('txt','epub'))
                );
                INSERT INTO bookFormats(bookID) SELECT id FROM books;
                CREATE TABLE epubPackages (
                    bookID TEXT NOT NULL PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
                    versionID TEXT NOT NULL,
                    metadata BLOB NOT NULL,
                    cover BLOB
                );
                CREATE TABLE epubProgress (
                    bookID TEXT NOT NULL PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
                    versionID TEXT NOT NULL,
                    unit TEXT NOT NULL CHECK(unit = 'epub-text-node-utf16-v1'),
                    anchor BLOB NOT NULL,
                    sessionID TEXT NOT NULL,
                    sequence INTEGER NOT NULL CHECK(sequence > 0)
                );
                """)
        }
        migrator.registerMigration("v7-epub-ready-versions") { db in
            try db.create(table: "epubReadyVersions") { t in
                t.primaryKey("bookID", .text).references("books", onDelete: .cascade)
                t.column("directory", .text).notNull().unique()
            }
        }
        migrator.registerMigration("v8-epub-bookmarks") { db in
            try db.execute(sql: """
                CREATE TABLE epubBookmarks (
                    id TEXT NOT NULL PRIMARY KEY,
                    bookID TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                    versionID TEXT NOT NULL,
                    unit TEXT NOT NULL CHECK(unit = 'epub-text-node-utf16-v1'),
                    path TEXT NOT NULL,
                    node INTEGER NOT NULL CHECK(typeof(node) = 'integer' AND node >= 0),
                    utf16Offset INTEGER NOT NULL CHECK(typeof(utf16Offset) = 'integer' AND utf16Offset >= 0),
                    viewportOffset REAL CHECK(viewportOffset BETWEEN -16384 AND 16384),
                    title TEXT NOT NULL,
                    createdAt REAL NOT NULL,
                    UNIQUE(bookID, versionID, unit, path, node, utf16Offset)
                );
                CREATE INDEX epubBookmarks_scope_created_id
                    ON epubBookmarks(bookID, versionID, unit, createdAt DESC, id ASC);
                """)
        }
        // Not a child of books: these exact unlink obligations survive the catalog commit.
        migrator.registerMigration("v9-managed-file-removals") { db in
            try db.execute(sql: """
                CREATE TABLE managedRemovals (
                    kind TEXT NOT NULL, name TEXT NOT NULL, token TEXT NOT NULL, PRIMARY KEY(kind, name)
                ) WITHOUT ROWID
                """)
        }
        migrator.registerMigration("v10-story-sessions") { db in
            try db.execute(sql: """
                CREATE TABLE storySessions (
                    id TEXT NOT NULL PRIMARY KEY,
                    bookID TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                    versionID TEXT NOT NULL, bookTitle TEXT NOT NULL,
                    roleKind TEXT NOT NULL CHECK(roleKind IN ('canon','original')),
                    roleName TEXT NOT NULL, premise TEXT NOT NULL, opening TEXT NOT NULL,
                    createdAt DOUBLE NOT NULL
                );
                CREATE INDEX storySessions_book ON storySessions(bookID);
                """)
        }
        migrator.registerMigration("v11-story-turns") { db in
            try db.execute(sql: """
                CREATE TABLE storyTurns (
                    id TEXT NOT NULL PRIMARY KEY,
                    sessionID TEXT NOT NULL REFERENCES storySessions(id) ON DELETE CASCADE,
                    sequence INTEGER NOT NULL CHECK(typeof(sequence) = 'integer' AND sequence BETWEEN 1 AND 64),
                    action TEXT NOT NULL CHECK(typeof(action) = 'text' AND trim(action, char(9,10,11,12,13,32)) <> ''),
                    narration TEXT NOT NULL CHECK(typeof(narration) = 'text' AND narration <> ''),
                    consequence TEXT NOT NULL CHECK(typeof(consequence) = 'text' AND consequence <> ''),
                    UNIQUE(sessionID, sequence)
                );
                """)
        }
        migrator.registerMigration("v12-story-preset-versions") { db in
            try db.execute(sql: """
                CREATE TABLE storyPresetVersions (
                    id TEXT NOT NULL PRIMARY KEY CHECK(length(id) = 64),
                    name TEXT NOT NULL,
                    canSelect INTEGER NOT NULL CHECK(canSelect IN (0,1)),
                    snapshot BLOB NOT NULL,
                    importedAt REAL NOT NULL
                );
                ALTER TABLE storySessions ADD COLUMN presetID TEXT REFERENCES storyPresetVersions(id);
                """)
        }
        migrator.registerMigration("v13-story-model-turns") { db in
            try db.execute(sql: """
                CREATE TABLE storyModelOrigins (
                    turnID TEXT NOT NULL PRIMARY KEY REFERENCES storyTurns(id) ON DELETE CASCADE,
                    modelName TEXT NOT NULL CHECK(length(modelName) BETWEEN 1 AND 256)
                );
                """)
        }
        migrator.registerMigration("v14-story-memory") { db in
            try db.execute(sql: """
                CREATE TABLE storyMemoryJobs (
                    turnID TEXT NOT NULL PRIMARY KEY REFERENCES storyModelOrigins(turnID) ON DELETE CASCADE,
                    state TEXT NOT NULL DEFAULT 'pending' CHECK(state IN ('pending','done'))
                );
                -- Only future model origins enqueue work; upgrading never reinterprets a saved turn.
                CREATE TRIGGER storyModelOrigin_enqueue AFTER INSERT ON storyModelOrigins BEGIN
                    INSERT INTO storyMemoryJobs(turnID) VALUES(NEW.turnID);
                END;
                CREATE TRIGGER storyMemoryJob_initial BEFORE INSERT ON storyMemoryJobs
                WHEN NEW.state <> 'pending' OR EXISTS(SELECT 1 FROM storyMemoryJobs WHERE turnID=NEW.turnID)
                BEGIN SELECT RAISE(ABORT,'invalid initial job'); END;
                CREATE TRIGGER storyMemoryJob_transition BEFORE UPDATE ON storyMemoryJobs
                WHEN NEW.turnID <> OLD.turnID OR OLD.state <> 'pending' OR NEW.state <> 'done'
                BEGIN SELECT RAISE(ABORT,'invalid job transition'); END;
                CREATE TRIGGER storyMemoryJob_keep BEFORE DELETE ON storyMemoryJobs
                WHEN EXISTS(SELECT 1 FROM storyModelOrigins WHERE turnID=OLD.turnID)
                BEGIN SELECT RAISE(ABORT,'job belongs to origin'); END;

                CREATE TABLE storyMemoryEvents (
                    turnID TEXT NOT NULL REFERENCES storyMemoryJobs(turnID) ON DELETE CASCADE,
                    kind TEXT NOT NULL CHECK(kind IN ('possession','promise','knowledge')),
                    subject TEXT NOT NULL CHECK(length(subject)>0), value TEXT NOT NULL CHECK(length(value)>0),
                    evidence TEXT NOT NULL CHECK(length(evidence)>0), PRIMARY KEY(turnID,kind,subject)
                ) WITHOUT ROWID;
                CREATE TRIGGER storyMemoryEvent_admit BEFORE INSERT ON storyMemoryEvents
                WHEN NOT EXISTS(SELECT 1 FROM storyMemoryJobs j JOIN storyTurns t ON t.id=j.turnID
                    WHERE j.turnID=NEW.turnID AND j.state='pending'
                    AND instr(CAST(t.narration AS BLOB),CAST(NEW.evidence AS BLOB))>0)
                    OR EXISTS(SELECT 1 FROM storyMemoryEvents
                        WHERE turnID=NEW.turnID AND kind=NEW.kind AND subject=NEW.subject)
                BEGIN SELECT RAISE(ABORT,'invalid memory event'); END;
                CREATE TRIGGER storyMemoryEvent_immutable BEFORE UPDATE ON storyMemoryEvents
                BEGIN SELECT RAISE(ABORT,'immutable memory event'); END;
                CREATE TRIGGER storyMemoryEvent_keep BEFORE DELETE ON storyMemoryEvents
                WHEN EXISTS(SELECT 1 FROM storyMemoryJobs WHERE turnID=OLD.turnID)
                BEGIN SELECT RAISE(ABORT,'event belongs to job'); END;
                """)
        }
        migrator.registerMigration("v15-story-forks") { db in
            try db.execute(sql: """
                -- Historical UUIDs, not owning foreign keys: keep provenance after source deletion.
                ALTER TABLE storySessions ADD COLUMN parentSessionID TEXT;
                ALTER TABLE storySessions ADD COLUMN forkSequence INTEGER CHECK(
                    (parentSessionID IS NULL AND forkSequence IS NULL) OR
                    (parentSessionID IS NOT NULL AND typeof(forkSequence)='integer' AND forkSequence BETWEEN 0 AND 64));
                ALTER TABLE storyTurns ADD COLUMN sourceSessionID TEXT;
                ALTER TABLE storyTurns ADD COLUMN sourceTurnID TEXT CHECK((sourceSessionID IS NULL) = (sourceTurnID IS NULL));

                -- Forks copy the source job explicitly. An inherited v13 origin must not enqueue work.
                DROP TRIGGER storyModelOrigin_enqueue;
                CREATE TRIGGER storyModelOrigin_enqueue AFTER INSERT ON storyModelOrigins
                WHEN EXISTS(SELECT 1 FROM storyTurns WHERE id=NEW.turnID AND sourceTurnID IS NULL)
                BEGIN INSERT INTO storyMemoryJobs(turnID) VALUES(NEW.turnID); END;
                """)
            try db.execute(sql: StoryRecallClips.schemaSQL)
        }
        migrator.registerMigration("v16-tavern-core") { db in
            try db.execute(sql: """
                CREATE TABLE storyWorldBookEntries (
                    id TEXT NOT NULL PRIMARY KEY,
                    sessionID TEXT REFERENCES storySessions(id) ON DELETE CASCADE,
                    keywords TEXT NOT NULL, content TEXT NOT NULL,
                    constant INTEGER NOT NULL CHECK(constant IN (0,1)), priority INTEGER NOT NULL,
                    scanDepth INTEGER NOT NULL CHECK(scanDepth >= 0),
                    position TEXT NOT NULL CHECK(position IN ('beforePreset','afterPreset','beforeHistory','afterHistory')),
                    enabled INTEGER NOT NULL CHECK(enabled IN (0,1))
                );
                CREATE INDEX storyWorldBookScope ON storyWorldBookEntries(sessionID, priority);
                CREATE TABLE storyRegexRules (
                    id TEXT NOT NULL PRIMARY KEY,
                    sessionID TEXT REFERENCES storySessions(id) ON DELETE CASCADE,
                    name TEXT NOT NULL, pattern TEXT NOT NULL, replacement TEXT NOT NULL,
                    stage TEXT NOT NULL CHECK(stage IN ('promptHistory','display')), priority INTEGER NOT NULL,
                    enabled INTEGER NOT NULL CHECK(enabled IN (0,1))
                );
                CREATE INDEX storyRegexScope ON storyRegexRules(sessionID, priority);
                CREATE TABLE storyVariableSnapshots (
                    sessionID TEXT NOT NULL PRIMARY KEY REFERENCES storySessions(id) ON DELETE CASCADE,
                    snapshot BLOB NOT NULL
                );
                """)
        }
        migrator.registerMigration("v17-recurring-story-analysis") { db in
            // Branch and ordering come from the owning turn, not model-supplied identifiers.
            try db.execute(sql: """
                CREATE TABLE storyAnalysisSummaries (
                    turnID TEXT NOT NULL REFERENCES storyTurns(id) ON DELETE CASCADE,
                    text TEXT NOT NULL
                );
                CREATE INDEX storyAnalysisTurn ON storyAnalysisSummaries(turnID);
                """)
        }
        migrator.registerMigration("v18-vector-memory") { db in
            try db.execute(sql: """
                CREATE TABLE storyVectorMemory (
                    sessionID TEXT NOT NULL, turnSequence INTEGER NOT NULL,
                    textSnippet TEXT NOT NULL, vectorJSON TEXT NOT NULL, spaceID TEXT NOT NULL,
                    PRIMARY KEY(sessionID, turnSequence),
                    FOREIGN KEY(sessionID, turnSequence) REFERENCES storyTurns(sessionID, sequence) ON DELETE CASCADE
                ) WITHOUT ROWID;
                """)
        }
        // GRDB disables foreign keys BEFORE the transaction and checks them before commit.
        // Stage rows rather than renaming either parent: dependent triggers and composite
        // foreign keys keep referring to the original names throughout the rebuild.
        migrator.registerMigration("v19-remove-story-caps", foreignKeyChecks: .deferred) { db in
            guard try Int.fetchOne(db, sql: "PRAGMA foreign_keys") == 0 else { throw StoryTurnError.storage }
            try db.execute(sql: """
                CREATE TEMP TABLE v19Sessions AS SELECT * FROM storySessions;
                CREATE TEMP TABLE v19Turns AS SELECT * FROM storyTurns;
                DROP TABLE storyTurns;
                DROP TABLE storySessions;
                CREATE TABLE storySessions (
                    id TEXT NOT NULL PRIMARY KEY,
                    bookID TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                    versionID TEXT NOT NULL, bookTitle TEXT NOT NULL,
                    roleKind TEXT NOT NULL CHECK(roleKind IN ('canon','original')),
                    roleName TEXT NOT NULL, premise TEXT NOT NULL, opening TEXT NOT NULL,
                    createdAt DOUBLE NOT NULL, presetID TEXT REFERENCES storyPresetVersions(id),
                    parentSessionID TEXT,
                    forkSequence INTEGER CHECK((parentSessionID IS NULL AND forkSequence IS NULL) OR
                        (parentSessionID IS NOT NULL AND typeof(forkSequence)='integer' AND forkSequence >= 0))
                );
                INSERT INTO storySessions SELECT id,bookID,versionID,bookTitle,roleKind,roleName,premise,
                    opening,createdAt,presetID,parentSessionID,forkSequence FROM v19Sessions;
                CREATE INDEX storySessions_book ON storySessions(bookID);
                CREATE TABLE storyTurns (
                    id TEXT NOT NULL PRIMARY KEY,
                    sessionID TEXT NOT NULL REFERENCES storySessions(id) ON DELETE CASCADE,
                    sequence INTEGER NOT NULL CHECK(typeof(sequence) = 'integer' AND sequence >= 1),
                    action TEXT NOT NULL CHECK(typeof(action) = 'text' AND trim(action, char(9,10,11,12,13,32)) <> ''),
                    narration TEXT NOT NULL CHECK(typeof(narration) = 'text' AND narration <> ''),
                    consequence TEXT NOT NULL CHECK(typeof(consequence) = 'text' AND consequence <> ''),
                    sourceSessionID TEXT,
                    sourceTurnID TEXT CHECK((sourceSessionID IS NULL) = (sourceTurnID IS NULL)),
                    UNIQUE(sessionID, sequence)
                );
                INSERT INTO storyTurns SELECT id,sessionID,sequence,action,narration,consequence,
                    sourceSessionID,sourceTurnID FROM v19Turns;
                CREATE TRIGGER storyRecallClips_source BEFORE UPDATE OF narration ON storyTurns
                WHEN NEW.narration IS NOT OLD.narration AND EXISTS(SELECT 1 FROM storyRecallClips WHERE turnID=OLD.id)
                BEGIN SELECT RAISE(ABORT,'immutable recall source'); END;
                DROP TABLE v19Turns;
                DROP TABLE v19Sessions;
                """)
        }
        migrator.registerMigration("v20-immersive-opening") { db in
            try db.execute(sql: """
                ALTER TABLE storySessions ADD COLUMN customOpening TEXT;
                ALTER TABLE storySessions ADD COLUMN profileJSON TEXT;
                """)
        }
        migrator.registerMigration("v21-world-book-groups") { db in
            try db.execute(sql: "ALTER TABLE storyWorldBookEntries ADD COLUMN groupName TEXT")
        }
        migrator.registerMigration("v22-worldbook-spoiler-guard") { db in
            try db.execute(sql: "ALTER TABLE storyWorldBookEntries ADD COLUMN spoilerGuard INTEGER NOT NULL DEFAULT 0")
        }
        migrator.registerMigration("v23-worldbook-triggers") { db in
            try db.execute(sql: """
                ALTER TABLE storyWorldBookEntries ADD COLUMN triggers TEXT;
                CREATE TABLE storyWorldBookActivations (
                    turnID TEXT NOT NULL REFERENCES storyTurns(id) ON DELETE CASCADE,
                    entryID TEXT NOT NULL REFERENCES storyWorldBookEntries(id) ON DELETE CASCADE,
                    PRIMARY KEY(turnID, entryID)
                );
                """)
        }
        // A conversation may be independent of a book. A linked conversation still owns a
        // real versioned FK and follows its book on deletion. Keep the original table names
        // throughout the rebuild so the evidence triggers and composite FKs remain valid.
        migrator.registerMigration("v24-story-timeline", foreignKeyChecks: .deferred) { db in
            guard try Int.fetchOne(db, sql: "PRAGMA foreign_keys") == 0 else { throw StoryTurnError.storage }
            try db.execute(sql: """
                CREATE TEMP TABLE v24Sessions AS SELECT * FROM storySessions;
                CREATE TEMP TABLE v24Turns AS SELECT * FROM storyTurns;
                DROP TABLE storyTurns;
                DROP TABLE storySessions;
                CREATE TABLE storySessions (
                    id TEXT NOT NULL PRIMARY KEY,
                    bookID TEXT REFERENCES books(id) ON DELETE CASCADE, versionID TEXT,
                    bookTitle TEXT NOT NULL, roleKind TEXT NOT NULL CHECK(roleKind IN ('canon','original')),
                    roleName TEXT NOT NULL, premise TEXT NOT NULL, opening TEXT NOT NULL,
                    createdAt DOUBLE NOT NULL, presetID TEXT REFERENCES storyPresetVersions(id),
                    parentSessionID TEXT, forkSequence INTEGER CHECK(
                        (parentSessionID IS NULL AND forkSequence IS NULL) OR
                        (parentSessionID IS NOT NULL AND typeof(forkSequence)='integer' AND forkSequence >= 0)),
                    customOpening TEXT, profileJSON TEXT, chatHeader BLOB, pluginState BLOB, browserMetadata BLOB,
                    historyRevision INTEGER NOT NULL DEFAULT 0,
                    CHECK((bookID IS NULL) = (versionID IS NULL))
                );
                INSERT INTO storySessions(id,bookID,versionID,bookTitle,roleKind,roleName,premise,opening,
                    createdAt,presetID,parentSessionID,forkSequence,customOpening,profileJSON)
                SELECT id,bookID,versionID,bookTitle,roleKind,roleName,premise,opening,
                    createdAt,presetID,parentSessionID,forkSequence,customOpening,profileJSON FROM v24Sessions;
                CREATE INDEX storySessions_book ON storySessions(bookID);
                CREATE TABLE storyTurns (
                    id TEXT NOT NULL PRIMARY KEY,
                    sessionID TEXT NOT NULL REFERENCES storySessions(id) ON DELETE CASCADE,
                    sequence INTEGER NOT NULL CHECK(typeof(sequence)='integer' AND sequence >= 1),
                    action TEXT NOT NULL, narration TEXT NOT NULL, consequence TEXT NOT NULL,
                    sourceSessionID TEXT,
                    sourceTurnID TEXT CHECK((sourceSessionID IS NULL) = (sourceTurnID IS NULL)),
                    messageJSON BLOB,
                    CHECK(messageJSON IS NOT NULL OR
                        (trim(action,char(9,10,11,12,13,32))<>'' AND narration<>'' AND consequence<>'')),
                    UNIQUE(sessionID,sequence)
                );
                INSERT INTO storyTurns(id,sessionID,sequence,action,narration,consequence,sourceSessionID,sourceTurnID)
                SELECT id,sessionID,sequence,action,narration,consequence,sourceSessionID,sourceTurnID FROM v24Turns;
                CREATE TRIGGER storyRecallClips_source BEFORE UPDATE OF narration ON storyTurns
                WHEN NEW.narration IS NOT OLD.narration AND EXISTS(SELECT 1 FROM storyRecallClips WHERE turnID=OLD.id)
                BEGIN SELECT RAISE(ABORT,'immutable recall source'); END;
                DROP TABLE v24Turns;
                DROP TABLE v24Sessions;

                CREATE TRIGGER storyRevisionInsert AFTER INSERT ON storyTurns BEGIN
                    UPDATE storySessions SET historyRevision=historyRevision+1 WHERE id=NEW.sessionID;
                END;
                CREATE TRIGGER storyRevisionDelete AFTER DELETE ON storyTurns BEGIN
                    UPDATE storySessions SET historyRevision=historyRevision+1 WHERE id=OLD.sessionID;
                END;
                CREATE TRIGGER storyRevisionEdit AFTER UPDATE OF action,narration,messageJSON ON storyTurns BEGIN
                    UPDATE storySessions SET historyRevision=historyRevision+1 WHERE id=NEW.sessionID;
                END;
                CREATE TRIGGER storyRevisionCast AFTER UPDATE OF profileJSON,roleName,customOpening,presetID ON storySessions
                WHEN OLD.profileJSON IS NOT NEW.profileJSON OR OLD.roleName IS NOT NEW.roleName
                    OR OLD.customOpening IS NOT NEW.customOpening OR OLD.presetID IS NOT NEW.presetID BEGIN
                    UPDATE storySessions SET historyRevision=historyRevision+1 WHERE id=NEW.id;
                END;

                -- One content-addressed copy per distinct local state, shared by consecutive
                -- turns. Frames belong to a position, even when its selected reply is replaced.
                CREATE TABLE storyBranchSnapshots (
                    sessionID TEXT NOT NULL REFERENCES storySessions(id) ON DELETE CASCADE,
                    digest TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(sessionID,digest)
                ) WITHOUT ROWID;
                CREATE TABLE storyTurnFrames (
                    sessionID TEXT NOT NULL REFERENCES storySessions(id) ON DELETE CASCADE,
                    sequence INTEGER NOT NULL, beforeDigest TEXT, selected INTEGER NOT NULL DEFAULT 0 CHECK(selected>=0),
                    legacyBaseline BLOB,
                    PRIMARY KEY(sessionID,sequence),
                    FOREIGN KEY(sessionID,beforeDigest) REFERENCES storyBranchSnapshots(sessionID,digest),
                    FOREIGN KEY(sessionID,sequence) REFERENCES storyTurns(sessionID,sequence) DEFERRABLE INITIALLY DEFERRED
                ) WITHOUT ROWID;
                CREATE TABLE storyReplyChoices (
                    sessionID TEXT NOT NULL, sequence INTEGER NOT NULL, ordinal INTEGER NOT NULL CHECK(ordinal>=0),
                    payload BLOB NOT NULL, PRIMARY KEY(sessionID,sequence,ordinal),
                    FOREIGN KEY(sessionID,sequence) REFERENCES storyTurnFrames(sessionID,sequence) ON DELETE CASCADE
                ) WITHOUT ROWID;
                CREATE TRIGGER storyPruneFrames AFTER DELETE ON storyTurnFrames WHEN OLD.beforeDigest IS NOT NULL BEGIN
                    DELETE FROM storyBranchSnapshots WHERE sessionID=OLD.sessionID AND digest=OLD.beforeDigest
                        AND NOT EXISTS(SELECT 1 FROM storyTurnFrames
                                       WHERE sessionID=OLD.sessionID AND beforeDigest=OLD.beforeDigest);
                END;
                CREATE INDEX storyFrameState ON storyTurnFrames(sessionID,beforeDigest);

                -- Rowid is not stable across restores or VACUUM. Preserve the legacy
                -- insertion order for ties and never recycle it after removing a row.
                ALTER TABLE storyWorldBookEntries ADD COLUMN tavernOrder INTEGER;
                ALTER TABLE storyWorldBookEntries ADD COLUMN analysisHistory TEXT;
                ALTER TABLE storyRegexRules ADD COLUMN tavernOrder INTEGER;
                UPDATE storyWorldBookEntries SET tavernOrder=rowid;
                UPDATE storyRegexRules SET tavernOrder=rowid;
                -- Document content is immutable. Branch links carry a stable
                -- version, so edits and removal cannot change a sibling's file.
                CREATE TABLE storyDataBankFiles (
                    digest TEXT PRIMARY KEY NOT NULL, length INTEGER NOT NULL CHECK(length>0),
                    target INTEGER NOT NULL CHECK(target>0)
                ) WITHOUT ROWID;
                CREATE TABLE storyDataBankBlocks (
                    digest TEXT NOT NULL REFERENCES storyDataBankFiles(digest) ON DELETE CASCADE,
                    number INTEGER NOT NULL CHECK(number>=1), startUTF16 INTEGER NOT NULL CHECK(startUTF16>=0),
                    content TEXT NOT NULL CHECK(length(content)>0),
                    PRIMARY KEY(digest,number)
                ) WITHOUT ROWID;
                CREATE TABLE storyDataBankLinks (
                    id TEXT NOT NULL PRIMARY KEY, version TEXT NOT NULL,
                    sessionID TEXT REFERENCES storySessions(id) ON DELETE CASCADE, cardKey TEXT,
                    title TEXT NOT NULL, mode TEXT NOT NULL CHECK(mode IN ('related','always','off')),
                    digest TEXT NOT NULL REFERENCES storyDataBankFiles(digest)
                );
                CREATE INDEX storyDataBankScope ON storyDataBankLinks(sessionID,cardKey);
                CREATE INDEX storyDataBankUses ON storyDataBankLinks(digest);
                CREATE TRIGGER storyDataBankRemove AFTER DELETE ON storyDataBankLinks BEGIN
                    DELETE FROM storyDataBankFiles WHERE digest=OLD.digest
                        AND NOT EXISTS (SELECT 1 FROM storyDataBankLinks WHERE digest=OLD.digest);
                END;
                CREATE TRIGGER storyDataBankReplace AFTER UPDATE OF digest ON storyDataBankLinks
                WHEN NEW.digest<>OLD.digest BEGIN
                    DELETE FROM storyDataBankFiles WHERE digest=OLD.digest
                        AND NOT EXISTS (SELECT 1 FROM storyDataBankLinks WHERE digest=OLD.digest);
                END;
                CREATE TABLE storyDataBankPreferences (
                    sessionID TEXT NOT NULL PRIMARY KEY REFERENCES storySessions(id) ON DELETE CASCADE,
                    relatedCount INTEGER CHECK(relatedCount>0)
                ) WITHOUT ROWID;
                CREATE TABLE storyTavernOrderClock (
                    id INTEGER PRIMARY KEY CHECK(id=1), lastOrder INTEGER NOT NULL
                );
                INSERT INTO storyTavernOrderClock VALUES(1, MAX(
                    COALESCE((SELECT MAX(tavernOrder) FROM storyWorldBookEntries),0),
                    COALESCE((SELECT MAX(tavernOrder) FROM storyRegexRules),0)));
                CREATE TRIGGER storyEntryOrder AFTER INSERT ON storyWorldBookEntries WHEN NEW.tavernOrder IS NULL BEGIN
                    UPDATE storyTavernOrderClock SET lastOrder=lastOrder+1;
                    UPDATE storyWorldBookEntries SET tavernOrder=(SELECT lastOrder FROM storyTavernOrderClock) WHERE id=NEW.id;
                END;
                CREATE TRIGGER storyRuleOrder AFTER INSERT ON storyRegexRules WHEN NEW.tavernOrder IS NULL BEGIN
                    UPDATE storyTavernOrderClock SET lastOrder=lastOrder+1;
                    UPDATE storyRegexRules SET tavernOrder=(SELECT lastOrder FROM storyTavernOrderClock) WHERE id=NEW.id;
                END;
                """)
        }
        // The v16 table predates the source stage. Retain both ordering keys
        // and copy rows before reinstalling the shared insertion clock.
        migrator.registerMigration("v25-story-source-regex") { db in
            try db.execute(sql: """
                CREATE TABLE storyRegexRulesV25 (
                    id TEXT NOT NULL PRIMARY KEY,
                    sessionID TEXT REFERENCES storySessions(id) ON DELETE CASCADE,
                    name TEXT NOT NULL, pattern TEXT NOT NULL, replacement TEXT NOT NULL,
                    stage TEXT NOT NULL CHECK(stage IN ('source','promptHistory','display')), priority INTEGER NOT NULL,
                    enabled INTEGER NOT NULL CHECK(enabled IN (0,1)), tavernOrder INTEGER
                );
                INSERT INTO storyRegexRulesV25(rowid,id,sessionID,name,pattern,replacement,stage,priority,enabled,tavernOrder)
                    SELECT rowid,id,sessionID,name,pattern,replacement,stage,priority,enabled,tavernOrder FROM storyRegexRules;
                DROP TABLE storyRegexRules;
                ALTER TABLE storyRegexRulesV25 RENAME TO storyRegexRules;
                CREATE INDEX storyRegexScope ON storyRegexRules(sessionID, priority);
                CREATE TRIGGER storyRuleOrder AFTER INSERT ON storyRegexRules WHEN NEW.tavernOrder IS NULL BEGIN
                    UPDATE storyTavernOrderClock SET lastOrder=lastOrder+1;
                    UPDATE storyRegexRules SET tavernOrder=(SELECT lastOrder FROM storyTavernOrderClock) WHERE id=NEW.id;
                END;
                """)
        }
        // Expand the closed event vocabulary. Keep the column order, binary
        // slot key, immutable evidence and pending → done ownership unchanged.
        // Copy before installing the triggers so historical done rows remain
        // byte-identical and never have to be reopened or re-interpreted.
        migrator.registerMigration("v26-story-memory-evidence") { db in
            try db.execute(sql: """
                CREATE TABLE storyMemoryEventsV26 (
                    turnID TEXT NOT NULL REFERENCES storyMemoryJobs(turnID) ON DELETE CASCADE,
                    kind TEXT NOT NULL CHECK(kind IN ('possession','promise','knowledge','location','state','event')),
                    subject TEXT NOT NULL CHECK(length(subject)>0), value TEXT NOT NULL CHECK(length(value)>0),
                    evidence TEXT NOT NULL CHECK(length(evidence)>0), PRIMARY KEY(turnID,kind,subject)
                ) WITHOUT ROWID;
                INSERT INTO storyMemoryEventsV26(turnID,kind,subject,value,evidence)
                    SELECT turnID,kind,subject,value,evidence FROM storyMemoryEvents;
                DROP TABLE storyMemoryEvents;
                ALTER TABLE storyMemoryEventsV26 RENAME TO storyMemoryEvents;
                CREATE TRIGGER storyMemoryEvent_admit BEFORE INSERT ON storyMemoryEvents
                WHEN NOT EXISTS(SELECT 1 FROM storyMemoryJobs j JOIN storyTurns t ON t.id=j.turnID
                    WHERE j.turnID=NEW.turnID AND j.state='pending'
                    AND instr(CAST(t.narration AS BLOB),CAST(NEW.evidence AS BLOB))>0)
                    OR EXISTS(SELECT 1 FROM storyMemoryEvents
                        WHERE turnID=NEW.turnID AND kind=NEW.kind AND subject=NEW.subject)
                BEGIN SELECT RAISE(ABORT,'invalid memory event'); END;
                CREATE TRIGGER storyMemoryEvent_immutable BEFORE UPDATE ON storyMemoryEvents
                BEGIN SELECT RAISE(ABORT,'immutable memory event'); END;
                CREATE TRIGGER storyMemoryEvent_keep BEFORE DELETE ON storyMemoryEvents
                WHEN EXISTS(SELECT 1 FROM storyMemoryJobs WHERE turnID=OLD.turnID)
                BEGIN SELECT RAISE(ABORT,'event belongs to job'); END;
                """)
        }
        // One outstanding need per branch and purpose (per identity for introductions).
        // Keep no prompt, answer, credential, actor name or private world information here.
        migrator.registerMigration("v27-story-automatic-work") { db in
            try db.execute(sql: """
                CREATE TABLE storyAutomaticWork (
                    sessionID TEXT NOT NULL REFERENCES storySessions(id) ON DELETE CASCADE,
                    slot TEXT NOT NULL,
                    turnID TEXT NOT NULL REFERENCES storyTurns(id) ON DELETE CASCADE,
                    status TEXT NOT NULL, lastAttempt INTEGER, review TEXT NOT NULL,
                    PRIMARY KEY(sessionID,slot)
                ) WITHOUT ROWID;
                CREATE INDEX storyAutomaticWork_turn ON storyAutomaticWork(turnID);
                CREATE TRIGGER storyAutomaticWork_owner BEFORE INSERT ON storyAutomaticWork
                WHEN NOT EXISTS (SELECT 1 FROM storyTurns WHERE id=NEW.turnID AND sessionID=NEW.sessionID)
                BEGIN SELECT RAISE(ABORT,'invalid automatic work owner'); END;
                CREATE TRIGGER storyAutomaticWork_origin BEFORE UPDATE OF turnID,sessionID,slot ON storyAutomaticWork
                BEGIN SELECT RAISE(ABORT,'immutable automatic work origin'); END;
                CREATE TRIGGER storyAutomaticWork_edit AFTER UPDATE OF action,narration,messageJSON,sequence ON storyTurns
                WHEN OLD.action IS NOT NEW.action OR OLD.narration IS NOT NEW.narration OR
                     OLD.messageJSON IS NOT NEW.messageJSON OR OLD.sequence<>NEW.sequence
                BEGIN
                    DELETE FROM storyAutomaticWork WHERE sessionID=OLD.sessionID AND EXISTS (
                        SELECT 1 FROM storyTurns WHERE id=storyAutomaticWork.turnID AND sequence>=min(OLD.sequence,NEW.sequence)
                    );
                END;
                CREATE TRIGGER storyAutomaticWork_cut AFTER DELETE ON storyTurns
                BEGIN
                    DELETE FROM storyAutomaticWork WHERE sessionID=OLD.sessionID AND EXISTS (
                        SELECT 1 FROM storyTurns WHERE id=storyAutomaticWork.turnID AND sequence>OLD.sequence
                    );
                END;
                """)
        }
        return migrator
    }
}
