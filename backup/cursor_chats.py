#!/usr/bin/env python3
"""Back up, restore and reconnect Cursor's chat database (globalStorage/state.vscdb).

Called by ai-brain-backup and restore; Python 3.9+ standard library only.
Cursor links each chat to a project ID made from the folder's path and creation time, so
the same project gets another ID on another computer. Restored chats stay hidden until
their ID is changed. The database layout is not documented by Cursor and may change.

  export DB OUT [--skip-secrets]    consistent copy, also while Cursor is open
  check FILE                        verify a copy and count its chats
  closed DB                         fail if Cursor is open
  install FILE DB --home H [--old-home O]   replace DB, keeping the current one
  reconnect DB --home H [--old-home O]      relink chats, for example after cloning a project
"""
import argparse
import hashlib
import json
import os
import platform
import re
import shutil
import sqlite3
import subprocess
import sys
import time
from contextlib import closing
from pathlib import Path

SYSTEM = platform.system()
LOGIN_KEYS = ("secret://%", "cursorAuth/%", "mcpOAuth%", "%accessToken%", "%refreshToken%",
              "%connectionToken%", "%apiKey%", "%credential%")


class Problem(Exception):
    pass


def connect(path, timeout=30):
    # mode=rw never creates a missing file
    return sqlite3.connect(Path(path).resolve().as_uri() + "?mode=rw", uri=True, timeout=timeout)


def tables(db):
    return {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}


