#!/usr/bin/env python3
"""Tests the Cursor chat helper with made-up databases in a temporary folder."""
import os
import sqlite3
import subprocess
import sys
import tempfile
from contextlib import closing
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.dont_write_bytecode = True
from cursor_db import TOKEN, cc, headers, linked_to, make_db  # noqa: E402

os.environ["AI_BRAIN_NO_PROCESS_CHECK"] = "1"


def run(*args, ok=True):
    done = subprocess.run([sys.executable, str(ROOT / "backup" / "cursor_chats.py"), *map(str, args)],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    out = done.stdout.decode("utf-8", "replace")
    assert (done.returncode == 0) == ok, out
    return out


def saved_copies(target):
    # Apple's SQLite leaves -wal and -shm files next to a database after closing it.
    return [p for p in target.parent.glob("state.vscdb.before-restore-*") if not p.name.endswith(("-wal", "-shm"))]


assert cc.plain("C:\\Users\\me\\app") == cc.plain("/C/Users/me/app") == cc.plain("c:/Users/me/app/") == "/c/Users/me/app"
assert cc.plain("/home/me") == "/home/me"

with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp).resolve()
    home = tmp / "new home"
    (home / "Projects" / "app").mkdir(parents=True)
    old_db = tmp / "old" / "state.vscdb"
    live = make_db(old_db, {
        "a": ("old1", "/Users/someone/Projects/app"),
        "b": ("old1", "/Users/someone/Projects/app"),
        "win": ("old2", "c:\\Users\\someone\\Projects\\app"),
        "later": ("old3", "/Users/someone/Projects/later"),
    })

    # Export while the database is open and its newest rows are still in the -wal file.
    copy = tmp / "copy.vscdb"
    run("export", old_db, copy)
    assert "Cursor chats: 4" in run("check", copy)
    assert TOKEN.encode() in copy.read_bytes()
    clean = tmp / "clean.vscdb"
    run("export", old_db, clean, "--skip-secrets")
    assert TOKEN.encode() not in clean.read_bytes(), "login left in the file"
    with closing(sqlite3.connect(str(clean))) as db:
        assert db.execute("SELECT key FROM ItemTable").fetchall() == [("theme",)]
    if os.name != "nt":
        assert (copy.stat().st_mode & 0o777) == 0o600

    # An open database is refused; a closed one is accepted and stays in WAL mode.
    assert "Cursor is open" in run("closed", old_db, ok=False)
    live.close()
    run("closed", old_db)
    with closing(sqlite3.connect(str(old_db))) as db:
        assert db.execute("PRAGMA journal_mode").fetchone()[0] == "wal"
    run("export", old_db, tmp / "closed-copy.vscdb")

    # Install over a database that already has its own chat.
    target = home / "Cursor" / "User" / "globalStorage" / "state.vscdb"
    own = make_db(target, {"own": ("new", str(home))})
    out = run("install", copy, target, "--home", home, "--old-home", "/Users/someone", ok=False)
    assert "Cursor is open" in out and copy.exists()
    own.close()
    out = run("install", copy, target, "--home", home, "--old-home", "/Users/someone")
    assert "reconnected to projects on this computer: 3" in out and "1 chat(s)  /Users/someone/Projects/later" in out, out
    expected = linked_to(home / "Projects" / "app", target)
    found = headers(target)
    assert found["a"] == found["b"] == found["win"] == expected, found
    assert found["later"][0] == "old3"
    saved = saved_copies(target)
    assert len(saved) == 1 and list(headers(saved[0])) == ["own"], "previous chats were not kept"

    # Nothing to do the second time, then the missing project appears.
    assert "on this computer: 0" in run("reconnect", target, "--home", home)
    assert len(saved_copies(target)) == 1
    (home / "Projects" / "later").mkdir()
    out = run("reconnect", target, "--home", home)
    assert "on this computer: 1" in out and "not on this computer" not in out, out
    assert headers(target)["later"] == linked_to(home / "Projects" / "later", target)

    # A damaged copy never replaces the current database.
    bad = tmp / "bad.vscdb"
    bad.write_bytes(b"not a database" * 1000)
    run("install", bad, target, "--home", home, ok=False)
    assert "later" in headers(target)

print("PASS: cursor-chats")
