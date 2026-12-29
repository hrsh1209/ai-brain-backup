#!/usr/bin/env python3
"""Made-up Cursor chat databases for the tests.

  make DB PROJECT_FOLDER     one chat linked to PROJECT_FOLDER with the ID "old-id"
  linked DB PROJECT_FOLDER   fail unless that chat is linked to PROJECT_FOLDER on this computer
"""
import json
import os
import sqlite3
import sys
from contextlib import closing
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "backup"))
import cursor_chats as cc  # noqa: E402

TOKEN = "made-up-login-value"


def make_db(path, chats):
    """chats: {chat id: (project id, project path)}. Returns the open connection."""
    path.parent.mkdir(parents=True, exist_ok=True)
    db = sqlite3.connect(str(path))
    db.execute("PRAGMA journal_mode = WAL")
    db.execute("CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB)")
    db.execute("CREATE TABLE cursorDiskKV (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB)")
    db.execute("CREATE TABLE composerHeaders (composerId TEXT PRIMARY KEY, workspaceId TEXT, value TEXT)")
    db.execute("INSERT INTO ItemTable VALUES ('cursorAuth/accessToken', ?), ('theme', 'dark')", (TOKEN,))
    for chat, (project, folder) in chats.items():
        identifier = {"id": project, "uri": {"$mid": 1, "fsPath": folder, "external": "x", "path": folder}}
        value = json.dumps({"composerId": chat, "name": "caf\u00e9", "workspaceIdentifier": identifier})
        db.execute("INSERT INTO composerHeaders VALUES (?, ?, ?)", (chat, project, value))
        db.execute("INSERT INTO cursorDiskKV VALUES (?, ?)", (f"composerData:{chat}", value.encode()))
    db.commit()
    return db


def headers(path):
    """{chat id: (project id, project path)}, after checking that all copies of the ID agree."""
    with closing(sqlite3.connect(str(path))) as db:
        found = {}
        for chat, project, value in db.execute("SELECT composerId, workspaceId, value FROM composerHeaders").fetchall():
            body = db.execute("SELECT value FROM cursorDiskKV WHERE key = ?", (f"composerData:{chat}",)).fetchone()[0]
            identifier = json.loads(value)["workspaceIdentifier"]
            assert isinstance(body, bytes) and json.loads(body)["workspaceIdentifier"] == identifier
            assert identifier["id"] == project
            found[chat] = (project, identifier["uri"]["fsPath"])
        return found


def linked_to(folder, db_path):
    return cc.project_id(str(folder), Path(db_path).parent.parent), cc.fs_path(str(folder))


if __name__ == "__main__":
    command, database, project_folder = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
    if command == "make":
        make_db(database, {"chat": ("old-id", str(project_folder))}).close()
    else:
        assert headers(database) == {"chat": linked_to(os.path.normpath(project_folder), database)}, headers(database)