def export(source, target, skip_secrets):
    source, target = Path(source), Path(target)
    size = sum(p.stat().st_size for p in (source, Path(f"{source}-wal")) if p.exists())
    # Removing logins rebuilds the file, which needs up to twice its size in extra space.
    if shutil.disk_usage(target.parent).free < size * (3 if skip_secrets else 1) + 200_000_000:
        raise Problem("not enough free disk space for a temporary copy of the Cursor chats")
    target.unlink(missing_ok=True)
    os.close(os.open(target, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
    with closing(connect(source)) as live, closing(connect(target)) as copy:
        live.backup(copy)
        copy.execute("PRAGMA journal_mode = DELETE")  # keep everything in one file
        if skip_secrets:
            for table in {"ItemTable", "cursorDiskKV"} & tables(copy):
                for pattern in LOGIN_KEYS if table == "ItemTable" else LOGIN_KEYS[:3]:
                    copy.execute(f"DELETE FROM {table} WHERE key LIKE ?", (pattern,))
            copy.commit()
            copy.execute("PRAGMA temp_store = MEMORY" if size < 200_000_000 else "PRAGMA temp_store = FILE")
            copy.execute("VACUUM")  # deleted rows would otherwise stay readable in the file


def check(path):
    with closing(connect(path)) as db:
        result = db.execute("PRAGMA quick_check(1)").fetchone()[0]
        if result != "ok":
            raise Problem(f"the Cursor chat database is damaged: {result}")
        if "composerHeaders" not in tables(db):
            print("Cursor chats: database OK, but its layout is not known to this tool")
            return
        print(f"Cursor chats: {db.execute('SELECT count(*) FROM composerHeaders').fetchone()[0]}")


def cursor_process():
    if os.environ.get("AI_BRAIN_NO_PROCESS_CHECK") == "1":  # for tests in throwaway homes
        return False
    try:
        if SYSTEM == "Windows":
            out = subprocess.run(["tasklist", "/FI", "IMAGENAME eq Cursor.exe", "/NH"], stdout=subprocess.PIPE).stdout
            return b"cursor.exe" in out.lower()
        name = "Cursor" if SYSTEM == "Darwin" else "cursor"
        return subprocess.run(["pgrep", "-x", name], stdout=subprocess.DEVNULL).returncode == 0
    except OSError:
        return False


def require_closed(path):
    """Fail if Cursor is open. Also merges the -wal file into the database."""
    message = "Cursor is open. Quit it completely, then try again."
    if cursor_process():
        raise Problem(message)
    if not Path(path).exists():
        return
    with closing(connect(path, timeout=2)) as db:
        wal = db.execute("PRAGMA journal_mode").fetchone()[0] == "wal"
        try:
            # SQLite only allows this switch when nobody else has the database open.
            if db.execute("PRAGMA journal_mode = DELETE").fetchone()[0] != "delete":
                raise Problem(message)
        except sqlite3.OperationalError as error:
            if "locked" in str(error) or "busy" in str(error):
                raise Problem(message) from None
            raise
        if wal:
            db.execute("PRAGMA journal_mode = WAL")


def plain(path):
    """Comparable form of a path from any OS: C:\\Users\\me and /C/Users/me become /c/Users/me."""
    path = path.replace("\\", "/")
    drive = re.match(r"^/?([A-Za-z]):?(?=/|$)", path)
    if drive and (":" in drive.group(0) or drive.group(0).startswith("/")):
        path = "/" + drive.group(1).lower() + path[drive.end():]
    return path.rstrip("/") or "/"


def find_local(old_path, home, old_home):
    """Where a project from the old computer is on this one, or None."""
    old = plain(old_path)
    candidates = []
    base = plain(old_home) if old_home else None
    if base and (old == base or old.startswith(base + "/")):
        candidates.append(home + old[len(base):])
    candidates.append(old_path)
    user_folder = re.match(r"^(?:/[a-z])?/(?:Users|home)/[^/]+(/.*)?$", old)
    if user_folder:
        candidates.append(home + (user_folder.group(1) or ""))
    return next((os.path.normpath(c) for c in candidates if os.path.isabs(c) and os.path.exists(c)), None)


def fs_path(path):
    # Cursor writes Windows drive letters in lower case.
    return path[0].lower() + path[1:] if SYSTEM == "Windows" and path[1:2] == ":" else path


def project_id(path, user_dir):
    """The ID Cursor uses for this folder or .code-workspace file on this computer."""
    path = fs_path(path)
    if os.path.isfile(path):
        return hashlib.md5((path if SYSTEM == "Linux" else path.lower()).encode()).hexdigest()
    info = os.stat(path)
    if SYSTEM == "Darwin":
        stamp = round(info.st_birthtime * 1000)
    elif SYSTEM == "Windows":
        stamp = getattr(info, "st_birthtime_ns", info.st_ctime_ns) // 1_000_000
    else:
        stamp = info.st_ino
    computed = hashlib.md5(f"{path}{stamp}".encode()).hexdigest()
    # Outside macOS the formula is not confirmed, so prefer an ID Cursor already stored for this folder.
    known = []
    for file in (user_dir / "workspaceStorage").glob("*/workspace.json"):
        try:
            if json.loads(file.read_text(encoding="utf-8")).get("folder", "").lower() == folder_uri(path).lower():
                known.append((file.stat().st_mtime, file.parent.name))
        except (OSError, ValueError, AttributeError):
            continue
    if SYSTEM == "Darwin" or not known or computed in [name for _, name in known]:
        return computed
    return max(known)[1]


def folder_uri(path):
    # Same escaping as Cursor: file:///c%3A/Users/me%40example.com/app
    head, tail = re.match(r"^(file:///)(.*)$", Path(path).as_uri()).groups()
    return head + tail.replace(":", "%3A").replace("@", "%40")


def relink(identifier, new_id, path):
    """Point a workspaceIdentifier at the project on this computer."""
    identifier["id"] = new_id
    path = fs_path(path)
    for key in ("uri", "configPath"):
        uri = identifier.get(key)
        if isinstance(uri, dict) and uri.get("fsPath") != path:
            uri["fsPath"] = path
            uri["path"] = path if path.startswith("/") else "/" + path.replace("\\", "/")
            uri["external"] = folder_uri(path)
            uri.pop("_sep", None)


def load(value):
    try:
        data = json.loads(value) if value else None
    except ValueError:
        return None
    return data


def dump(data, like):
    text = json.dumps(data, separators=(",", ":"))
    return text.encode() if isinstance(like, bytes) else text


def identifier_path(identifier):
    for key in ("uri", "configPath"):
        if isinstance(identifier.get(key), dict) and identifier[key].get("fsPath"):
            return identifier[key]["fsPath"]
    return None


def plan(db, user_dir, home, old_home):
    """Return ({old id: (new id, local path)}, {path that is not here: chats})."""
    if "composerHeaders" not in tables(db):
        raise Problem("this Cursor version stores chats in a way this tool does not know, so they were not reconnected")
    found = {}
    for value, in db.execute("SELECT value FROM composerHeaders"):
        identifier = (load(value) or {}).get("workspaceIdentifier")
        if isinstance(identifier, dict) and identifier.get("id") and identifier_path(identifier):
            entry = found.setdefault(identifier["id"], [identifier_path(identifier), 0])
            entry[1] += 1
    links, missing = {}, {}
    for old_id, (old_path, count) in found.items():
        path = find_local(old_path, home, old_home)
        if path is None:
            missing[old_path] = missing.get(old_path, 0) + count
        else:
            new_id = project_id(path, user_dir)
            if new_id != old_id or fs_path(path) != old_path:
                links[old_id] = (new_id, path)
    return links, missing


def apply(db, links):
    count = 0
    for chat, value in db.execute("SELECT composerId, value FROM composerHeaders").fetchall():
        data = load(value)
        identifier = data.get("workspaceIdentifier") if isinstance(data, dict) else None
        if isinstance(identifier, dict) and identifier.get("id") in links:
            new_id, path = links[identifier["id"]]
            relink(identifier, new_id, path)
            db.execute("UPDATE composerHeaders SET workspaceId = ?, value = ? WHERE composerId = ?",
                       (new_id, dump(data, value), chat))
            count += 1
    present = tables(db)
    if "cursorDiskKV" in present:
        keys = db.execute("SELECT key FROM cursorDiskKV WHERE key >= 'composerData:' AND key < 'composerData;'").fetchall()
        for key, in keys:
            value = db.execute("SELECT value FROM cursorDiskKV WHERE key = ?", (key,)).fetchone()[0]
            data = load(value)
            identifier = data.get("workspaceIdentifier") if isinstance(data, dict) else None
            if isinstance(identifier, dict) and identifier.get("id") in links:
                relink(identifier, *links[identifier["id"]])
                db.execute("UPDATE cursorDiskKV SET value = ? WHERE key = ?", (dump(data, value), key))
    if "ItemTable" in present:
        key = "glass.localAgentProjects.v1"
        row = db.execute("SELECT value FROM ItemTable WHERE key = ?", (key,)).fetchone()
        projects = load(row[0]) if row else None
        if isinstance(projects, list):
            for project in projects:
                identifier = project.get("workspace") if isinstance(project, dict) else None
                if isinstance(identifier, dict) and identifier.get("id") in links:
                    relink(identifier, *links[identifier["id"]])
            db.execute("UPDATE ItemTable SET value = ? WHERE key = ?", (dump(projects, row[0]), key))
    db.commit()
    return count


def report(count, missing):
    print(f"Cursor chats reconnected to projects on this computer: {count}")
    if missing:
        print("These projects are not on this computer yet, so their chats stay hidden:")
        for path, chats in sorted(missing.items(), key=lambda item: -item[1]):
            print(f"  {chats:4d} chat(s)  {path}")
        print("Clone them to the same place in your home folder, quit Cursor, then run: ai-brain-backup reconnect")


def saved_name(db_path):
    return db_path.with_name(f"{db_path.name}.before-restore-{time.strftime('%Y%m%d-%H%M%S')}")


def install(new, db_path, home, old_home):
    new, db_path = Path(new), Path(db_path)
    require_closed(db_path)
    check(new)
    # Prepare the new file completely before touching the current one.
    with closing(connect(new)) as db:
        db.execute("PRAGMA journal_mode = DELETE")
        try:
            links, missing = plan(db, db_path.parent.parent, home, old_home)
            count = apply(db, links)
        except Problem as problem:
            print(f"WARNING: {problem}")
            count, missing = 0, {}
        db.execute("PRAGMA journal_mode = WAL")
    db_path.parent.mkdir(parents=True, exist_ok=True)
    ready = db_path.with_name(db_path.name + ".new")
    shutil.move(str(new), str(ready))
    if db_path.exists():
        require_closed(db_path)
        saved = saved_name(db_path)
        os.replace(db_path, saved)
        print(f"This computer's previous Cursor chats were kept in: {saved}")
    for suffix in ("-wal", "-shm"):  # leftovers would be applied to the wrong database
        Path(f"{db_path}{suffix}").unlink(missing_ok=True)
    os.replace(ready, db_path)
    report(count, missing)


def reconnect(db_path, home, old_home):
    db_path = Path(db_path)
    if not db_path.exists():
        raise Problem(f"no Cursor chats found at {db_path}")
    require_closed(db_path)
    with closing(connect(db_path)) as db:
        links, missing = plan(db, db_path.parent.parent, home, old_home)
        count = 0
        if links:
            saved = saved_name(db_path)
            with closing(sqlite3.connect(str(saved))) as copy:
                db.backup(copy)
            print(f"Saved a copy first: {saved}")
            count = apply(db, links)
    report(count, missing)


def main():
    parser = argparse.ArgumentParser(description="Cursor chat database helper")
    commands = parser.add_subparsers(dest="command", required=True)
    for name, files in (("export", ("db", "out")), ("check", ("file",)), ("closed", ("db",)),
                        ("install", ("file", "db")), ("reconnect", ("db",))):
        command = commands.add_parser(name)
        for file in files:
            command.add_argument(file)
        if name == "export":
            command.add_argument("--skip-secrets", action="store_true")
        if name in ("install", "reconnect"):
            command.add_argument("--home", required=True)
            command.add_argument("--old-home")
    args = parser.parse_args()
    os.umask(0o077)  # copies contain chats and logins
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", errors="replace")
    try:
        if args.command == "export":
            export(args.db, args.out, args.skip_secrets)
        elif args.command == "check":
            check(args.file)
        elif args.command == "closed":
            require_closed(args.db)
        elif args.command == "install":
            install(args.file, args.db, args.home, args.old_home)
        else:
            reconnect(args.db, args.home, args.old_home)
    except (Problem, OSError, sqlite3.Error) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
