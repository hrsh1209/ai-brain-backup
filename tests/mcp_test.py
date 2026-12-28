#!/usr/bin/env python3
"""Runs the MCP server over stdio against a throwaway home directory."""
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

SERVER = Path(__file__).resolve().parent.parent / "mcp" / "ai_brain_mcp.py"
FAKE_KEY = "ghp_" + "a" * 36


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return str(path)


def call(home, *requests):
    env = dict(os.environ, HOME=str(home), USERPROFILE=str(home))
    lines = "".join((r if isinstance(r, str) else json.dumps(r)) + "\n" for r in requests)
    done = subprocess.run([sys.executable, str(SERVER)], input=lines.encode(), env=env,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)
    assert done.returncode == 0 and not done.stderr, done.stderr
    return [json.loads(line) for line in done.stdout.decode("utf-8").splitlines()]


def tool(home, name, **arguments):
    reply = call(home, {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                        "params": {"name": name, "arguments": arguments}})[0]["result"]
    return reply["content"][0]["text"], reply["isError"]


with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp).resolve() / "my home"
    note = write(home / ".ai-knowledge/notes/a.md", f"# Lock fix\nrestic unlock clears a stale lock. {FAKE_KEY}\n")
    cursor = write(home / ".cursor/projects/p/agent-transcripts/x/x.jsonl", "\n".join([
        json.dumps({"role": "user", "message": {"content": [{"type": "text", "text": "The gateway timeout is back"}]}}),
        json.dumps({"role": "assistant", "message": {"content": [{"type": "tool_use", "name": "t", "input": {}}]}}),
        json.dumps({"type": "turn_ended", "status": "ok"}),
        json.dumps({"role": "assistant", "message": {"content": [{"type": "text", "text": "Raise the gateway timeout to 60s, café"}]}}),
        '{"half written',
    ]))
    write(home / ".claude/projects/q/y.jsonl", json.dumps(
        {"type": "user", "message": {"role": "user", "content": "terraform state was locked"}}))
    outside = write(home / ".ssh/id_test", "private")
    other = write(home / ".cursor/projects/p/mcps/tool.jsonl", "{}")

    start = call(home,
                 {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26"}},
                 {"jsonrpc": "2.0", "method": "notifications/initialized"},
                 {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
                 "not json",
                 {"jsonrpc": "2.0", "id": 3, "method": "nope"})
    assert [r["id"] for r in start] == [1, 2, None, 3], start
    assert start[0]["result"]["protocolVersion"] == "2025-03-26"
    assert [t["name"] for t in start[1]["result"]["tools"]] == ["search_brain", "read_brain"]
    assert start[3]["error"]["code"] == -32601

    text, failed = tool(home, "search_brain", query="stale lock")
    assert not failed and note in text and "2/2 words" in text, text
    assert "ghp_" not in text and "[redacted]" in text, text
    assert tool(home, "search_brain", query=FAKE_KEY)[0] == "No matches."

    text, _ = tool(home, "search_brain", query="gateway 60s", source="chats")
    assert cursor in text and "message 1 (assistant)" in text and "a.md" not in text, text
    assert "café" in tool(home, "search_brain", query="café")[0]
    assert "terraform" in tool(home, "search_brain", query="terraform")[0]
    assert tool(home, "search_brain", query="  ")[1]

    text, _ = tool(home, "read_brain", path=cursor, message=1, context=0)
    assert "60s" in text and "is back" not in text, text
    assert "ghp_" not in tool(home, "read_brain", path=note)[0]
    for bad in (outside, other, str(home / ".ai-knowledge/../.ssh/id_test")):
        text, failed = tool(home, "read_brain", path=bad)
        assert failed and "private" not in text, bad
    if os.name != "nt":
        link = home / ".ai-knowledge/notes/link.md"
        link.symlink_to(outside)
        assert tool(home, "read_brain", path=str(link))[1], "symlink escaped the notes folder"

print("PASS: mcp")
