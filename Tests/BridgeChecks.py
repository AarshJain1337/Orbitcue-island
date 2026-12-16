#!/usr/bin/env python3
"""Exercise the built bridge with private test directories and no agent accounts."""
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time
import uuid


def run(bridge, root):
    data = root / "data"
    environment = {
        "PATH": "/bin:/usr/bin",
        "NOVA_ISLAND_DATA": str(data),
        "CODEX_HOME": str(root / "codex"),
        "CLAUDE_CONFIG_DIR": str(root / "claude"),
        "NOVA_HOST": "terminal",
    }
    session = str(uuid.uuid4())

    def command(*arguments, payload=None):
        return subprocess.run(
            [bridge, *arguments], cwd=root, env=environment, check=True, timeout=5,
            input=json.dumps(payload or {}).encode(), capture_output=True,
        ).stdout

    def event(kind):
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            for path in (data / "inbox").glob("*.json"):
                item = json.loads(path.read_bytes())
                if item["kind"] == kind:
                    path.unlink()
                    return item
            time.sleep(0.025)
        raise AssertionError("Missing event " + kind)

    command("configure", "codex", "claude", "claude-usage")
    hooks = json.loads((root / "codex" / "hooks.json").read_bytes())
    assert len(hooks["hooks"]) == 7
    settings = json.loads((root / "claude" / "settings.json").read_bytes())
    assert settings["statusLine"]["command"].startswith("NOVA_ISLAND_STATUS=1 ")
    assert command("hook", "codex", "UserPromptSubmit",
                   payload={"session_id": session, "cwd": str(root), "prompt": "keep-private"}) == b""
    status = event("running")
    assert status["key"] == {"id": session, "provider": "codex"}
    assert "keep-private" not in json.dumps(status)
    assert command("status", "--", "cat", payload={"session_id": session}) == json.dumps({"session_id": session}).encode()
    assert event("usage")["key"]["provider"] == "claude"
    for directory in (data, data / "inbox", data / "outbox", data / "channels"):
        assert directory.stat().st_mode & 0o077 == 0

    channel = subprocess.Popen([bridge, "channel", session], cwd=root, env=environment,
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)

    def send(method, params=None, number=None):
        message = {"method": method, "params": params or {}, "jsonrpc": "2.0"}
        if number is not None:
            message["id"] = number
        channel.stdin.write(json.dumps(message).encode() + b"\n")

    def read():
        assert select.select([channel.stdout], [], [], 4)[0], "No channel response"
        return json.loads(channel.stdout.readline())

    def request(identifier, preview):
        send("notifications/claude/channel/permission_request", {
            "request_id": identifier, "tool_name": "Bash", "input_preview": preview,
        })

    def queue(kind, text=None, request_id=None):
        action = {"kind": kind, "session": session, "connection": connection, "request": request_id,
                  "text": text, "date": time.time() - 978307200}
        scratch = root / "pending"
        scratch.write_text(json.dumps(action))
        scratch.rename(data / "outbox" / (connection + "-" + str(uuid.uuid4()) + ".json"))

    try:
        send("initialize", {"protocolVersion": "2025-11-25"}, 1)
        assert "claude/channel/permission" in read()["result"]["capabilities"]["experimental"]
        send("notifications/initialized")
        connection = event("channelConnected")["connection"]
        heartbeat = data / "channels" / (connection + ".json")
        assert json.loads(heartbeat.read_bytes())["session"] == session
        queue("message", "check")
        message = read()
        assert message["method"] == "notifications/claude/channel"
        assert message["params"]["content"] == "check"
        send("tools/call", {"name": "nova_reply", "arguments": {"text": "reply"}}, 2)
        assert "isError" not in read()["result"]
        assert event("reply")["detail"] == "reply"
        send("tools/call", {"name": "nova_reply", "arguments": {"text": "duplicate"}}, 3)
        assert read()["result"]["isError"]

        for preview in ("[REDACTED]", "… code points elided", "x" * 20001):
            request("truncated", preview)
            assert "Claude Code" in event("waiting")["detail"]

        request("same-id", "first preview")
        first = event("request")["request"]
        request("same-id", "new preview")
        assert event("resolved")["requestID"] == first["id"]
        current = event("request")["request"]
        assert current["id"] != first["id"] and current["detail"] == "new preview"
        queue("deny", request_id=first["id"])
        queue("allow", request_id=current["id"])
        queue("allow", request_id=current["id"])
        approval = read()
        assert approval["method"] == "notifications/claude/channel/permission"
        assert approval["params"] == {"request_id": "same-id", "behavior": "allow"}
        assert event("resolved")["requestID"] == current["id"]

        request("decline", "preview")
        queue("deny", request_id=event("request")["request"]["id"])
        assert read()["params"] == {"request_id": "decline", "behavior": "deny"}
        event("resolved")
        request("cancelled", "preview")
        revoked = event("request")["request"]["id"]
        send("notifications/claude/channel/permission_cancelled", {"request_id": "cancelled"})
        assert event("resolved")["requestID"] == revoked
        queue("allow", request_id=revoked)
        assert not select.select([channel.stdout], [], [], 0.65)[0], "Stale or duplicate decision"
        channel.stdin.close()
        assert channel.wait(timeout=3) == 0
        assert event("channelDisconnected")["connection"] == connection
        assert not heartbeat.exists()
    finally:
        if channel.poll() is None:
            channel.kill()
            channel.wait()


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run Python with assertions enabled.")
    with tempfile.TemporaryDirectory(prefix="Nova Bridge ") as folder:
        run(str(Path(sys.argv[1]).resolve(strict=True)), Path(folder))
    print("Bridge checks passed for hook privacy, status forwarding, replies, approvals and cancellation")
